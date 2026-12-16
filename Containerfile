# ==========================================================================
# Postiz - Self-hosted social media scheduler
# Single UBI 10 container with systemd
# Services: PostgreSQL 16, Valkey 8, Temporal 1.29.3, Node.js 22, nginx
# ==========================================================================
#
# Build:  podman build -t localhost/postiz:latest \
#           --secret id=activation_key,src=... --secret id=org_id,src=... .
# Run:    See README.md for podman run command
# ==========================================================================

ARG TEMPORAL_VERSION=1.29.3
# temporal CLI v1.10.2
ARG TEMPORAL_CLI_COMMIT=1740694e64d7c667e880a0c48c78178c3acce386

# The Go 1.25 builder's stdlib (go1.25.14) carries GO-2026-6612 (Critical) in
# every binary below; 1.26.9 fixes it. GOTOOLCHAIN=local keeps the build on
# this toolchain, so a go.mod that wants a newer one fails instead of
# downloading a stdlib the scan never sees.
# --- Stage 1: Build Temporal server + sql-tool from source ---
FROM quay.io/hummingbird/go:1.26.12-builder@sha256:56c102b7cd02ec874523d27f81abc4caa6a7f75ab1a7affe26457e35dd588609 AS temporal-build
ARG TEMPORAL_VERSION=1.29.3
ENV GOTOOLCHAIN=local
RUN git clone --depth 1 --branch v${TEMPORAL_VERSION} \
        https://github.com/temporalio/temporal.git /src/temporal
WORKDIR /src/temporal
# Temporal 1.29.3 pins grpc 1.72.2 (GHSA-p77j-4mvh-x3m3), pgx/v5 5.7.2
# (GHSA-xgrm-4fwx-7qm8) and x/net 0.39.0 (GO-2026-6612), all Critical. Move
# them to the fixed releases; drop this once a Temporal tag carries them.
RUN go get google.golang.org/grpc@v1.79.3 \
        github.com/jackc/pgx/v5@v5.9.0 \
        golang.org/x/net@v0.60.0 && \
    go mod tidy
RUN CGO_ENABLED=0 go build -tags disable_grpc_modules -o /out/temporal-server ./cmd/server && \
    CGO_ENABLED=0 go build -tags disable_grpc_modules -o /out/temporal-sql-tool ./cmd/tools/sql

# --- Stage 2: Build the temporal CLI from source ---
# Replaces the deprecated tctl, whose go.mod could not take the grpc/x/net
# fixes. Pinned to the v1.10.2 commit, whose go.mod already requires grpc
# 1.83.2, x/net 0.62.0 and pgx/v5 5.13.0, so no go get here. 1.10.4 wants
# go 1.27.3, past this builder.
FROM quay.io/hummingbird/go:1.26.12-builder@sha256:56c102b7cd02ec874523d27f81abc4caa6a7f75ab1a7affe26457e35dd588609 AS temporal-cli-build
ARG TEMPORAL_CLI_COMMIT
ENV GOTOOLCHAIN=local
RUN git init -q /src/cli && cd /src/cli && \
    git remote add origin https://github.com/temporalio/cli.git && \
    git fetch -q --depth 1 origin ${TEMPORAL_CLI_COMMIT} && \
    git checkout -q FETCH_HEAD
WORKDIR /src/cli
RUN CGO_ENABLED=0 go build -o /out/temporal ./cmd/temporal

# --- Stage 3: Build Postiz from source (UBI 10 for glibc match with final stage) ---
FROM registry.access.redhat.com/ubi10/ubi AS postiz-build
RUN dnf install -y nodejs npm git gcc g++ make python3 && dnf clean all
# Pinned to a commit on fatherlinux/postiz-app crunchtools-v2.25.3. Bump it to
# ship a fork change: a branch clone never busts the gha layer cache.
ARG POSTIZ_COMMIT=3d603dc137ab17bd8b43d85cd5fcea8d6085d5f2
RUN git init -q /src/postiz && cd /src/postiz && \
    git remote add origin https://github.com/fatherlinux/postiz-app.git && \
    git fetch -q --depth 1 origin ${POSTIZ_COMMIT} && \
    git checkout -q FETCH_HEAD
WORKDIR /src/postiz
# The pinned fork ships @sentry/* 10.56.0 (GHSA-mchm-gjx6-7h55, Critical) and
# cross-spawn 7.0.6 (GHSA-ghv9-86vm-4v8m, Critical). Move Sentry to 10.75.2 and
# override cross-spawn to ^7.1.2, lockfile included. git apply refuses a patch
# that no longer fits, so a POSTIZ_COMMIT bump fails loudly: drop this patch
# once the fork carries the fix.
COPY patches/postiz-app-sentry-10.75.2.patch /tmp/
RUN git apply /tmp/postiz-app-sentry-10.75.2.patch
RUN npm install -g pnpm@10.6.1 && \
    echo 'onlyBuiltDependencies=*' >> .npmrc && \
    pnpm install && \
    NODE_OPTIONS="--max-old-space-size=4096" pnpm run build
