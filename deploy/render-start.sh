#!/usr/bin/env bash
set -euo pipefail
: "${DATABASE_URL:?PostgreSQL runtime connection required}"
: "${MIGRATION_DATABASE_URL:?PostgreSQL migration connection required}"
: "${AUTH_SECRET:?authentication secret required}"
: "${ANALYTICS_SERVICE_TOKEN:?internal service token required}"
export PORT="${PORT:-10000}" API_PORT=4000 REDIS_URL=redis://127.0.0.1:6379
export ANALYTICS_SERVICE_URL=http://127.0.0.1:8000 STORAGE_DRIVER=simulated EMAIL_DRIVER=console
export NODE_OPTIONS="${NODE_OPTIONS:---max-old-space-size=96}"
DATABASE_URL="$MIGRATION_DATABASE_URL" node_modules/.bin/prisma migrate deploy --schema=packages/database/prisma/schema.prisma
unset MIGRATION_DATABASE_URL
pids=()
cleanup(){ trap - EXIT; for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done; wait || true; }
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
redis-server --bind 127.0.0.1 --save "" --appendonly no --maxmemory 24mb --maxmemory-policy noeviction & pids+=($!)
(cd /srv/analytics && /opt/python/bin/uvicorn app.main:app --host 127.0.0.1 --port 8000) & pids+=($!)
node apps/api/dist/server.js & pids+=($!)
WORKER_HEARTBEAT_FILE=/tmp/worksphere-worker-heartbeat node apps/api/dist/worker.js & pids+=($!)
(cd /srv/web && PORT=3000 HOSTNAME=127.0.0.1 node apps/web/server.js) & pids+=($!)
for uri in http://127.0.0.1:8000/ready http://127.0.0.1:4000/ready http://127.0.0.1:3000/; do
  ready=false
  for i in $(seq 1 90); do
    if curl -fsS --max-time 5 "$uri" >/dev/null; then ready=true; break; fi
    sleep 1
  done
  [[ "$ready" == true ]] || exit 1
done
for i in $(seq 1 30); do [[ -s /tmp/worksphere-worker-heartbeat ]] && break; sleep 1; done
[[ -s /tmp/worksphere-worker-heartbeat ]] || exit 1
caddy run --config deploy/Caddyfile.render --adapter caddyfile & pids+=($!)
wait -n "${pids[@]}"
exit 1
