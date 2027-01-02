#!/usr/bin/env bash
# Local runs bound both SwiftPM build jobs and simultaneous Swift Testing cases.
# CI has already built the test bundle and started its private cluster.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo "Usage: Scripts/test-swift.sh [--filter REGEX | --ci]" >&2
  exit 2
}

# Real discovery and preview deadlines also run while UI tests hold the main actor.
# Keep the browser tests with the discovery fixtures so a slow preview has time to finish.
# Run the serialized mirror suite here too. Its relay catch-ups need several main actor turns
# before their deadlines, which the larger UI batch can starve under load.
# The coordinator preview also needs to run outside the PostgreSQL-heavy batch.
# The sidebar's synchronous press loop can occupy the main thread for the entire
# deadline of a concurrent phone list test. Keep it with discovery too.
discovery='^(CodexAdapterTests|ClaudeAdapterTests)\..*Session(Discovery|Preview)Tests|^WorkspaceUITests\.(ImportJourneyTests|SessionBrowserTests|MirrorModelTests|SidebarActionsTests)|^CoordinatorTests\.SessionDiscoveryTests'

# These tests follow the Mac card frame by frame. Even the bounded discovery
# batch kept its main thread busy for an entire animation on a hosted Mac.
# TranscriptWorkTests lays out whole threads on the main thread: on a hosted Mac it took
# 239 s in the larger batch and 52 s here, one test at a time.
motion='^WorkspaceUITests\.(ThreadCardViewTests|TranscriptWorkTests)/'
# These turn motion on for their whole process (SystemMotion.on), so they have one of their own.
movement='^WorkspaceUITests\.(CalloutEdgeWindowTests|LayerMotionTests|NewThreadHorizonTests|ProjectCapsulesViewTests)/'
# These fixtures need prompt main actor turns for network replies and layout.
# Keep them away from the sidebar press loop and the larger UI batch.
deadlines='^WorkspaceSyncTests\.PhonePreviewStatusTests/|^WorkspaceUITests\.(PhoneListViewsTests/|TranscriptScrollTests/(openingAStepLeavesItsRowWhereItWas|reachingTheTopAsksForOneOlderPageAndKeepsTheReadersPlace))'
# Both version probes must fire a 200 ms timer before a five-second fake CLI exits.
deadlines+='|^(ClaudeAdapterTests\.ClaudeInspectorTests|CodexAdapterTests\.CodexInspectorTests)/aVersionThatDoesNotAnswerIsNotIncompatible\('
# A relay waiting for the test to reply on a manual clock must get a turn before its real deadline.
deadlines+='|^WorkspaceMirrorTests\.MirrorRelayTests/'
database='^(WorkspaceStorageTests|CoordinatorTests)\.'
already_run="$database|$discovery|$motion|$movement|$deadlines"

if [[ $# == 1 && $1 == --ci ]]; then
  status=0
  SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 \
    swift test --skip-build --filter "$database" --skip "$discovery" || status=1
  SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 \
    swift test --skip-build --filter "$discovery" || status=1
  SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1 \
    swift test --skip-build --filter "$motion" || status=1
  SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1 \
    swift test --skip-build --filter "$movement" || status=1
  SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=2 \
    swift test --skip-build --filter "$deadlines" || status=1
  # Serialized suites still share the main actor with other suites. Leave room
  # for the sign-out timer and the transcript's layout passes on hosted Macs.
  SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=4 \
    swift test --skip-build --skip "$already_run" || status=1
  B4APP_TIMING=1 swift test --skip-build --filter 'ParserTimingTests|CodeColouringTimingTests|TranscriptGrowthTimingTests' || status=1
  exit "$status"
fi

jobs=${B4APP_TEST_JOBS-2}
[[ "$jobs" =~ ^[1-9][0-9]*$ ]] || usage
export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="$jobs"
if [[ $# != 0 ]]; then
  [[ $# == 2 && $1 == --filter && -n $2 ]] || usage
  exec swift test -j "$jobs" --filter "$2"
fi

# Build once. Stop on a failed build or batch, so a stale binary never runs.
swift test -j "$jobs" --filter "$database" --skip "$discovery"
swift test --skip-build --filter "$discovery"
SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1 swift test --skip-build --filter "$motion"
SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1 swift test --skip-build --filter "$movement"
swift test --skip-build --filter "$deadlines"
swift test --skip-build --skip "$already_run"
