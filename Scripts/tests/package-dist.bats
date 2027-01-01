#!/usr/bin/env bats
# Scripts/package-dist.sh: packaging one flavour replaces only that flavour's outputs in dist/, so
# the prod, Beta, and Local apps can sit side by side there (2026-11-10 a Local build emptied dist/
# and took the prod and Beta apps whose coordinators were running). And a packaged build's symbols are
# kept, never under the real ~/.b4app here.

setup() {
  PATH="$BATS_TEST_DIRNAME/stubs:$PATH"
  export B4APP_SYMBOLS_DIR="$BATS_TEST_TMPDIR/symbols"
  # shellcheck source=Scripts/package-dist.sh
  . "$BATS_TEST_DIRNAME/../package-dist.sh"
  DIST="$BATS_TEST_TMPDIR/dist"
  mkdir -p "$DIST/Agent Workspace.app/Contents" "$DIST/Agent Workspace (Beta).app/Contents" \
    "$DIST/Agent Workspace (Local).app/Contents" "$DIST/ios"
  touch "$DIST/Agent-Workspace-0.1.0.zip" "$DIST/Agent-Workspace-0.0.9.zip" \
    "$DIST/Agent-Workspace-Beta-0.1.0.zip" "$DIST/Agent-Workspace-Local-0.1.0.zip" \
    "$DIST/notarize-0.1.0.json" "$DIST/notarize-Beta-0.1.0.json" "$DIST/ios/B4App.ipa"
}

left() { (cd "$DIST" && find . -mindepth 1 -maxdepth 1 | sed 's|^\./||' | LC_ALL=C sort | tr '\n' '|'); }

@test "packaging prod clears only prod's app, zips, and notarization results" {
  clear_flavour_outputs "$DIST" "" ""
  [ "$(left)" = "Agent Workspace (Beta).app|Agent Workspace (Local).app|Agent-Workspace-Beta-0.1.0.zip|Agent-Workspace-Local-0.1.0.zip|ios|notarize-Beta-0.1.0.json|" ]
}

@test "packaging Local leaves the prod and Beta apps alone" {
  clear_flavour_outputs "$DIST" " (Local)" "-Local"
  [ -d "$DIST/Agent Workspace.app" ]
  [ -d "$DIST/Agent Workspace (Beta).app" ]
  [ ! -e "$DIST/Agent Workspace (Local).app" ]
  [ ! -e "$DIST/Agent-Workspace-Local-0.1.0.zip" ]
  [ -e "$DIST/Agent-Workspace-0.1.0.zip" ]
  [ -e "$DIST/notarize-0.1.0.json" ]
  [ -e "$DIST/ios/B4App.ipa" ]
}

@test "a missing dist/ is created" {
  clear_flavour_outputs "$BATS_TEST_TMPDIR/fresh" " (Beta)" "-Beta"
  [ -d "$BATS_TEST_TMPDIR/fresh" ]
}

# binary <path> <uuid line>…: a stand-in executable, whose lines the stub dwarfdump prints as UUIDs.
binary() { mkdir -p "$(dirname "$1")" && printf '%s\n' "${@:2}" > "$1"; }
# pair <name> <uuid line>…: build/<name> and build/<name>.dSYM with the same UUIDs.
pair() {
  binary "$BATS_TEST_TMPDIR/build/$1" "${@:2}"
  binary "$BATS_TEST_TMPDIR/build/$1.dSYM/Contents/Resources/DWARF/$1" "${@:2}"
}
kept() { (cd "$B4APP_SYMBOLS_DIR" 2>/dev/null && find . -mindepth 1 -maxdepth 1 | sed 's|^\./||' | LC_ALL=C sort); }

@test "a build's symbols are kept together under its flavour and the UTC time" {
  pair "Agent Workspace" "AAAA (arm64)"
  pair agent-workspace "BBBB (arm64)"
  cd "$BATS_TEST_TMPDIR/build"
  run keep_symbols prod "Agent Workspace" "Agent Workspace.dSYM" agent-workspace agent-workspace.dSYM
  [ "$status" -eq 0 ]
  kept | grep -Eqx 'prod-[0-9]{8}T[0-9]{6}Z'
  [ "$(kept | wc -l)" -eq 1 ]
  [ "$(cat "$B4APP_SYMBOLS_DIR/$(kept)/Agent Workspace.dSYM/Contents/Resources/DWARF/Agent Workspace")" = "AAAA (arm64)" ]
  [ -d "$B4APP_SYMBOLS_DIR/$(kept)/agent-workspace.dSYM" ]
}

@test "symbols of another build stop the packaging and nothing is kept" {
  pair app "AAAA (arm64)"
  pair cli "BBBB (arm64)"
  cd "$BATS_TEST_TMPDIR/build"
  binary cli "CCCC (arm64)"
  run keep_symbols prod app app.dSYM cli cli.dSYM
  [ "$status" -eq 1 ]
  grep -qF "cli.dSYM" <<< "$output"
  [ -z "$(kept)" ]
}

@test "a universal binary matches in either order, and not with one architecture missing" {
  pair app "AAAA (arm64)" "BBBB (x86_64)"
  cd "$BATS_TEST_TMPDIR/build"
  binary app "BBBB (x86_64)" "AAAA (arm64)"
  run keep_symbols prod app app.dSYM
  [ "$status" -eq 0 ]
  binary app.dSYM/Contents/Resources/DWARF/app "AAAA (arm64)"
  run keep_symbols beta app app.dSYM
  [ "$status" -eq 1 ]
}

