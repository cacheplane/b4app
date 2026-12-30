#!/bin/bash
set -euo pipefail
umask 077
test "$B4_HOSTED_PILOT" = isolated
case "$1" in
    health)
        test "$(curl --noproxy '*' -sS -o /dev/null -w '%{http_code}' http://127.0.0.1:8082/)" = 400
        test "$(curl --noproxy '*' -fsS http://127.0.0.1:8083/hosted-beta)" = b4-isolated-preview-v1
        curl --noproxy '*' -fsS http://127.0.0.1:8083/readyz
        echo
        ;;
    fixture)
        node -e 'const {owner,device,token,readerDevice,readerToken,hubUrl}=require("/pilot/fixture.json")
                 process.stdout.write(JSON.stringify({owner,device,token,readerDevice,readerToken,hubUrl}))'
        ;;
    enroll)
        db=$(node -p 'new URL(require("/pilot/fixture.json").workerUrl).pathname')
        [[ "$db" =~ ^/b4p_[a-f0-9]{32}$ ]]
        DATABASE_ADMIN_URL="postgres://postgres@127.0.0.1:54512$db" \
            b4hub enroll --org local --user tester | awk '/^Enrollment code:/ {print $3}'
        ;;
    simulate)
        B4_HOSTED_PROVIDER=fixture-only B4_PROJECT_TEST_FIXTURE=/pilot/fixture.json node hosted/provider.mjs run
        ;;
    provider|cleanup)
        # stdin over SSH, never a shell argument, Docker env value, log or SSM document.
        IFS= read -r workspace
        [[ "$workspace" =~ ^[a-f0-9-]{36}$ ]]
        key=$(mktemp /pilot/control.XXXXXXXX)
        trap 'rm -f "$key"' EXIT
        head -c 4098 > "$key"
        export B4_HOSTED_WORKSPACE="$workspace" B4_PREVIEW_LANGSMITH_KEY_FILE="$key"
        export B4_HOSTED_PROVIDER=private-b4run-us-with-cleanup B4_PROJECT_TEST_FIXTURE=/pilot/fixture.json
        mode=run
        if [[ "$1" == cleanup ]]; then mode=cleanup; fi
        timeout 60m node hosted/provider.mjs "$mode"
        ;;
    recover)
        node hosted/recovery-drill.mjs
        ;;
    *) exit 2 ;;
esac
