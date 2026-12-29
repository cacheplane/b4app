#!/bin/bash
# The two identities are synthetic. Use a separate interactive run for the GUI.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
run=${1:?Expected private run directory}
case "${2:-}" in
    sync) method=backupThenPreviewEdit; proof="Generation 2 queued" ;;
    transfer)
        method=transferAfterRemoval
        proof="Writer transfer"
        export B4_PROJECT_TRANSFER_TEST=after-cleanup
        test ! -e "$run/provider-pending"
        ;;
    *) exit 2 ;;
esac
[[ -z "${CI+x}" && -z "${GITHUB_ACTIONS+x}" && "$run" == /* && -f "$run/hosts" ]]
listener=$(lsof -nP -a -u "$(id -un)" -iTCP:18083 -sTCP:LISTEN -Fp | sed -E '/^f[0-9]+$/d')
[[ "$listener" =~ ^p[0-9]+$ ]]
process=$(ps -p "${listener#p}" -o args=)
[[ "$process" == *"UserKnownHostsFile=$run/hosts"* && "$process" == *"127.0.0.1:18083:127.0.0.1:8083"* ]]
export B4_PROJECT_TEST_MODE=isolated-ssm
export B4_PROJECT_TEST_FIXTURE="$run/fixture.json"
export B4_PROJECT_TEST_SOURCE="$PWD/Preview/example/project"
B4_PROJECT_TEST_ID=$(jq -er .project "$run/state")
export B4_PROJECT_TEST_ID
swift test --skip-build --filter "ProjectSyncAcceptanceTests/$method" 2>&1 | tee "$run/$method.log"
grep -Fq "$proof" "$run/$method.log"
