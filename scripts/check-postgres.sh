#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
container="reminders-sql-check-$$"
docker run -d --rm --name "$container" \
  -e POSTGRES_PASSWORD=local_sql_check postgres:18 \
  -c track_commit_timestamp=on >/dev/null
trap 'docker stop "$container" >/dev/null 2>&1 || true' EXIT
for _ in $(seq 1 60); do
  if docker exec "$container" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
docker exec "$container" pg_isready -h 127.0.0.1 -U postgres
cat db/reminders-db.sql scripts/smoke.sql |
  docker exec -i "$container" psql -U postgres -d postgres -v ON_ERROR_STOP=1
