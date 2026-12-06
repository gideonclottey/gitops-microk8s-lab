# GitOps on Bare-Metal MicroK8s

[![CI](https://github.com/gideonclottey/gitops-microk8s-lab/actions/workflows/ci.yml/badge.svg)](https://github.com/gideonclottey/gitops-microk8s-lab/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

A complete GitOps delivery platform on a single bare-metal (or VM) MicroK8s node:
**Azure DevOps** builds and scans, **Argo CD** deploys from Git, **Helm** packages the app,
**Kustomize** applies per-environment platform guardrails, **HashiCorp Vault** injects secrets
at runtime, and **Ansible** provisions the whole thing from a bare Ubuntu host.

The workload is a small vessel-position API (FastAPI), standing in for a situational-awareness
service. It has health and readiness probes, a non-root read-only container, and an API key
that only ever lives in Vault.

```mermaid
flowchart LR
    dev[Developer push] --> ado[Azure DevOps pipeline]
    ado -->|lint, test, Trivy scans| ado
    ado -->|push image| reg[(MicroK8s registry :32000)]
    ado -->|commit new image tag| git[(Git repo)]
    git -->|watched by| argo[Argo CD]
    argo -->|Kustomize: namespaces, quotas, network policies| k8s[MicroK8s cluster]
    argo -->|Helm: vessel-tracker| k8s
    vault[(Vault)] -->|Agent sidecar renders secret| k8s
    ansible[Ansible] -->|installs MicroK8s, Argo CD, Vault| k8s
```

## How a change reaches production

1. A commit to `main` triggers `pipelines/azure-pipelines.yml`: ruff, pytest, `helm lint`,
   `helm template`, `kustomize build`, a Trivy IaC misconfiguration scan, the image build and
   a Trivy image scan that fails on HIGH/CRITICAL findings.
2. The pipeline pushes the image and commits the new tag to `values-dev.yaml`. **CI never
   holds cluster credentials or runs kubectl**; Git is its only route to the cluster.
3. Argo CD sees the commit and syncs **dev automatically**.
4. **Prod is manual**: a person promotes the tag in `values-prod.yaml` through a pull request,
   reviews the diff in Argo CD and presses Sync. For mission-critical systems that gate matters.
5. Rollback is `git revert`. Argo CD's self-heal also reverts anyone's manual `kubectl edit`.

## Repository layout

| Path | What it does |
|---|---|
| `app/` | FastAPI service, unit tests (8), multi-stage non-root Dockerfile |
| `helm/vessel-tracker/` | Chart: Deployment with probes and hardened securityContext, Service, Ingress, ServiceAccount, Vault Agent annotations. `values-dev.yaml` / `values-prod.yaml` per environment |
| `kustomize/platform/` | Base guardrails (ResourceQuota, LimitRange, default-deny NetworkPolicy, allow-ingress and allow-DNS/Vault egress) with dev and prod overlays; prod patches the quota |
| `argocd/` | App-of-apps root, an AppProject that limits the repo, namespaces and cluster-scoped kinds. Sync waves create the project and guardrail apps before the workload apps; Argo CD does not wait for a child app to be healthy, so the dev workload app also retries its first sync |
| `vault/` | Least-privilege read-only policy and a script that sets up KV v2, Kubernetes auth and the role bound to the app's service account |
| `ansible/` | Idempotent playbook: MicroK8s (snap), addons (dns, rbac, storage, ingress, registry, helm3), Docker, Argo CD and Vault via Helm |
| `pipelines/` | Azure DevOps Server (TFS) YAML pipeline: Test, Build/Scan/Push, GitOps promotion to dev |
| `.github/workflows/` | GitHub Actions CI running the same checks on every push and pull request (lint, tests, chart rendering, schema validation, Trivy scans, Ansible lint, a hardened container smoke test). Checks only: no image push, no cluster access |
| `scripts/` | `bootstrap.sh` (first image, Vault config, hand-off to Argo CD) and `smoke-test.sh` (end-to-end check) |

## Run it

**You need:** one Ubuntu 22.04/24.04 machine or VM (4 vCPU, 8 GB RAM), Ansible on your
workstation, and this repo pushed to your own Git remote. If you fork it, update `repoURL` in
every file under `argocd/` (and `sourceRepos` in `argocd/apps/project.yaml`). If the remote is
private, give Argo CD read access first (`argocd repo add` or a repository Secret).

```bash
# 1. Provision the node (edit ansible/inventory.ini first)
make cluster

# 2. On the node (log out and back in once so the docker/microk8s groups apply)
git clone <your-repo> && cd gitops-microk8s-lab
make bootstrap

# 3. Check it end to end
make smoke
```

Expected result: pods show `2/2` (app plus Vault Agent sidecar), and the smoke test passes four
checks: readiness, bad key rejected (401), position created (201), position read back (200).

Argo CD UI: `microk8s kubectl -n argocd port-forward svc/argocd-server 8080:443`, then log in
as `admin` with the password from the command the playbook prints at the end.

## Security decisions

- **Secrets:** never in Git, the image or a Kubernetes Secret. Vault Agent authenticates with
  the pod's service account and writes the key to an in-memory volume. The app re-reads it,
  so rotation needs no restart, and the readiness probe fails until the secret is present.
  `vault/configure-vault.sh` keeps an existing key on re-runs and never prints it; rotate with
  `ROTATE_API_KEY=1 ./vault/configure-vault.sh`. The app compares keys in constant time.
- **Least privilege everywhere:** Vault policy is read-only on one path; the Vault role is bound
  to one service account in two namespaces; the Argo CD project can deploy one repo into two
  namespaces and create no cluster-scoped objects except Namespaces.
- **Network:** default-deny in and out. Ingress only from the ingress controller; egress only
  to DNS and Vault.
- **Containers:** non-root UID/GID 10001, read-only root filesystem, all capabilities dropped,
  no privilege escalation, `RuntimeDefault` seccomp.
- **Supply chain:** Trivy scans both the manifests and the image, and the build fails on
  HIGH/CRITICAL findings before anything is pushed.

## Lab shortcuts (and what production would do instead)

| In this lab | In production |
|---|---|
| Vault in dev mode (in-memory, root token `root`). If `vault-0` restarts, its config is gone: re-run `./vault/configure-vault.sh` | HA Raft storage, auto-unseal (HSM or cloud KMS), no root token in use, audit device on |
| Positions are stored in each pod's memory, so prod's two replicas do not share data | A database or cache shared by all replicas |
| Argo CD (chart 7.7.11, v2.13) and Vault (chart 0.29.1) are pinned to Dec 2024 releases. Argo CD 2.x has published critical advisories with no 2.x fix | Track supported releases (Argo CD 3.x needs a major-version upgrade; newer Vault requires an `audience` on Kubernetes auth roles) |
| Single node | 3+ MicroK8s nodes with `microk8s add-node` (HA dqlite) |
| Local registry on :32000, plain HTTP | Registry with TLS and image signing (cosign) with admission verification |
| Argo CD admin user | SSO/OIDC with RBAC per team |
| Pipeline pushes to `main` for dev | Bot account with a protected branch policy, or Argo CD Image Updater |

## Verification status

Checked in December 2026, without a live cluster (vulnerability results are as of that date):

- App: `ruff` clean; 8/8 unit tests pass via `make test`; `pip-audit` finds no known
  vulnerabilities in the pinned dependencies.
- Vault: against a local Vault 1.18.1 (the chart's version), `configure-vault.sh` succeeds on
  first run and re-run; the policy allows reading the app's secret and denies writes and other
  paths; the chart's Vault Agent template renders exactly the stored key.
- Image: builds and passes the pipeline's Trivy scan (0 HIGH/CRITICAL). Run with a read-only
  root filesystem and all capabilities dropped, it serves every endpoint and picks up a
  rotated key without a restart.
- Manifests: `helm lint` passes; the chart and both overlays render; every rendered manifest
  and Argo CD resource validates with `kubeconform -strict` against Kubernetes 1.31 schemas;
  the Trivy IaC scan finds no HIGH/CRITICAL issues.
- `yamllint .` passes (config in `.yamllint.yaml`); shell scripts pass `shellcheck`; the
  playbook passes `ansible-playbook --syntax-check` and `ansible-lint` (production profile).
- Not yet verified: a full `make cluster bootstrap smoke` run on a real node.

The automated parts of these checks run in GitHub Actions on every push (see the CI badge).

## License

[MIT](LICENSE)