# Fetch the schema engine for the pinned Prisma CLI into node_modules, so
# postiz-start.sh can run db push at boot without reaching binaries.prisma.sh.
RUN CHECKPOINT_DISABLE=1 ./node_modules/.bin/prisma version
# @temporalio/core-bridge ships its native module for five platforms; Node
# only loads this build's own. Drop the others so the image carries one copy
# of the Rust core (see .grype.yaml for the zip crate inside it).
RUN keep="$(uname -m)-unknown-linux-gnu" && \
    test -f "node_modules/@temporalio/core-bridge/releases/$keep/index.node" && \
    find node_modules/@temporalio/core-bridge/releases -mindepth 1 -maxdepth 1 \
        -type d ! -name "$keep" -exec rm -rf {} +

# --- Stage 4: Final UBI 10 image with all services ---
# Inherits troubleshooting tools, cron, systemd hardening from ubi10-core
FROM quay.io/crunchtools/ubi10-core:latest

ARG TEMPORAL_VERSION=1.29.3

LABEL maintainer="Scott McCarty <smccarty@redhat.com>" \
      description="Postiz social media scheduler on UBI 10 with systemd"

# ---- Copy config files, scripts, and systemd units ----
COPY rootfs/ /

# ---- System packages ----
# nginx 2:1.26.3-16.el10_3.1 carries CVE-2026-113425 (Critical, in
# nginx-filesystem), which fails the image scan. Pin the fixed build exactly (S1),
# literally rather than via ARG so a build argument can't override it.
# postgresql-server requires RHSM — register, install, unregister in single layer
RUN --mount=type=secret,id=RHSM_ACTIVATION_KEY \
    --mount=type=secret,id=RHSM_ORG_ID <<'EOF'
set -euo pipefail
subscription-manager register \
    --activationkey="$(cat /run/secrets/RHSM_ACTIVATION_KEY)" \
    --org="$(cat /run/secrets/RHSM_ORG_ID)"
trap 'subscription-manager unregister || true; subscription-manager clean || true' EXIT
dnf install -y \
    postgresql-server postgresql postgresql-contrib \
    valkey \
    nginx-2:1.26.3-16.el10_3.3 nginx-core-2:1.26.3-16.el10_3.3 nginx-filesystem-2:1.26.3-16.el10_3.3 \
    nodejs npm \
    hostname curl
dnf clean all
EOF

# ---- Node.js tooling ----
RUN npm install -g pm2 pnpm && \
    npm cache clean --force

# ---- Temporal binaries (compiled from source) ----
COPY --from=temporal-build /out/temporal-server /usr/local/bin/
COPY --from=temporal-build /out/temporal-sql-tool /usr/local/bin/
COPY --from=temporal-cli-build /out/temporal /usr/local/bin/

# Schema files (SQL migrations from source tree)
COPY --from=temporal-build /src/temporal/schema/postgresql /etc/temporal/schema/postgresql

# ---- Copy Postiz app built from source ----
COPY --from=postiz-build /src/postiz /app
WORKDIR /app

# ---- PM2 ecosystem config (after postiz-source copy since /app is overwritten) ----
COPY ecosystem.config.js /app/ecosystem.config.js

# ---- Self-signed cert for internal Next.js image optimization ----
# Next.js fetches absolute image URLs via HTTPS internally; nginx serves
# them on port 443 with this cert. Requires --add-host in podman run.
RUN openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
      -keyout /etc/nginx/selfsigned.key \
      -out /etc/nginx/selfsigned.crt \
      -subj "/CN=postiz.crunchtools.com" 2>/dev/null

# Trust the self-signed cert in Node.js
ENV NODE_EXTRA_CA_CERTS=/etc/nginx/selfsigned.crt

# ---- Make scripts executable and enable services ----
RUN chmod +x /usr/local/bin/postiz-pg-init.sh \
              /usr/local/bin/postiz-db-setup.sh \
              /usr/local/bin/postiz-start.sh \
              /usr/local/bin/postiz-backup.sh && \
    systemctl enable postiz-pg-init postgresql valkey nginx \
        postiz-db-setup temporal postiz-app postiz-backup.timer

# Create required directories. /root/.backups is where the nightly cluster dump
# lands (RT #1495); the host bind-mounts it from
# /srv/postiz.crunchtools.com/data/backups so the weekly rclone sync ships it.
RUN mkdir -p /uploads /etc/postiz /root/.backups && \
    chmod 700 /root/.backups && \
    chown -R postgres:postgres /var/lib/pgsql

EXPOSE 5000

VOLUME ["/var/lib/pgsql/data", "/uploads"]

ENTRYPOINT ["/sbin/init"]
