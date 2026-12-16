#!/bin/bash
# ==========================================================================
# tests/test-container.sh — Validate Postiz container image
# Usage: tests/test-container.sh <image-name>
# Outputs TAP-format results, exits non-zero on any failure.
# ==========================================================================
set -uo pipefail

IMAGE="${1:?Usage: $0 <image-name>}"
ENGINE="${CONTAINER_ENGINE:-podman}"
CTR="postiz-test-$$"
FAIL=0
N=0
ENVFILE=""

# --- TAP helpers ---
tap() {
    local result="$1" desc="$2"
    ((N++))
    if [ "$result" = "PASS" ]; then
        echo "ok $N - $desc"
    else
        echo "not ok $N - $desc"
        ((FAIL++))
    fi
}

cleanup() {
    echo "# Cleanup: removing $CTR"
    $ENGINE stop -t5 "$CTR" &>/dev/null || true
    $ENGINE rm -f "$CTR" &>/dev/null || true
    [ -n "$ENVFILE" ] && rm -f "$ENVFILE"
}
trap cleanup EXIT

echo "TAP version 13"
echo "1..53"
echo "# Image: $IMAGE"
echo "# Engine: $ENGINE"

# ==================================================================
# Phase 1: Static image checks (single container, no systemd)
# ==================================================================
echo "# --- Phase 1: Static image checks ---"

while IFS='|' read -r result desc; do
    tap "$result" "$desc"
