#!/bin/bash
# Explicit, separate release operation. Never modifies the operator bundle or the built input.
set -euo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
# shellcheck disable=SC1091
. Preview/hosted/mac.sh

release_hosted_mac() {
  [[ ( $# == 3 || $# == 4 ) && "$1" == --submit ]] ||
    hosted_error "Usage: notarize-mac.sh --submit <approved HTTPS origin> <Developer ID Application identity> [notary profile]"
  local origin=$2 identity=$3 profile=${4-b4app} team
  valid_hosted_origin "$origin" || hosted_error "Check the approved private beta origin."
  [[ "$identity" =~ ^Developer\ ID\ Application:\ .+\ \(([A-Z0-9]{10})\)$ ]] ||
    hosted_error "Supply the full Developer ID Application identity including the team."
  team=${BASH_REMATCH[1]}
  [[ "$profile" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]] || hosted_error "Invalid notary profile name."
  local output="$hosted_root/dist/private-beta" name='Agent Workspace (Hosted).app'
  local hosted_app="$output/$name" version archive path result accepted submission assessment
  [[ ! -L "$output" && ! -L "$hosted_app" ]] || hosted_error "Use a local private beta build."
  verify_direct_app "$origin"
  version=$(plutil -extract CFBundleShortVersionString raw -o - "$hosted_app/Contents/Info.plist")
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || hosted_error "Check the private beta version."
  archive="$output/B4-Hosted-Beta-$version.zip"
  [[ ! -e "$archive" && ! -L "$archive" ]] || hosted_error "Move the previous release zip aside first."

  # Keep the original app intact even if signing, submission, stapling or assessment fails.
  work=$(mktemp -d "$output/.notarize.XXXXXXXX")
  trap 'rm -rf "$work"' EXIT
  ditto "$hosted_app" "$work/$name"
  hosted_app="$work/$name"
  verify_direct_app "$origin"
  local contents="$hosted_app/Contents"
  local -a signing=(--force --options runtime --timestamp --sign "$identity")
  find "$contents/SharedSupport/postgres" "$contents/MacOS" -type f -print0 > "$work/files"
  while IFS= read -r -d '' path; do
    if [[ "$(file -b "$path")" == *Mach-O* ]]; then
      codesign "${signing[@]}" "$path"
      codesign --verify --strict "$path"
    fi
  done < "$work/files"
  codesign "${signing[@]}" --identifier com.cacheplane.b4app.hosted.agent-workspace \
    "$contents/Helpers/agent-workspace"
  codesign "${signing[@]}" "$hosted_app"
  verify_direct_app "$origin"
  for path in "$hosted_app" "$contents/Helpers/agent-workspace"; do
    result=$(codesign -dv --verbose=4 "$path" 2>&1)
    if ! grep -Fxq "TeamIdentifier=$team" <<< "$result" ||
      ! grep -Fxq "Authority=$identity" <<< "$result" ||
      ! grep -q 'flags=.*(.*runtime.*)' <<< "$result"; then
      hosted_error "Check Developer ID, team and hardened runtime."
    fi
  done
  ditto -c -k --keepParent "$hosted_app" "$work/submit.zip"
  xcrun notarytool submit "$work/submit.zip" --keychain-profile "$profile" --wait \
    --output-format json > "$work/result.json"
  submission=$(plutil -extract id raw -o - "$work/result.json")
  accepted=$(plutil -extract status raw -o - "$work/result.json")
  echo "Notary submission $submission returned $accepted."
  [[ "$accepted" == Accepted ]] || hosted_error "Apple did not accept this submission."
  xcrun stapler staple "$hosted_app"
  xcrun stapler validate "$hosted_app"
  verify_direct_app "$origin"
  assessment=$(spctl --assess --type execute -vv "$hosted_app" 2>&1) ||
    hosted_error "Gatekeeper did not accept the stapled app."
  grep -Fq 'source=Notarized Developer ID' <<< "$assessment" ||
    hosted_error "Check Gatekeeper's notarized Developer ID verdict."
  ditto -c -k --keepParent "$hosted_app" "$work/release.zip"
  # Exclusive publish, on the same volume. No network distribution.
  ln "$work/release.zip" "$archive"
  shasum -a 256 "$archive"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  PATH=/usr/bin:/bin:/usr/sbin:/sbin
  release_hosted_mac "$@"
fi
