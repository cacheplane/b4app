# Private preview acceptance on the isolated test host

Run this once per fresh pilot. Start the worker before the Mac acceptance
test or after the Mac has queued generation 2. At `provider waiting` the
worker polls authenticated Hub status every two seconds for up to six
minutes within the grant deadline. It accepts two matching queued reads
and checks the approved Release Team edit before submission. The synthetic registrations,
loopback Hub, disposable database, private versioned data bucket and pinned
Docker build image must remain available through cleanup. Use one operator
and one worker. Keep the workstation, hosted pilot and build container
credentials separate.

## Choose the trial

| Pilot action | Provider | Evidence |
| --- | --- | --- |
| `simulate` | In-memory LangSmith transport | Exercises the worker, private AWS storage and isolated build. No request goes to LangSmith. |
| `provider` | Live US LangSmith | Creates up to three billable private Small Serverless deployments. Requires separate approval for the workspace, credentials, cost and teardown. |
| `cleanup` | Live US LangSmith | Removes known targets from the original trial. Cannot submit a build or create a server. |

Use a new pilot for each acceptance run. Never follow `simulate` with
`provider` against the same project. Neither action uses a model credential,
invokes an agent, promotes a deployment or connects to a production Hub.
For offline checks without AWS, run
`node --test Preview/test/hosted-provider.test.mjs` from the app repository.

For a live run, independently match the previously approved workspace UUID
to the active US workspace named exactly `b4run`. The coordinator's read-only
discovery endpoint is `https://api.smith.langchain.com/api/v1/workspaces`.
The driver requires that UUID and checks the label, deployment inventory
and tracing project inventory. It refuses an occupied workspace. Never
select the first result automatically. Pass the authorized control credential
and workspace through the pilot's private input channel. Keep keys out of
arguments, logs, build inputs, source and recorded test results.

## Worker contract

The operator wrapper runs `node hosted/provider.mjs run` from the container's
`/app/Preview` directory. It supplies a clean process environment. CI,
credentials from the shell, custom AWS endpoints and proxies are refused.

| Input | Required value |
| --- | --- |
| `B4_HOSTED_PILOT`, `TEST_DIRECTORY` | `isolated`, `/pilot` |
| `B4_PROJECT_TEST_FIXTURE` | `/pilot/fixture.json` from the Rust example, owned by the worker with mode 0600 inside its 0700 directory |
| `B4_PROJECT_TEST_ID` | The Mac fixture's project UUID, lowercase |
| `AWS_REGION`, `B4_HOSTED_ACCOUNT_ID` | `us-east-2` and the test account's 12-digit ID |
| `B4_PREVIEW_BUCKET` | `b4-preview-<12 lowercase hex digits>-data` matching the instance role |
| `B4_PREVIEW_BUILD_IMAGE` | Reviewed local `sha256:` image ID for the Release Team lock |
| `B4_HOSTED_PROVIDER` | `fixture-only` or `private-b4run-us-with-cleanup` |
| Live only | `B4_HOSTED_WORKSPACE` and `B4_PREVIEW_LANGSMITH_KEY_FILE`, the physical path of an owner-only regular file with mode 0400 or 0600 |

The [worker](../worker.mjs) uses the disposable database's restricted
worker role on port 54512. The pilot checks the region, account and role
through IMDSv2 and supplies those role credentials to the worker's S3
client. The [isolated builder](../build/README.md) needs a local Docker
socket and a scratch mount visible at the same path to the Docker engine.

The grant expires 45 minutes after the command starts. Each attempt reserves
10 US cents against a 30-cent admission limit. Two servers may overlap for
a verified replacement. A fourth submission slot stays available to test
that spend alone blocks the fourth attempt. These estimates do not cap
the provider invoice. Monitor billing and teardown independently.

## Check the outcome

1. A fresh worker pass reconciles an interrupted observation after publication.
   The server and revision must stay identical. Owner and peer must discover
   the same three distinct assistants and anonymous searches must fail.
2. The driver commits two more prompt edits through the Hub. Generation 3
   is superseded. Generation 4 replaces generation 2 only after verification.
3. A rollback rebuilds generation 2 on a third server. Replaying its UUID
   returns the same result, source stays at 4, and a fresh request reaches the
   spending limit. A replayable pause advances the head to 5.
4. The worker removes the remaining known server. The pilot checks each
   companion trace against a removed receipt, workspace, full server name,
   allowed suffix, ID and creation window, then re-reads the ID before
   deletion. It requires two empty inventories. Only a successful full run
   writes `/pilot/provider-complete.json` for the subsequent recovery drill.
   Check the mode before reporting results. Simulated discovery supplies
   no evidence of live provider behavior.

On failure keep the host, fixture, database, original `provider-grant.json`
and private `provider-seed` intact. Inspect the last phase and reported
source line. The live `cleanup` action runs `node hosted/provider.mjs cleanup`
with the same settings. It can operate after grant expiry. Never guess a
missing creation or publication receipt. Investigate uncertain writes before
proceeding. The worker only observes a previously requested deletion.
A cleanup can finish confirmation after a late inventory failure only if
`provider-exercised.json` records the completed scenario and the ledger
confirms all three removals for that grant. Check `confirmed` before recovery.

If the provider leaves unexpected tracing projects, stop and compare them
with the approved trial in the provider console. Automatic removal accepts
only the exact server name followed by `-staging`, `-development` or `-local`.
Provider-managed linked traces can briefly remain visible after server
deletion. Cleanup only waits for them and never deletes them itself.
The inventory and detail endpoints must agree on the workspace, ID,
exact name and full creation timestamp, including fractional seconds.
Equivalent UTC suffixes are accepted. Leave any unproven resource alone
and report it. Confirm zero deployments
and zero tracing projects before destroying the database or revoking access.
