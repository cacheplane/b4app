#!/bin/sh
# Desktop recovery: real UI/coordinator, fake current runtime and historical cache, private data.
set -eu
cd "$(dirname "$0")/.."
./Scripts/fetch-postgres.sh
mkdir -p .build/macOSSmoke
xcodegen generate --spec Tests/macOSSmoke/project.yml --project .build/macOSSmoke >/dev/null
# TEMPORARY (the stall meter's control): -quiet keeps what a test says out of the log, so its "7a " lines are
# printed from what it attached to the results.
say_control() {
  said=$(mktemp -d)
  xcrun xcresulttool export attachments --path "$1" --test-id StallControlSmokeTests --output-path "$said" \
    >/dev/null 2>&1 || true
  grep -rh --include='*.txt' '^7a ' "$said" || echo "7a not judged: Mac key press: the test left no line"
}

results=${B4APP_SMOKE_RESULTS:-"$PWD/.build/macOSSmoke/Results-$(date -u +%Y%m%dT%H%M%S).xcresult"}
if xcodebuild test -quiet -project .build/macOSSmoke/WorkspaceSmoke.xcodeproj -scheme WorkspaceSmoke \
  -destination 'platform=macOS,arch=arm64' -parallel-testing-enabled NO -collect-test-diagnostics never \
  -derivedDataPath "${B4APP_SMOKE_DERIVED_DATA:-.build/macOSSmoke/DerivedData}" \
  -resultBundlePath "$results" "$@"; then
  say_control "$results"
  xcrun xcresulttool get test-results summary --path "$results" --compact > "$results.summary.json"
  python3 -c '
import json, sys
summary = json.load(open(sys.argv[1]))
print(json.dumps(summary))
if summary.get("totalTestCount", 0) == 0 or summary.get("result") != "Passed":
    raise SystemExit("macOS smoke verification did not execute a passing test suite.")
' "$results.summary.json"
else
  result=$?
  say_control "$results"
  if [ -d "$results" ]; then
    xcrun xcresulttool get test-results summary --path "$results" --compact || true
  fi
  exit "$result"
fi
