#!/bin/bash
# Only the Mac-only signed bundle, hard-coded origin, and explicitly requested action.
set -eu
hosted_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
hosted_app="$hosted_root/dist/Agent Workspace (Hosted).app"
hosted_url=http://127.0.0.1:18083

hosted_error() {
  echo "$1" >&2
  exit 1
}

verify_hosted_app() {
  local plist="$hosted_app/Contents/Info.plist"
  [[ -x "$hosted_app/Contents/Helpers/agent-workspace" &&
     ! -e "$hosted_app/Contents/Library/LaunchAgents" &&
     "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" == com.cacheplane.b4app.hosted &&
     "$(plutil -extract B4AppFlavor raw -o - "$plist")" == hosted &&
     "$(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw -o - "$plist")" == b4app-hosted ]] ||
    hosted_error "Build the private Mac app with Preview/hosted/build-mac.sh first."
  codesign --verify --deep --strict "$hosted_app" || hosted_error "The hosted app signature is invalid."
}

hosted_probe() {
  local reply
  reply=$(curl --disable --fail --silent --noproxy '*' --proto '=http' --max-time 6 \
    --max-filesize 8192 --write-out ':%{http_code}' "$hosted_url/$1") || return 1
  [[ "$reply" == *:200 ]] || return 1
  printf '%s' "${reply%:200}"
}

check_hosted_tunnel() {
  local listener pid marker facts
  listener=$(lsof -nP -a -u "$(id -u)" -iTCP:18083 -sTCP:LISTEN -Fpn 2>/dev/null | sed -E '/^f[0-9]+$/d') ||
    hosted_error "Start the private Session Manager tunnel on 127.0.0.1 port 18083."
  pid=${listener%%$'\n'*}
  [[ "$pid" =~ ^p[0-9]+$ && "$listener" == "$pid"$'\nn127.0.0.1:18083' &&
     "$(ps -p "${pid#p}" -o comm=)" =~ (^|/)ssh$ ]] ||
    hosted_error "Port 18083 must belong only to your loopback SSH tunnel through Session Manager."
  if ! marker=$(hosted_probe hosted-beta) || [[ "$marker" != b4-isolated-preview-v1 ]]; then
    hosted_error "The tunnel does not reach the private beta proxy."
  fi
  if ! facts=$(hosted_probe readyz) || ! jq -e '
    .ok == true and .migrations == "current" and .relay == "ok" and .instances == "ok"
    and .minClientProtocol == 2 and (.supportedClientProtocol | type == "number" and . >= 2)
    and .maintenance == null' >/dev/null 2>&1 <<< "$facts"; then
    hosted_error "The private Hub must be healthy, writable and running protocol 2."
  fi
}

hosted_cli() {
  "$hosted_app/Contents/Helpers/agent-workspace" "$@"
}

hosted_mac() {
  local action=${1:-}
  [[ $# == 1 || ( "$action" == project-sync && $# -ge 2 ) ]] ||
    hosted_error "Use mac.sh verify|check|open|join|status|leave|logout or mac.sh project-sync <command>."
  verify_hosted_app
  if [[ "$action" == verify ]]; then
    echo "Verified the private Mac app and bundled CLI."
    return
  fi
  check_hosted_tunnel
  case "$action" in
    check) echo "Private Mac app, loopback Session Manager tunnel and protocol 2 Hub are ready." ;;
    open) open "$hosted_app" ;;
    join) hosted_cli hub join "$hosted_url" --name "Pilot Mac $(uuidgen | cut -c1-8)" ;;
    status) hosted_cli hub status && hosted_cli project-sync status ;;
    logout) hosted_cli account logout ;;
    leave) hosted_cli hub leave ;;
    project-sync) hosted_cli "$@" ;;
    *) hosted_error "Unknown private Mac action." ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  PATH=/usr/bin:/bin:/usr/sbin:/sbin
  hosted_mac "$@"
fi