done < <($ENGINE run --rm --entrypoint /bin/bash "$IMAGE" -c '
    ok()   { echo "PASS|$1"; }
    nok()  { echo "FAIL|$1"; }

    # Required files
    for f in /etc/nginx/nginx.conf /etc/temporal/config.yaml \
             /usr/local/bin/temporal-server /usr/local/bin/temporal \
             /usr/local/bin/postiz-start.sh /app/ecosystem.config.js /etc/nginx/selfsigned.crt \
             /etc/nginx/selfsigned.key /usr/local/bin/postiz-backup.sh; do
        [ -f "$f" ] && ok "$f exists" || nok "$f exists"
    done

    # Executables
    for f in /usr/local/bin/temporal-server /usr/local/bin/temporal \
             /usr/local/bin/postiz-start.sh /usr/local/bin/postiz-pg-init.sh /usr/local/bin/postiz-db-setup.sh \
             /usr/local/bin/postiz-backup.sh; do
        [ -x "$f" ] && ok "$f is executable" || nok "$f is executable"
    done

    # Systemd units enabled
    for s in postgresql valkey nginx temporal postiz-app postiz-pg-init postiz-db-setup \
             postiz-backup.timer; do
        systemctl is-enabled "$s" >/dev/null 2>&1 \
            && ok "$s service enabled" || nok "$s service enabled"
    done

    # nginx SSL block
    grep -q "listen 443 ssl" /etc/nginx/nginx.conf \
        && ok "nginx.conf has SSL server block" || nok "nginx.conf has SSL server block"

    # MCP tools Trentina calls by name. A rebase onto a new upstream tag can
    # rename or drop one (v0.5.0: listPostsTool became postsListTool), and
    # that only surfaces as a broken agent call in production.
    for t in integrationList integrationSchedulePostTool postsListTool deletePostTool; do
        grep -rqs --include="*.js" "name = .$t.;" /app/apps/backend/dist \
            && ok "MCP tool $t compiled into backend" \
            || nok "MCP tool $t compiled into backend"
    done

    # find-slot weekday filter (fork patch): the env knob must be compiled in,
    # or "next free slot" silently lands on weekends again.
    grep -rqs --include="*.js" "POSTIZ_SLOT_WEEKDAYS" /app/apps/backend/dist \
        && ok "find-slot weekday filter compiled into backend" \
        || nok "find-slot weekday filter compiled into backend"

    # find-slot?after= (fork patch): Acquacotta steps through open slots with it.
    grep -rqs --include="*.js" "after must be an ISO-8601 date" /app/apps/backend/dist \
        && ok "find-slot after= compiled into backend" \
        || nok "find-slot after= compiled into backend"

    # PM2 heap caps: defaults, a valid override, and invalid overrides that
    # must fall back (zero, negative, fractional, non-numeric).
    caps() { node -e "process.stdout.write(require(\"/app/ecosystem.config.js\").apps.map(a => a.name + \"=\" + a.interpreter_args.match(/max-old-space-size=(\\d+)/)[1]).join(\" \"))"; }
    [ "$(caps)" = "backend=640 frontend=384 orchestrator=384" ] \
        && ok "PM2 heap caps default to 640/384/384" || nok "PM2 heap caps default to 640/384/384"
    [ "$(POSTIZ_BACKEND_HEAP_MB=768 caps)" = "backend=768 frontend=384 orchestrator=384" ] \
        && ok "POSTIZ_BACKEND_HEAP_MB overrides the backend cap" || nok "POSTIZ_BACKEND_HEAP_MB overrides the backend cap"
    [ "$(POSTIZ_BACKEND_HEAP_MB=0 POSTIZ_FRONTEND_HEAP_MB=-5 POSTIZ_ORCHESTRATOR_HEAP_MB=1.5 caps)" = "backend=640 frontend=384 orchestrator=384" ] \
        && [ "$(POSTIZ_BACKEND_HEAP_MB=lots caps)" = "backend=640 frontend=384 orchestrator=384" ] \
        && ok "invalid heap overrides fall back to defaults" || nok "invalid heap overrides fall back to defaults"
')

# NODE_EXTRA_CA_CERTS (via image inspect — cannot check inside non-running container)
if $ENGINE image inspect "$IMAGE" 2>/dev/null | grep -q NODE_EXTRA_CA_CERTS; then
    tap "PASS" "NODE_EXTRA_CA_CERTS set in image config"
else
    tap "FAIL" "NODE_EXTRA_CA_CERTS set in image config"
fi

# Prisma must run with no network: postiz-start.sh runs db push at every boot.
if $ENGINE run --rm --network none --entrypoint /bin/bash "$IMAGE" -c \
    'cd /app && CHECKPOINT_DISABLE=1 ./node_modules/.bin/prisma version' &>/dev/null; then
    tap "PASS" "Prisma CLI and schema engine run offline"
else
    tap "FAIL" "Prisma CLI and schema engine run offline"
fi
if $ENGINE run --rm --entrypoint /bin/bash "$IMAGE" -c \
    '! grep -q "pnpm dlx" /usr/local/bin/postiz-start.sh' &>/dev/null; then
    tap "PASS" "postiz-start.sh downloads nothing at boot"
else
    tap "FAIL" "postiz-start.sh downloads nothing at boot"
fi

# Phase 1 total: 9 files + 6 exec + 8 systemd + 1 SSL + 4 MCP + 3 heap + 1 env + 2 offline = 34 tests

# ==================================================================
# Phase 2: Runtime service checks (systemd container)
# ==================================================================
echo "# --- Phase 2: Runtime service checks ---"

# Minimal .env for CI testing
ENVFILE=$(mktemp)
cat > "$ENVFILE" <<'ENV'
JWT_SECRET=ci-test-secret-not-for-production
DATABASE_URL=postgresql://postgres@127.0.0.1:5432/postiz
REDIS_URL=redis://127.0.0.1:6379
TEMPORAL_ADDRESS=127.0.0.1:7233
MAIN_URL=http://localhost:5000
FRONTEND_URL=http://localhost:5000
NEXT_PUBLIC_BACKEND_URL=http://localhost:5000/api
BACKEND_INTERNAL_URL=http://localhost:3000
STORAGE_PROVIDER=local
UPLOAD_DIRECTORY=/uploads
NEXT_PUBLIC_UPLOAD_DIRECTORY=/uploads
IS_GENERAL=true
NX_ADD_PLUGINS=false
DISABLE_REGISTRATION=true
ENV

echo "# Starting systemd container..."
$ENGINE run -d \
    --name "$CTR" \
    --systemd=always \
    --privileged \
    --cgroupns=host \
    --add-host=postiz.crunchtools.com:127.0.0.1 \
    -v "$ENVFILE":/etc/postiz/env:Z \
    "$IMAGE"

# Wait for PostgreSQL (up to 120s)
echo "# Waiting for PostgreSQL (up to 120s)..."
for i in $(seq 1 60); do
    if $ENGINE exec "$CTR" pg_isready -q 2>/dev/null; then
        echo "# PostgreSQL ready after $((i * 2))s"
        break
    fi
    sleep 2
done

# Wait for Temporal (up to 60s after PG)
echo "# Waiting for Temporal (up to 60s)..."
for i in $(seq 1 30); do
    if $ENGINE exec "$CTR" bash -c "timeout 1 bash -c 'echo > /dev/tcp/127.0.0.1/7233'" &>/dev/null; then
        echo "# Temporal ready after $((i * 2))s"
        break
    fi
    sleep 2
done

# Brief pause for nginx to finish starting
sleep 5

# Runtime check helper
run_check() {
    local desc="$1"; shift
    if $ENGINE exec "$CTR" "$@" &>/dev/null; then
        tap "PASS" "$desc"
    else
        tap "FAIL" "$desc"
    fi
}

run_check "PostgreSQL is ready" pg_isready
run_check "Valkey responds to PING" valkey-cli PING
run_check "Temporal port 7233 listening" \
    bash -c "timeout 2 bash -c 'echo > /dev/tcp/127.0.0.1/7233'"
# postiz-start.sh creates it with the temporal CLI; give postiz-app time to start
run_check "default Temporal namespace exists" \
    bash -c "for i in \$(seq 1 30); do temporal operator namespace describe --address 127.0.0.1:7233 --namespace default && exit 0; sleep 2; done; exit 1"
run_check "nginx port 5000 listening" \
    bash -c "timeout 2 bash -c 'echo > /dev/tcp/127.0.0.1/5000'"
run_check "nginx port 443 listening" \
    bash -c "timeout 2 bash -c 'echo > /dev/tcp/127.0.0.1/443'"
run_check "postiz database exists" \
    bash -c "psql -U postgres -lqt | grep -qw postiz"
run_check "temporal database exists" \
    bash -c "psql -U postgres -lqt | grep -qw temporal"
run_check "temporal_visibility database exists" \
    bash -c "psql -U postgres -lqt | grep -qw temporal_visibility"
run_check "HTTP response on port 5000" \
    bash -c "curl -s -o /dev/null http://localhost:5000/"
run_check "HTTPS response on port 443" \
    bash -c "curl -sk -o /dev/null https://localhost:443/"


# --- Backup and restore (RT #1495) ---
# The dump is only worth having if it restores, so CI proves the round trip on a
# throwaway container rather than trusting that a .sql.gz of the right size is good.
echo "# --- Backup and restore ---"

run_check "postiz-backup.sh runs clean" /usr/local/bin/postiz-backup.sh
run_check "dump passes gzip integrity check" \
    bash -c "gzip -t /root/.backups/postiz-latest.sql.gz"
run_check "dump contains the postiz database" \
    bash -c "gunzip -c /root/.backups/postiz-latest.sql.gz | grep -q 'CREATE DATABASE postiz'"
run_check "dump contains the temporal role" \
    bash -c "gunzip -c /root/.backups/postiz-latest.sql.gz | grep -q 'CREATE ROLE temporal'"

# Destructive on purpose, and deliberately last: --clean --if-exists drops and
# recreates every database in this cluster. Fine here, since the container is
# thrown away immediately after. ON_ERROR_STOP stays off because pg_dumpall
# --clean always emits a DROP ROLE for the role running the restore, which
# cannot succeed and is not a real failure. The assertions below are the gate.
echo "# Restoring the dump over the live CI cluster..."
$ENGINE exec "$CTR" bash -c \
    "gunzip -c /root/.backups/postiz-latest.sql.gz | psql -U postgres -d postgres -q" \
    >/dev/null 2>&1

run_check "postiz database survives a full restore" \
    bash -c "psql -U postgres -lqt | grep -qw postiz"
run_check "temporal schema_version survives a full restore" \
    bash -c "psql -U postgres -d temporal -tc \"SELECT 1 FROM schema_version LIMIT 1\" | grep -q 1"
run_check "temporal_visibility survives a full restore" \
    bash -c "psql -U postgres -d temporal_visibility -tc \"SELECT 1 FROM schema_version LIMIT 1\" | grep -q 1"
run_check "restored postiz database accepts connections" \
    bash -c "psql -U postgres -d postiz -tAc 'SELECT 1' | grep -q 1"

# Phase 2 total: 11 + 8 = 19 tests
# Grand total: 51 tests

# ==================================================================
# Summary
# ==================================================================
echo "#"
if [ "$FAIL" -eq 0 ]; then
    echo "# All $N tests passed"
else
    echo "# $FAIL of $N tests FAILED"
    echo "# --- Service status ---"
    $ENGINE exec "$CTR" systemctl --no-pager status \
        postgresql valkey nginx temporal postiz-app 2>&1 | sed 's/^/# /'
    echo "# --- Journal (last 50 lines) ---"
    $ENGINE exec "$CTR" journalctl --no-pager -n 50 2>&1 | sed 's/^/# /'
fi

exit $((FAIL > 0 ? 1 : 0))
