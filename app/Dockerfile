# Multi-stage build: dependencies are built in one stage, and the runtime
# image carries only what it needs and runs as a non-root user.
FROM python:3.12-slim AS build
WORKDIR /build
COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

FROM python:3.12-slim
# The slim base image can lag behind Debian security fixes; without the upgrade
# the pipeline's Trivy scan fails on already-fixed HIGH CVEs (e.g. OpenSSL).
# UID and GID 10001 match runAsUser/runAsGroup in the Helm chart.
RUN apt-get update \
    && apt-get upgrade -y --no-install-recommends \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 app \
    && useradd --uid 10001 --gid 10001 --no-create-home --shell /usr/sbin/nologin app
# Declared after the upgrade so a new version does not invalidate that layer.
ARG APP_VERSION=dev
ENV APP_VERSION=${APP_VERSION} \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1
WORKDIR /app
COPY --from=build /install /usr/local
COPY src ./src
USER 10001:10001
EXPOSE 8080
CMD ["uvicorn", "src.main:app", "--host", "0.0.0.0", "--port", "8080"]
