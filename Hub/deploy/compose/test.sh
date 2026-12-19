#!/usr/bin/env bash
# Smoke-tests the production Compose profile against one image: brings the stack up with random
# secrets in a scratch copy, checks /readyz, the migrate exit code, that `hub` never sees the
# admin URL, and that it reads the secret key from a file, then tears everything down. Usage: test.sh <image-ref>
# Needs docker with Compose v2, curl, openssl. Uses 127.0.0.1:${B4HUB_LOCAL_PORT:-18080}.
set -euo pipefail

image="${1:?usage: test.sh <image-ref>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
project="b4hub-smoke-$$"
port="${B4HUB_LOCAL_PORT:-18080}"

compose() {
  docker compose -p "$project" -f "$work/compose.yaml" -f "$work/compose.local.yaml" --env-file "$work/.env" "$@"
}

cleanup() {
  status=$?
  if [ "$status" -ne 0 ]; then
    echo "--- failed (exit $status); container state and logs ---" >&2
    compose ps -a >&2 || true
    compose logs --no-color --tail 40 >&2 || true
  fi
  compose down -v --remove-orphans >&2 || true
  rm -rf "$work"
  exit "$status"
}
trap cleanup EXIT

cp "$here/compose.yaml" "$here/compose.local.yaml" "$here/Caddyfile" "$work/"
mkdir "$work/secrets"
umask 077
pg="$(openssl rand -hex 24)"
app="$(openssl rand -hex 24)"
printf '%s' "$pg" > "$work/secrets/postgres_password"
printf 'postgres://postgres:%s@db:5432/b4hub' "$pg" > "$work/secrets/database_admin_url"
printf 'postgres://b4hub_app:%s@db:5432/b4hub' "$app" > "$work/secrets/database_url"
openssl rand -base64 32 | tr -d '\n' > "$work/secrets/secret_key"
chmod 0644 "$work"/secrets/*   # containers run as other uids; the files live in a throwaway dir
cat > "$work/.env" <<ENV
B4HUB_IMAGE=$image
B4HUB_VERSION=unused-when-B4HUB_IMAGE-is-set
B4HUB_PUBLIC_URL=http://localhost:$port
B4HUB_WEBAUTHN_RP_ID=localhost
B4HUB_SIGNUP=closed
CADDY_HOSTNAME=localhost
B4HUB_LOCAL_PORT=$port
ENV

# Shared runners sometimes exhaust ECR Public's anonymous quota. Only change the scratch
# overlay for a throttled official PostgreSQL pull. The hub digest and deployed files stay fixed.
if [[ "${GITHUB_ACTIONS:-}" == true ]] && ! compose pull db >"$work/pull.log" 2>&1; then
  cat "$work/pull.log" >&2
  if ! grep -qi 'toomanyrequests' "$work/pull.log" ||
    [[ "$(compose config --images db)" != public.ecr.aws/docker/library/postgres:17 ]]; then
    exit 1
  fi
  echo "::warning::PostgreSQL pull throttled, using Google's Docker Hub mirror"
  printf '\n  db:\n    image: mirror.gcr.io/library/postgres:17\n' >> "$work/compose.local.yaml"
fi

compose up -d --wait --wait-timeout 180

body="$(curl -fsS "http://127.0.0.1:$port/readyz")"
echo "readyz: $body"
case "$body" in *minClientProtocol*) ;; *) echo "readyz lacks minClientProtocol" >&2; exit 1 ;; esac

migrate_state="$(compose ps -a --format '{{.Service}} {{.State}} {{.ExitCode}}' | grep '^migrate ' || true)"
echo "migrate: $migrate_state"
[ "$migrate_state" = "migrate exited 0" ] || { echo "migrate did not exit 0" >&2; exit 1; }

hub_id="$(compose ps -q hub)"
hub_env="$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$hub_id")"
if grep -q '^DATABASE_ADMIN_URL' <<<"$hub_env"; then
  echo "hub container has DATABASE_ADMIN_URL*" >&2
  exit 1
fi
grep -q '^DATABASE_URL_FILE=' <<<"$hub_env" || { echo "hub lacks DATABASE_URL_FILE" >&2; exit 1; }
grep -q '^B4HUB_SECRET_KEY_FILE=' <<<"$hub_env" || { echo "hub lacks B4HUB_SECRET_KEY_FILE" >&2; exit 1; }
if grep -q '^B4HUB_SECRET_KEY=' <<<"$hub_env"; then
  echo "hub container has the secret key in its environment" >&2
  exit 1
fi
migrate_id="$(compose ps -a -q migrate)"
if docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$migrate_id" | grep -q '^B4HUB_SECRET_KEY'; then
  echo "migrate container has B4HUB_SECRET_KEY*" >&2
  exit 1
fi
# Each binding's HostIp is bracketed so a blank one (Docker's "all interfaces") shows up as []
# and fails, instead of vanishing as whitespace.
hosts="$(docker inspect --format '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}[{{.HostIp}}] {{end}}{{end}}' "$hub_id")"
if [ -z "$hosts" ] || tr ' ' '\n' <<<"$hosts" | grep -v -e '^$' -e '^\[127\.0\.0\.1\]$' | grep -q .; then
  echo "hub must publish only on 127.0.0.1 (got: ${hosts:-no bindings}; [] means all interfaces)" >&2
  exit 1
fi

echo "compose smoke test passed"
