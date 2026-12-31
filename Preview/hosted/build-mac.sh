#!/bin/bash
# Private Mac app, CLI and test starter. No team, provisioning, notary submission or installation.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
base=$PWD
# shellcheck disable=SC1091
. Preview/hosted/mac.sh

# Export only the reviewed source tree used by package.sh. Never copy a tester’s working
# directory, credentials, build output or git metadata into the invitation.
build_starter() (
  local directory=$1 tree archive
  [[ "$directory" == /* && -d "$directory" && ! -L "$directory" ]] ||
    hosted_error "Choose an existing local output directory by absolute path."
  [[ ! -e "$directory/B4-Release-Team.zip" && ! -L "$directory/B4-Release-Team.zip" ]] ||
    hosted_error "Move the previous starter archive aside first."
  tree=$(git rev-parse --verify HEAD:Preview/example/project)
  [[ "$tree" == 55703bb085eede064aefb75937bac6bf056f5c59 ]] ||
    hosted_error "Review the changed Release Team source against the beta service before packaging."
  archive=$(mktemp "$directory/.starter.XXXXXXXX")
  trap 'rm -f "$archive"' EXIT
  TZ=UTC git archive --format=zip --prefix='Release Team/' --mtime='2026-12-29T00:00:00Z' "$tree" > "$archive"
  unzip -tq "$archive" >/dev/null
  ln "$archive" "$directory/B4-Release-Team.zip"
  shasum -a 256 "$directory/B4-Release-Team.zip"
)

if [[ $# == 2 && "$1" == --starter-only ]]; then
  build_starter "$2"
  exit 0
fi
configuration=Debug
origin=
out="$hosted_app"
if [[ $# -ne 0 ]]; then
  if [[ $# != 2 || "$1" != --origin ]] || ! valid_hosted_origin "$2"; then
    hosted_error "Use build-mac.sh [--origin <approved HTTPS origin> | --starter-only <output directory>]."
  fi
  origin=$2
  configuration=Release-Local
  out="$base/dist/private-beta/Agent Workspace (Hosted).app"
  starter="$base/dist/private-beta/B4-Release-Team.zip"
  [[ ! -e "$starter" && ! -L "$starter" ]] || hosted_error "Move the previous starter archive aside first."
fi
if [[ -e "$out" || -L "$out" ]]; then
  echo "Quit the hosted app and move the previous hosted bundle aside first." >&2
  exit 1
fi
[[ "$(uname -m)" == arm64 && -f .build/workspace-state.json && -d .build/checkouts &&
   -d .build/repositories && -x .build/postgres/bin/postgres ]] || {
  echo "Use Apple silicon with the Swift packages and pinned PostgreSQL cached. See Preview/hosted/MAC.md." >&2
  exit 1
}
version=$(sed -n 's/.*public static let current = "\(.*\)".*/\1/p' Sources/Coordinator/Version.swift)
pg_version=$(sed -n 's/^PG_VERSION="\(.*\)"/\1/p' Scripts/fetch-postgres.sh)
[[ -n "$version" && -n "$pg_version" && "$(cat .build/postgres/VERSION)" == "$pg_version" ]] || {
  echo "Check the app version and cached PostgreSQL pin before building." >&2
  exit 1
}

# Keep generated plists, configuration, Swift package checkouts and derived data out of the real tree.
work=$(mktemp -d "${TMPDIR:-/tmp}/b4-hosted-mac.XXXXXX")
clean_hosted_build() {
  # Xcode automatically registers its scratch build product. Only unregister this temporary copy.
  local scratch="$work/derived/Build/Products/$configuration/Agent Workspace.app"
  local lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  if [[ -d "$scratch" && -x "$lsregister" ]]; then
    "$lsregister" -u "$scratch" >/dev/null 2>&1 || true
  fi
  rm -rf "$work"
}
trap clean_hosted_build EXIT
mkdir "$work/b4app" "$work/packages"
cp -R Apps Config LICENSE Package.swift Package.resolved Sources Tests project.yml "$work/b4app/"
cp -R .build/checkouts .build/repositories .build/workspace-state.json "$work/packages/"
cp Preview/hosted/Flavor-hosted.xcconfig "$work/b4app/Config/Flavor-local.xcconfig"
cd "$work/b4app"
xcodegen generate --spec project.yml
mkdir -p B4App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
cp Package.resolved B4App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/
for scheme in B4App-macOS agent-workspace; do
  echo "Building $scheme for the private Mac beta"
  xcodebuild build -project B4App.xcodeproj -scheme "$scheme" -configuration "$configuration" \
    -destination 'platform=macOS,arch=arm64' -jobs 2 -quiet \
    -derivedDataPath "$work/derived" -clonedSourcePackagesDirPath "$work/packages" \
    -skipPackageUpdates -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
    CODE_SIGNING_ALLOWED=NO CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= MARKETING_VERSION="$version"
done

products="$work/derived/Build/Products/$configuration"
app="$products/Agent Workspace.app"
contents="$app/Contents"
[[ "$(plutil -extract B4AppFlavor raw -o - "$contents/Info.plist")" == hosted &&
   "$(plutil -extract CFBundleIdentifier raw -o - "$contents/Info.plist")" == com.cacheplane.b4app.hosted &&
   ! -e "$contents/embedded.provisionprofile" && ! -e "$contents/Library/LaunchAgents" &&
   -f "$contents/Resources/b4app_WorkspaceStorage.bundle/Contents/Resources/SQL/registry/0001_registry.sql" &&
   -d "$contents/Resources/b4app_WorkspaceUI.bundle" ]] || {
  echo "The compiled app lacks the private profile or required resources." >&2
  exit 1
}
plutil -replace CFBundleDisplayName -string 'B4 Hosted Beta' "$contents/Info.plist"
if [[ -n "$origin" ]]; then
  plutil -insert B4HostedOrigin -string "$origin" "$contents/Info.plist"
  plutil -insert B4HostedConfiguration -string "$configuration" "$contents/Info.plist"
  plutil -replace NSHumanReadableCopyright -string 'Copyright (c) Brian Love. Private beta for invited testers.' "$contents/Info.plist"
fi
mkdir -p "$contents/SharedSupport" "$contents/Helpers"
ditto "$base/.build/postgres" "$contents/SharedSupport/postgres"
cp "$products/agent-workspace" "$contents/Helpers/"
python3 "$base/Scripts/package_notices.py" "$work/packages/checkouts" "$contents/Resources"
# Sign from the inside out, using only the local ad hoc identity.
while IFS= read -r -d '' path; do
  if file -b "$path" | grep -q 'Mach-O'; then
    codesign --force --timestamp=none --sign - "$path"
  fi
done < <(find "$contents/SharedSupport/postgres" "$contents/MacOS" -type f \
  \( -name '*.dylib' -o -perm -u+x \) -print0)
codesign --force --timestamp=none --sign - --identifier com.cacheplane.b4app.hosted.agent-workspace \
  "$contents/Helpers/agent-workspace"
codesign --force --timestamp=none --sign - "$app"
codesign --verify --deep --strict "$app"
mkdir -p "$(dirname "$out")"
ditto "$app" "$out"
cd "$base"
hosted_app=$out
if [[ -n "$origin" ]]; then
  verify_direct_app "$origin"
  build_starter "$base/dist/private-beta"
else
  verify_hosted_app
fi
echo "Built $out for local use on this Mac."
