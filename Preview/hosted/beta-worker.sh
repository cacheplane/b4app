#!/bin/bash
# Dedicated AL2023 worker only. The operator stages both reviewed images first.
set -euo pipefail
umask 077
dir=/run/b4beta
scratch=/var/lib/b4beta-build
name=b4-beta-worker
label=run.b4.private-preview
builder_tag=b4-preview:builder
worker_env=(-e B4_PREVIEW_REPORT=/app/Preview/example/package/report.json)

refuse() {
  echo 'Worker check failed. Preserve the private grant, seed and ledger.' >&2
  exit 1
}

private_file() {
  local path="$dir/$1" info
  [[ -f "$path" && ! -L "$path" ]] || refuse
  info=$(stat -c '%u:%a:%h' "$path")
  [[ "$info" == 0:600:1 || "$info" == 0:400:1 ]] || refuse
}

inputs() {
  [[ -d "$dir" && "$(realpath "$dir")" == "$dir" && "$(stat -c '%u:%a' "$dir")" == 0:700 ]] || refuse
  for file in env grant.json ca.pem; do private_file "$file"; done
  if [[ "$1" == start || "$1" == drain || "$1" == rollback ]]; then private_file key; fi
  if [[ "$builder_tag" != b4-preview:builder ]]; then private_file report.json; fi
  if [[ "$1" == rollback ]]; then
    [[ "$builder_tag" != b4-preview:builder ]] || refuse
    private_file rollback.json
    worker_env+=(-e "B4_PREVIEW_ROLLBACK=$dir/rollback.json")
  fi
  # Never evaluate the operator's file as shell code or allow Node options.
  local line seen=' '
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^(B4_PREVIEW_(SUPERVISOR|DATABASE_URL|SEED|BUCKET)|B4_HOSTED_(ACCOUNT_ID|WORKSPACE)|AWS_REGION)=[a-zA-Z0-9./:%_@?=+-]+$ ]] || refuse
    [[ "$seen" != *" ${line%%=*} "* ]] || refuse
    seen+="${line%%=*} "
  done <"$dir/env"
  runtime=$(docker image inspect --format '{{.Id}}' b4-preview:beta)
  builder=$(docker image inspect --format '{{.Id}}' "$builder_tag")
  [[ "$runtime" =~ ^sha256:[a-f0-9]{64}$ && "$builder" =~ ^sha256:[a-f0-9]{64}$ && "$runtime" != "$builder" ]] || refuse
}

# Keep secrets out of docker inspect, command lines and image layers. Mount
# the directory so the running process sees atomic grant and key replacement.
run_worker() {
  local command=$1 credential=$dir/key
  if [[ "$command" == verify-key ]]; then credential=$candidate; fi
  shift
  docker run --init --pull=never --network host --read-only --cap-drop=ALL \
    --security-opt=no-new-privileges --ulimit core=0:0 --user=0:0 \
    --mount "type=bind,src=$dir,dst=$dir,readonly" \
    -e "NODE_EXTRA_CA_CERTS=$dir/ca.pem" -e AWS_EC2_METADATA_V1_DISABLED=true \
    -e "B4_PREVIEW_LANGSMITH_KEY_FILE=$credential" -e "B4_PREVIEW_GRANT=$dir/grant.json" \
    "${worker_env[@]}" \
    -e "B4_PREVIEW_BUILD_IMAGE=$builder" "$@" --entrypoint node "$runtime" \
    "--env-file=$dir/env" /app/Preview/hosted/supervisor.mjs "$command"
}

# Invoke the installed script with a private pipe. Keep the last working
# credential until a read-only check identifies the exact approved workspace.
rotate_key() (
  [[ ! -t 0 ]] || refuse
  candidate=$(mktemp "$dir/.key.XXXXXXXX")
  trap 'rm -f -- "$candidate"' EXIT
  head -c 4098 >"$candidate"
  private_file "$(basename "$candidate")"
  run_worker verify-key --rm --log-driver none >/dev/null
  mv -fT "$candidate" "$dir/key"
  echo 'Worker credential replaced.'
)

# Only touch a container we own. Stopping never drops remote deployment evidence.
stop_worker() {
  local state
  if ! docker container inspect "$name" >/dev/null 2>&1; then
    docker info >/dev/null # distinguish an absent container from an absent daemon
    return
  fi
  state=$(docker inspect --format '{{index .Config.Labels "run.b4.private-preview"}}' "$name")
  [[ "$state" == supervised ]] || refuse
  docker stop --time 180 "$name" >/dev/null
  docker container rm "$name" >/dev/null
}

# A window id selects only its reviewed inputs, builder and process. It is
# never a path supplied by a Mac, a bearer credential or a shell expression.
select_window() {
  [[ "$1" =~ ^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$ ]] || refuse
  dir="$dir/$1"
  scratch="$scratch-$1"
  name="$name-$1"
  builder_tag="$builder_tag-$1"
  worker_env=(-e "B4_PREVIEW_REPORT=$dir/report.json" -e "B4_PREVIEW_WINDOW=$1")
}

main() {
  [[ $EUID == 0 && ( $# == 1 || $# == 2 ) ]] || refuse
  if [[ $# == 2 ]]; then select_window "$2"; fi
  case "$1" in
    start|status|drain|receipts|rotate|rollback) inputs "$1" ;;
    stop) stop_worker; return ;;
    *) refuse ;;
  esac
  case "$1" in
    start|rollback)
      [[ -S /var/run/docker.sock && -x /usr/bin/docker && ! -L "$scratch" ]] || refuse
      install -d -m 700 -o root -g root "$scratch"
      [[ "$(realpath "$scratch")" == "$scratch" ]] || refuse
      local command=watch
      local -a flags=(-d --name "$name" --label "$label=supervised" --restart on-failure:5
        --log-opt max-size=2m --log-opt max-file=2 --stop-timeout 180)
      if [[ "$1" == rollback ]]; then
        command=rollback
        flags=(--rm --log-driver none)
      fi
      run_worker "$command" "${flags[@]}" \
        -e "TMPDIR=$scratch" --mount "type=bind,src=$scratch,dst=$scratch" \
        --mount type=bind,src=/usr/bin/docker,dst=/usr/bin/docker,readonly \
        --mount type=bind,src=/var/run/docker.sock,dst=/var/run/docker.sock
      if [[ "$1" == start ]]; then echo 'Supervisor launched. Check status and worker logs.'; fi
      ;;
    rotate) rotate_key ;;
    status) run_worker status --rm ;;
    drain)
      stop_worker
      run_worker drain --rm
      ;;
    receipts)
      tmp=$(mktemp "$dir/.receipts.XXXXXXXX")
      run_worker receipts --rm --log-driver none >"$tmp"
      mv -fT "$tmp" "$dir/receipts.json"
      echo 'Wrote private receipts.'
      ;;
  esac
}

if [[ "${BASH_SOURCE[0]:-$0}" == "$0" ]]; then main "$@"; fi
