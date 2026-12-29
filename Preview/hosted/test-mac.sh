#!/bin/bash
# All checks use shell fixtures. No listener, SSM session, Keychain, or running app is required.
set -eu
cd "$(dirname "$0")"
# shellcheck disable=SC1091
. ./mac.sh
verify_hosted_app() { :; }
lsof() { printf 'p123\nf3\nn%s:18083\n' "$fixture_listener"; }
ps() { printf '%s\n' "$fixture_binary"; }
curl() {
  case "$*" in
    *"/hosted-beta") printf '%s\n:200' "$fixture_marker" ;;
    *"/readyz") printf '%s\n:200' "$fixture_facts" ;;
    *) return 2 ;;
  esac
}
uuidgen() { echo 'CCBBAADD-0123-4567-8901-AAABBBCCCDDD'; }
hosted_cli() { printf '%s\n' "$*"; }
refuses() {
  if (hosted_mac "$@") >/dev/null 2>&1; then
    echo "Expected rejection of $1." >&2
    exit 1
  fi
}
fixture_listener=127.0.0.1
fixture_binary=/usr/bin/ssh
fixture_marker=b4-isolated-preview-v1
fixture_facts='{"ok":true,"migrations":"current","minClientProtocol":2,"supportedClientProtocol":2,"relay":"ok","instances":"ok"}'
hosted_mac check >/dev/null
fixture_listener=0.0.0.0 refuses join
fixture_binary=/usr/bin/nc refuses join
fixture_binary=/usr/bin/notssh refuses join
fixture_marker=other refuses join
fixture_facts='{"ok":true}' refuses join
fixture_facts="$(jq '.minClientProtocol=1' <<< "$fixture_facts")" refuses join
fixture_facts="$(jq '.maintenance="read_only"' <<< "$fixture_facts")" refuses join
refuses join extra-argument
refuses hub join https://example.invalid
[[ "$(hosted_mac join)" == 'hub join http://127.0.0.1:18083 --name Pilot Mac CCBBAADD' ]]
[[ "$(hosted_mac project-sync backups)" == 'project-sync backups' ]]
echo 'Hosted Mac command checks passed.'
