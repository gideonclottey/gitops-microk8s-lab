.PHONY: test lint render cluster bootstrap smoke

test:            ## Unit tests for the app
	cd app && pytest -q

lint:            ## Python lint, YAML lint and Helm lint
	cd app && ruff check src tests
	yamllint .
	helm lint helm/vessel-tracker -f helm/vessel-tracker/values-prod.yaml

render:          ## Show exactly what Argo CD will apply
	helm template vessel-tracker helm/vessel-tracker -f helm/vessel-tracker/values-dev.yaml
	kubectl kustomize kustomize/platform/overlays/dev

cluster:         ## Provision MicroK8s, Argo CD and Vault on the node in ansible/inventory.ini
	cd ansible && ansible-galaxy collection install -r requirements.yml && ansible-playbook site.yml

bootstrap:       ## On the node: first image, Vault config, hand over to Argo CD
	./scripts/bootstrap.sh

smoke:           ## On the node: end-to-end check of the dev deployment
	./scripts/smoke-test.sh vessel-dev
