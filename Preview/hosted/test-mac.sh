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
origin=https://b4mac12345.execute-api.us-east-2.amazonaws.com
valid_hosted_origin "$origin"
valid_hosted_origin https://preview.test.b4.run
valid_hosted_origin https://hub.test.b4.run
for invalid in https://hub.b4.run http://hub.test.b4.run https://hub.test.b4.run/ \
    https://hub.test.b4.run.other.test https://hub.test.b4.run:443 http://127.0.0.1:18083 \
    "${origin}/" "${origin}?next" "${origin}@other.test" "${origin}.other.test" \
    "${origin}:443" "${origin/us-east-2/us-west-2}"; do
  if valid_hosted_origin "$invalid"; then exit 1; fi
done

# The tester needs only the reviewed files, even if the operator has edited their own copy.
(
  scratch=$(mktemp -d)
  trap 'rm -rf "$scratch"' EXIT
  folder="$scratch/beta starter"
  mkdir "$folder" "$scratch/expected"
  digest=$(./build-mac.sh --starter-only "$folder")
  archive="$folder/B4-Release-Team.zip"
  [[ "$digest" == "$(shasum -a 256 "$archive")" ]]
  unzip -q "$archive" -d "$folder"
  git -C "$hosted_root" archive HEAD:Preview/example/project | tar -x -C "$scratch/expected"
  diff -r "$scratch/expected" "$folder/Release Team"
  if ./build-mac.sh --starter-only "$folder" >/dev/null 2>&1; then exit 1; fi
  ln -s "$folder" "$scratch/B4-Release-Team.zip"
  if ./build-mac.sh --starter-only "$scratch" >/dev/null 2>&1; then exit 1; fi
)

# Test the complete release sequence against a disposable fixture. No actual signing,
# notary, credential or Gatekeeper operation is allowed in this test.
# shellcheck disable=SC1091,SC2034,SC2329
(
  . ./notarize-mac.sh
  scratch=$(mktemp -d)
  trap 'rm -rf "$scratch"' EXIT
  hosted_root="$scratch"
  folder="$scratch/dist/private-beta"
  mkdir -p "$folder/Agent Workspace (Hosted).app/Contents/"{SharedSupport/postgres,Helpers,MacOS}
  identity='Developer ID Application: Example (A1B2C3D4E5)'
  fixture_origin=https://hub.test.b4.run
  verify_hosted_app() { :; }
  plutil() {
    case "$2" in
      B4HostedOrigin) echo "$fixture_origin" ;;
      B4HostedConfiguration) echo Release-Local ;;
      CFBundleShortVersionString) echo 0.1.5 ;;
      id) echo test ;;
      status) echo "$verdict" ;;
      *) return 1 ;;
    esac
  }
  codesign() {
    if [[ "$1" == -dv ]]; then
      printf 'Authority=%s\nTeamIdentifier=A1B2C3D4E5\nflags=0x10000(runtime)\n' "$identity"
    fi
  }
  ditto() {
    if [[ "$1" == -c ]]; then touch "$5"; else cp -R "$1" "$2"; fi
  }
  xcrun() { echo "$*" >> "$scratch/calls"; }
  spctl() { echo 'source=Notarized Developer ID'; }
  refused_release() {
    if (release_hosted_mac "$@") >/dev/null 2>&1; then exit 1; fi
  }
  refused_release
  refused_release --submit "$origin" -
  refused_release --submit https://hub.b4.run "$identity"
  refused_release --submit "$origin" "$identity"
  origin=$fixture_origin
  [[ ! -e "$scratch/calls" ]]
  verdict=Invalid
  refused_release --submit "$origin" "$identity"
  zip="$folder/B4-Hosted-Beta-0.1.5.zip"
  [[ ! -e "$zip" ]]
  verdict=Accepted
  (release_hosted_mac --submit "$origin" "$identity") >/dev/null
  [[ -f "$zip" ]]
  grep -q -- '--keychain-profile b4app --wait' "$scratch/calls"
  grep -q 'stapler validate' "$scratch/calls"
  refused_release --submit "$origin" "$identity"
)
echo 'Hosted Mac command checks passed.'
