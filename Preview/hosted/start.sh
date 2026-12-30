#!/bin/bash
# Only the synthetic single-tenant lab. Every container start gets a fresh DB.
set -euo pipefail
umask 077
test "$B4_HOSTED_PILOT" = isolated
test "$TEST_DIRECTORY" = /pilot
test -d /pilot && test ! -e /pilot/fixture.json
pg=/var/lib/postgresql/b4hub-test-54512
install -d -m 700 -o postgres -g postgres "$pg"
printf '54512\n' >"$pg/port"
chown postgres:postgres "$pg/port"
runuser -u postgres -- /pg/initdb -A trust -D "$pg/data" >/dev/null
runuser -u postgres -- /pg/pg_ctl -D "$pg/data" -o '-h 127.0.0.1 -p 54512' -l "$pg/log" -w start >/dev/null

store=$(openssl rand -hex 32)
restore=$(openssl rand -hex 32)
B4HUB_PROJECT_STORAGE_TOKEN="$store" B4HUB_PROJECT_RESTORE_TOKEN="$restore" node storage.mjs &
storage=$!
DATABASE_URL=postgres://postgres@127.0.0.1:54512/postgres B4HUB_PROJECT_PORT=8081 \
    B4HUB_PROJECT_STORAGE_URL=http://127.0.0.1:8082 B4HUB_PROJECT_STORAGE_TOKEN="$store" \
    B4HUB_PROJECT_RESTORE_TOKEN="$restore" fixture &
companion=$!
unset store restore
for _ in {1..90}; do
    test ! -f /pilot/fixture.json || break
    kill -0 "$storage" "$companion"
    sleep 1
done
db=$(node -p 'new URL(require("/pilot/fixture.json").workerUrl).pathname')
[[ "$db" =~ ^/b4p_[a-f0-9]{32}$ ]]
DATABASE_ADMIN_URL="postgres://postgres@127.0.0.1:54512$db" b4hub protocol raise 2
B4HUB_SECRET_KEY="$(openssl rand -base64 32)" B4HUB_WEBAUTHN_RP_ID=hosted.invalid \
    B4HUB_SIGNUP=closed B4HUB_PUSH_SENDER=none B4HUB_PUBLIC_URL=http://127.0.0.1:18083 \
    DATABASE_URL="postgres://b4hub_app:pw-test@127.0.0.1:54512$db" b4hub serve --bind 127.0.0.1:8080 &
hub=$!
caddy run --config hosted/Caddyfile --adapter caddyfile &
proxy=$!
trap 'kill "$hub" "$proxy" "$storage" "$companion" 2>/dev/null || true' EXIT
wait -n "$hub" "$companion" "$storage" "$proxy"
exit 1
