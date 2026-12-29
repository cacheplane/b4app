#!/bin/bash
# Only the app role, never the RDS owner or worker credential. No Docker socket.
set -euo pipefail
umask 077
[[ "$(stat -c '%a:%u' /run/b4beta/web)" == 600:0 ]]
# The operator writes a fixed set of validated values, one per line.
while IFS= read -r line; do
  key=${line%%=*}
  value=${line#*=}
  case "$key" in
    DATABASE_URL|B4HUB_SECRET_KEY|B4HUB_PUBLIC_URL|B4HUB_WEBAUTHN_RP_ID|B4HUB_PROJECT_STORAGE_TOKEN|B4HUB_PROJECT_RESTORE_TOKEN|B4_PREVIEW_BUCKET) declare "$key=$value" ;;
    *) exit 1 ;;
  esac
done < /run/b4beta/web
[[ $B4HUB_PUBLIC_URL =~ ^https://[a-z0-9]{10}\.execute-api\.us-east-2\.amazonaws\.com$ ]]
[[ $DATABASE_URL == postgres://b4hub_app:* && "$DATABASE_URL" == *'?sslmode=verify-full&sslrootcert=/run/b4beta/ca.pem' ]]
B4HUB_PROJECT_STORAGE_TOKEN="$B4HUB_PROJECT_STORAGE_TOKEN" B4HUB_PROJECT_RESTORE_TOKEN="$B4HUB_PROJECT_RESTORE_TOKEN" \
  B4_PREVIEW_BUCKET="$B4_PREVIEW_BUCKET" AWS_REGION=us-east-2 AWS_EC2_METADATA_V1_DISABLED=true node storage.mjs &
storage=$!
B4HUB_PROJECT_STORAGE_TOKEN="$B4HUB_PROJECT_STORAGE_TOKEN" B4HUB_PROJECT_RESTORE_TOKEN="$B4HUB_PROJECT_RESTORE_TOKEN" \
  DATABASE_URL="$DATABASE_URL" B4HUB_PHONE_STATUS=1 B4HUB_PROJECT_STORAGE_URL=http://127.0.0.1:8082 b4-project-hub &
companion=$!
DATABASE_URL="$DATABASE_URL" B4HUB_SECRET_KEY="$B4HUB_SECRET_KEY" B4HUB_PUBLIC_URL="$B4HUB_PUBLIC_URL" \
  B4HUB_WEBAUTHN_RP_ID="$B4HUB_WEBAUTHN_RP_ID" B4HUB_SIGNUP=closed B4HUB_PUSH_SENDER=none b4hub serve --bind 127.0.0.1:8080 &
hub=$!
caddy run --config hosted/Beta.Caddyfile --adapter caddyfile &
proxy=$!
trap 'kill "$hub" "$proxy" "$storage" "$companion" 2>/dev/null || true' EXIT
wait -n "$hub" "$companion" "$storage" "$proxy"
exit 1
