#!/bin/bash
# Only the beta projects companion and loopback object store. ECS supplies the
# existing application URL. Neither the proxy nor Node receives that URL.
set +x
set -euo pipefail
umask 077
ulimit -c 0

validate() {
    # File-backed ECS secrets can end with one LF. Validate the remaining
    # URL in full, and give the companion exactly the value we validated.
    DATABASE_URL=${DATABASE_URL%$'\n'}
    local uuid='^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$'
    local nil=00000000-0000-0000-0000-000000000000
    local database='^postgres://b4hub_app:([a-zA-Z0-9._~-]|%[0-9A-Fa-f]{2})+@b4hub-test\.[a-z0-9]+\.us-east-2\.rds\.amazonaws\.com:5432/b4hub\?sslmode=verify-full&sslrootcert=/etc/ssl/certs/rds-global-bundle\.pem$'
    [[ $AWS_EXECUTION_ENV == AWS_ECS_FARGATE && $AWS_REGION == us-east-2 ]] || return 1
    [[ ${AWS_DEFAULT_REGION:-us-east-2} == us-east-2 ]] || return 1
    [[ $AWS_CONTAINER_CREDENTIALS_RELATIVE_URI == /v2/credentials/* ]] || return 1
    [[ ${AWS_CONTAINER_CREDENTIALS_RELATIVE_URI#/v2/credentials/} =~ $uuid ]] || return 1
    [[ $B4HUB_INVITED_ORG =~ $uuid && $B4HUB_INVITED_ORG != "$nil" ]] || return 1
    [[ $B4HUB_INVITED_OWNER =~ $uuid && $B4HUB_INVITED_OWNER != "$nil" ]] || return 1
    [[ $DATABASE_URL =~ $database && $B4_PREVIEW_BUCKET =~ ^b4-preview-[0-9a-f]{12}-data$ ]] || return 1
    [[ -z ${AWS_ACCESS_KEY_ID+x}${AWS_SECRET_ACCESS_KEY+x}${AWS_PROFILE+x} ]] || return 1
    [[ -z ${AWS_CONTAINER_CREDENTIALS_FULL_URI+x}${B4_PREVIEW_LOCAL_S3+x} ]]
}

isolate() {
    # Keep values in the shell. Export only the named inputs in each child.
    # An external env command would put sensitive values in process arguments.
    local key
    while IFS= read -r key; do
        export -n "${key?}"
    done < <(compgen -e)
    export PATH=/usr/local/bin:/usr/bin:/bin
    # The image runs as a numeric UID without a passwd entry. The AWS SDK
    # and Caddy need a home even when neither reads a user configuration.
    HOME=$(mktemp -d /tmp/b4-web.XXXXXXXX)
    export HOME
}

storage() {
    export B4HUB_PROJECT_STORAGE_TOKEN B4HUB_PROJECT_RESTORE_TOKEN B4_PREVIEW_BUCKET
    export AWS_REGION AWS_CONTAINER_CREDENTIALS_RELATIVE_URI AWS_EC2_METADATA_DISABLED=true
    exec node storage.mjs
}

companion() {
    export DATABASE_URL B4HUB_INVITED_ORG B4HUB_INVITED_OWNER
    export B4HUB_PROJECT_STORAGE_TOKEN B4HUB_PROJECT_RESTORE_TOKEN
    export B4HUB_PROJECT_STORAGE_URL=http://127.0.0.1:8082
    exec b4-project-hub
}

proxy() {
    exec caddy run --config hosted/Shared.Caddyfile --adapter caddyfile
}

status() {
    curl --disable --noproxy '*' --silent --max-time 1 -o /dev/null -w '%{http_code}' "$1"
}

ready() {
    # Storage deliberately uses the same 400 for every refused request.
    # The project companion requires a Mac session and responds with 401.
    [[ $(status "$1/") == 400 && $(status "$2/v1/projects/backups") == 401 ]]
}

main() {
    validate || exit 1
    isolate
    test -s /etc/ssl/certs/rds-global-bundle.pem
    B4HUB_PROJECT_STORAGE_TOKEN=$(openssl rand -hex 32)
    B4HUB_PROJECT_RESTORE_TOKEN=$(openssl rand -hex 32)
    [[ $B4HUB_PROJECT_STORAGE_TOKEN != "$B4HUB_PROJECT_RESTORE_TOKEN" ]]

    local children=()
    trap 'kill "${children[@]}" 2>/dev/null || true' EXIT
    trap 'exit 1' INT TERM
    storage &
    children+=("$!")
    companion &
    children+=("$!")
    unset DATABASE_URL B4HUB_PROJECT_STORAGE_TOKEN B4HUB_PROJECT_RESTORE_TOKEN
    # Expose the marker only after both listeners have rejected an anonymous read.
    for _ in {1..45}; do
        kill -0 "${children[@]}"
        if ready http://127.0.0.1:8082 http://127.0.0.1:8081; then
            proxy &
            children+=("$!")
            wait -n
            exit 1
        fi
        sleep 1
    done
    exit 1
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main; fi