@test "missing symbols, or a pair with no UUID, are a failure and not a match" {
  pair app "AAAA (arm64)"
  pair bare ""
  cd "$BATS_TEST_TMPDIR/build"
  run keep_symbols prod app gone.dSYM
  [ "$status" -eq 1 ]
  run keep_symbols prod bare bare.dSYM
  [ "$status" -eq 1 ]
  [ -z "$(kept)" ]
}

@test "the newest five of a flavour stay and nothing else is touched" {
  pair app "AAAA (arm64)"
  for day in 1 2 3 4 5 6; do mkdir -p "$B4APP_SYMBOLS_DIR/prod-2026010${day}T000000Z"; done
  mkdir -p "$B4APP_SYMBOLS_DIR/prod-ios-20250101T000000Z" "$B4APP_SYMBOLS_DIR/beta-20250101T000000Z" \
    "$B4APP_SYMBOLS_DIR/prod-notes"
  cd "$BATS_TEST_TMPDIR/build"
  run keep_symbols prod app app.dSYM
  [ "$status" -eq 0 ]
  [ "$(kept | grep -c '^prod-[0-9]')" -eq 5 ]
  [ ! -e "$B4APP_SYMBOLS_DIR/prod-20260102T000000Z" ]
  [ -d "$B4APP_SYMBOLS_DIR/prod-20260103T000000Z" ]
  [ -d "$B4APP_SYMBOLS_DIR/prod-ios-20250101T000000Z" ]
  [ -d "$B4APP_SYMBOLS_DIR/beta-20250101T000000Z" ]
  [ -d "$B4APP_SYMBOLS_DIR/prod-notes" ]
}

@test "a copy that fails leaves no half set and removes no old one" {
  pair app "AAAA (arm64)"
  for day in 1 2 3 4 5; do mkdir -p "$B4APP_SYMBOLS_DIR/prod-2026010${day}T000000Z"; done
  cd "$BATS_TEST_TMPDIR/build"
  cp() { return 1; }
  run keep_symbols prod app app.dSYM
  [ "$status" -eq 1 ]
  [ "$(kept | wc -l)" -eq 5 ]
}

@test "symbols go to ~/.b4app/symbols unless told otherwise" {
  pair app "AAAA (arm64)"
  cd "$BATS_TEST_TMPDIR/build"
  unset B4APP_SYMBOLS_DIR
  HOME="$BATS_TEST_TMPDIR/home" run keep_symbols beta app app.dSYM
  [ "$status" -eq 0 ]
  [ "$(find "$BATS_TEST_TMPDIR/home/.b4app/symbols" -name app.dSYM | wc -l)" -eq 1 ]
}

# call <script>: the script's own keep_symbols command, run with stand-in variables and only printed.
call() {
  sed -n '/^keep_symbols /,/[^\\]$/p' "$BATS_TEST_DIRNAME/../$1" > "$BATS_TEST_TMPDIR/call.sh"
  [ -s "$BATS_TEST_TMPDIR/call.sh" ]
  # shellcheck disable=SC1091,SC2034
  (
    keep_symbols() { printf '%s\n' "$@"; }
    FLAVOR=beta APP=app WRAPPER=wrapper BIN=bin DERIVED=derived XCODE_CONFIG=Release-Beta
    ARCHIVE=archive OUT=out
    . "$BATS_TEST_TMPDIR/call.sh"
  )
}
line() { grep -n -m1 -F -- "$2" "$BATS_TEST_DIRNAME/../$1" | cut -d: -f1; }

@test "package.sh keeps the app's, the coordinator's and the CLI's symbols before it zips" {
  [ "$(call package.sh)" = "beta
app/Contents/MacOS/Agent Workspace
derived/Build/Products/Release-Beta/Agent Workspace.app.dSYM
wrapper/Contents/MacOS/b4app-coordinator
bin/b4app-coordinator.dSYM
app/Contents/Helpers/agent-workspace
bin/agent-workspace.dSYM" ]
  [ "$(line package.sh 'keep_symbols "$FLAVOR"')" -lt "$(line package.sh 'echo "==> Zipping"')" ]
}

@test "upload-ios.sh keeps the app's and the widget's symbols before it uploads" {
  [ "$(call upload-ios.sh)" = "beta-ios
out/ipa/Payload/Agent Workspace.app/Agent Workspace
archive/dSYMs/Agent Workspace.app.dSYM
out/ipa/Payload/Agent Workspace.app/PlugIns/B4App-iOSWidget.appex/B4App-iOSWidget
archive/dSYMs/B4App-iOSWidget.appex.dSYM" ]
  # After the dry run's exit, so that a dry run pushes no shipped build's symbols out.
  [ "$(line upload-ios.sh 'not uploaded.')" -lt "$(line upload-ios.sh 'keep_symbols "$FLAVOR-ios"')" ]
  [ "$(line upload-ios.sh 'keep_symbols "$FLAVOR-ios"')" -lt "$(line upload-ios.sh 'altool --upload-app')" ]
  grep -qFx '. ./Scripts/package-dist.sh' "$BATS_TEST_DIRNAME/../upload-ios.sh"
}
