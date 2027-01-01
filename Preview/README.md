# Project sync and private previews

For the Mac library, local review, automatic previews and CLI commands,
see [Back up a B4 project](PROJECTS.md). The only planned hosted target
is the [existing beta](hosted/INTEGRATION.md), pending budget approval.

This pilot runs beside a disposable local Hub. One signed-in Mac sends approved
source snapshots to a private object store. Hub queues the newest committed
generation for a server build only when previews are enabled. A separately
authorized worker can publish a billable, private US LangSmith server. Live
publishing stays manual. No hosted Hub or AWS rollout is part of this setup.

For the invitation-only Mac build, read-only iPhone app and supervised
deployments, see the [self-service beta runbook](hosted/BETA.md).

For the earlier single-host test in the separate AWS account, see the [isolated hosted drill](hosted/README.md).
It requires an operator, a cost estimate and a dedicated disposable stack.

## Rehearse without a provider

From the repository root, use Node 24, Rust 1.93.1, the Mac development
tools, the Hub test database prerequisites, Docker and a Python virtual
environment with `moto[server]` 5 installed. Set `B4_PREVIEW_DOCKER_SOCKET`
to the local socket. [Prepare an image](build/README.md) using
`Preview/example/project` and export its `B4_PREVIEW_BUILD_IMAGE` ID.

```sh
npm ci --prefix Preview --ignore-scripts --no-audit --no-fund
swift build --build-tests
CARGO_TARGET_DIR="$PWD/Hub/target" cargo +1.93.1 build --locked \
  --manifest-path Preview/hub/Cargo.toml --example fixture
source <(./Hub/scripts/test-db.sh)
python Preview/test/rehearse.py
./Hub/scripts/test-db.sh --stop
```

The rehearsal creates a disposable PostgreSQL database, two private versioned
buckets on loopback and two synthetic Macs for one owner. The first Mac saves
Release Team and edits a prompt. The second recovers the original source.
Three isolated builds exercise replacement and an explicit rollback with a
simulated provider. After removal, the Macs transfer the writer and test a
restart. The final drill recovers from the loss of both project metadata and
the source objects. Retire the build image after testing.

## Start the local services

Use synthetic data and separate process environments. From the b4app root
with Node 24.20 or later on the 24 line, install and run the offline tests.

```sh
npm ci --prefix Preview --ignore-scripts --no-audit --no-fund
npm --prefix Preview test
```

1. Start a fresh S3 emulator on IPv4 loopback, for example Moto 5 with
   `moto_server -H 127.0.0.1 -p 5000`. Create a private bucket with versioning
   enabled. Use the following settings for both storage and worker, adjusting
   the port if necessary. The loopback override selects dummy credentials.
   **Keep it set.** Omitting it selects the AWS SDK's normal credentials and S3.

   ```sh
   export B4_PREVIEW_LOCAL_S3=http://127.0.0.1:5000
   export B4_PREVIEW_BUCKET=b4-local-preview AWS_REGION=us-east-1
   ```

   Initialize the source and recovery buckets once, then audit both.
   The command refuses existing bucket names and remote endpoints.

   ```sh
   node Preview/local-services.mjs init
   node Preview/local-services.mjs audit
   ```

   Check for two buckets with versioning and all four public access blocks.
   Storage reports aggregate read, write, refused and busy counts to stdout.
   See [disaster recovery](RECOVERY.md) for checkpoint and retention procedures.

2. Give storage and the Rust companion the same fresh
   `B4HUB_PROJECT_STORAGE_TOKEN` (32–4096 printable non-space ASCII characters).
   To enable restore, set `B4HUB_PROJECT_RESTORE_TOKEN` on both services.
   Use a separate secret with the same length and character rules. The
   companion accepts this credential only with loopback storage. Leave it
   unset to allow history and uploads without source downloads.
   Run `node Preview/storage.mjs` on loopback port 8082. The storage service
   checks versioning, requests AES256 encryption and writes each digest
   conditionally. It needs bucket versioning read and object read/write.
   The worker only needs versioning read and object read.
3. Follow the [companion guide](hub/README.md) for a dedicated development
   database, isolated schema, restricted worker login and Mac enrollment through
   the local proxy. Use a clean local Mac profile because joining also syncs
   history. Keep the companion, storage, database and Docker socket private.

## Back up a project

On Mac open **Settings → B4 projects → Project sync… → Choose folder…**.
Leave automatic previews off and choose **Start sync…**. Review the destination
and approve the upload. For the same flow from the CLI, use a fresh copy of
the Release Team example.

```sh
project="$(mktemp -d)/release-team"
cp -R Preview/example/project "$project"
.build/debug/agent-workspace project-sync start --project "$project"
.build/debug/agent-workspace project-sync status
```

Wait for `saved` and record the project UUID and snapshot digest. Edit the
prompt in `src/app/release-notes/index.ts`. The coordinator checks up to eight
folders about every two seconds while awake, waits for two matching captures,
then uploads missing contents. Status shows the last observed receipt.
Closing the window leaves the watcher running.

Review every source file, test, instruction, configuration and npm lock for
secrets. Local `.env`, dependencies and runtime workspace stay on the Mac.
See the [inventory rules](hub/API.md) for the 1,000-file, 2 MiB per file and
8 MiB total limits. A second Mac signed in to the same Hub account can
recover a copy. A replacement session needs fresh enrollment to write.
The original writer keeps its binding. There is no writer handoff.

## Recover a saved project

1. Open **Settings → B4 projects → Project sync… → Browse backups**.
   Match the project ID, latest save time and size. Folder names stay on
   the original Mac. Existing projects have a **History…** button.
2. Choose a generation in **History…**. Check the source digest. Each
   row shows the saved files independently of the private preview result.
   A failed deployment can still have a valid source backup. A pause leaves
   a gap in generation numbers.
3. Choose **Restore…**, select an existing parent folder outside watched
   projects and enter a new folder name. Use **Restore copy…** and check
   the project, generation, digest and destination in the Mac approval.
   If the destination exists, choose a new name. After a lost reply,
   check the destination before trying again.

For the CLI, set `project_id` from the first command, then set `generation`
and `tree` to a matching pair from history. Use the full digest.

```sh
.build/debug/agent-workspace project-sync backups
.build/debug/agent-workspace project-sync history "$project_id"
.build/debug/agent-workspace project-sync restore "$project_id" \
  --generation "$generation" --tree "$tree" \
  --destination "$HOME/Recovered Release Team"
```

Use `backups --after <uuid>` or `history <uuid> --before <generation>` for the
next page. Each command accepts `--json`. Source data stays inside the
coordinator. The receipt describes the local copy.

Use a local volume that enforces file ownership. A network share is
ineligible. If a different program replaces an entry during staging, the
Mac refuses to publish and preserves the replacement. In that case inspect
any remaining hidden `.b4-restore-…` folder in the destination parent.

Inspect a restore before using it. It contains no installed dependencies,
local credentials, generated stage or runtime workspace. Restore does
not execute project code, start sync, move the project head or change any
LangSmith deployment. To sync the copy, enroll it separately and review
any new preview grant. Device revocation and account deletion are distinct.
Deleting the currently bound device row or the account cascades to project
metadata and receipts. Keep the old registration until the new Mac has claimed
the project. Clean up previews before hard deletion.

## Move a project to another Mac

The Hub allows one Mac to upload. Both Macs must be signed into the same
organization and account. If the first Mac is offline and its session is
still valid, wait for it or explicitly revoke it. Going offline alone never
transfers control.

1. On the first Mac, stop sync. Wait until the Hub confirms the pause.
   Choose **History… → Check writer → Release this Mac…** and approve.
2. On the second Mac, open **Browse backups → History…**. Restore the latest
   saved generation to a fresh folder and return to history. Choose
   **Check writer → Claim on this Mac…** and select the exact restored folder.
   An edited or older copy is refused. After a lost reply, check the writer
   again. **Relink restored folder…** can finish a claim before the next save.
3. Start sync on that folder when ready. Review previews separately. A claim
   leaves uploads and previews off. Reclaiming on the original Mac cancels a
   release if no other Mac claimed it first.

In Terminal, set `head`, `saved` and `tree` from each Mac’s own `writer`
output. Pauses and handoffs advance the head. Only saved generations have files.

```sh
# First Mac after project-sync stop and the confirmed pause
agent-workspace project-sync writer "$project_id"
agent-workspace project-sync handoff "$project_id" release --generation "$head" --tree "$tree"

# Second Mac, using the new head
agent-workspace project-sync writer "$project_id"
agent-workspace project-sync restore "$project_id" --generation "$saved" --tree "$tree" --destination "$copy"
agent-workspace project-sync handoff "$project_id" claim --generation "$head" --tree "$tree" --project "$copy"
agent-workspace project-sync start --project "$copy"
```

## Authorize one worker

Only use projects whose authors and code you trust. Editable code can access
deployed runtime secrets. Use a dedicated, empty test workspace, record its
initial deployments and tracing projects, and agree on spend and teardown
before activating a worker. Keep credentials out of source, logs and build
inputs.

Prepare the [isolated build image](build/README.md) from the reviewed
`Preview/example/project`. The operator pins its image ID and a trusted
`Preview/example/package/report.json` outside the watched folder. Create a
private grant JSON file outside the repository. Replace the placeholders
with lowercase UUIDs, the baseline report's stage digest, the local image ID
and a short UTC deadline.

```json
{
  "id": "<fresh grant UUID>",
  "org": "<Hub organization UUID>",
  "owner": "<Hub user UUID>",
  "project": "<project UUID from status>",
  "workspace": "<dedicated US LangSmith workspace UUID>",
  "baseline": "<stageSha256>",
  "image": "sha256:<64 lowercase hex digits>",
  "editable": ["src/app/release-notes/index.ts"],
  "expiresAt": "<ISO 8601 UTC timestamp>",
  "maxSubmissions": 1,
  "maxActiveServers": 2,
  "spend": { "maxCents": 10, "submissionCents": 2, "hourlyCents": 8, "maxMinutes": 15 }
}
```

These example prices are synthetic. Use a conservative ceiling for the
approved workload including build, runtime and any inference. The worker
reserves the submission plus each started hour in whole USD cents before
create. The example reserves 10 cents. Failures and cleanup do not refund it.
Each project grant has its own total. Changing prices on an existing grant
or missing historical reservations blocks new work. Inspect and retire old
servers with their original grant. Use a new reviewed grant for new prices.

The worker attempts to retire a known server at the earlier of the lease
deadline and grant expiry. Keep the worker running with valid credentials,
monitor `budget` for overdue and unconfirmed attempts, and check provider
inventory after outages. These estimates limit admission. Actual costs can
exceed them, including while the worker is unavailable. Use provider billing
alerts independently.

The grant permits changes to listed, existing agent entry points only.
The worker pins the rest of the inventory, graph mapping and trial auth.
A grant allows 1–100 submissions. `maxActiveServers` limits this project
across grants to one or two outstanding servers. The default of two allows
a verified replacement while the original is still serving. A value of one
requires removing the original first. These limits do **not** stop charges
on running servers. Set these values in the worker's environment.

- `B4_PREVIEW_GRANT` and `B4_PREVIEW_REPORT` are protected file paths.
- `B4_PREVIEW_BUILD_IMAGE` must match the grant. Set `B4_PREVIEW_DOCKER_SOCKET`
  if the local engine uses a nondefault socket.
- `B4_PREVIEW_DATABASE_URL` uses the companion guide's restricted worker login.
- Use a distinct, random `B4_PREVIEW_SEED`. Supply the control key through
  exactly one of `LANGSMITH_API_KEY` or `B4_PREVIEW_LANGSMITH_KEY_FILE`.
  An operator can mount a regular file owned by the worker with mode 0400
  or 0600 in a private directory outside the checkout and all synced trees.
  Use the physical absolute path with no links. Both secrets must be 20–4096
  visible ASCII characters without spaces. A key file may end in one LF.
  Preserve the grant and seed for recovery.
- To rotate the key, replace that file atomically. The worker loads it at
  the start of each pass and checks for rotation before provider writes.
  An accepted operation can still finish. Reconcile any uncertain receipt
  using the same grant and workspace. Verify the new key with the provider
  before revoking the old one. After a missing or invalid file stops the
  worker, correct it and restart. Local ledger status cannot validate a key.
- Discovery uses two derived test bearers and sends no model prompt.
  Omit model credentials by default. Only a separately approved trial with
  `modelTree` set to the exact source snapshot digest in the grant accepts
  `OPENAI_API_KEY` as a runtime secret.

## Request a preview and recover

Set `project_id` to the UUID from `project-sync status`. Pause the backup, wait for `stopped`, then use **Set up again…** and enable
automatic previews, or use these CLI equivalents with the saved UUID.

```sh
.build/debug/agent-workspace project-sync stop "$project_id"
.build/debug/agent-workspace project-sync status
# After the Hub confirms the pause
.build/debug/agent-workspace project-sync start --project "$project" --preview
```

Approve backup and previews separately. **Starting queues the current snapshot.**
On the worker run `node Preview/worker.mjs work` for one pass or
`node Preview/worker.mjs watch` to repeat after five seconds. Each eligible
generation can create a separate server. A verified successor allows the worker
to retire older known servers under that grant. The example cap allows one
submission. Review configuration or dependency edits before reapproving on
Mac and updating the operator's approval.

- `node Preview/worker.mjs budget` reports the remaining submission count,
  expiry, outstanding server count and unresolved operations. Both `budget`
  and `status` use the ledger without provider keys. They do not inspect
  billing. At `capacity-reached` the latest save waits in the queue.
  If the worker stopped after recording a ready replacement, the next authorized
  work pass can retire its older server under the same grant. The queued save
  waits for a fresh capacity check on the following pass.
  Resolve uncertain operations and remove known unused servers using their
  original grants. Confirmed removal frees capacity. A submission remains
  counted against its grant.
- At `dependencies-unavailable`, restore the granted model credential or
  object storage access. The watcher can retry an untouched queued save.
  For a rollback, retry the same request ID after the dependency recovers.
- `node Preview/worker.mjs status` shows receipts bound to this grant.
  `ready` means the exact revision serves distinct assistants, both test
  identities agree and anonymous discovery fails.
- For `unconfirmed`, stop the watch loop and run
  `node Preview/worker.mjs reconcile` with the original grant and seed.
  This observes the provider without repeating writes. For an unresolved
  mutation, missing ID or `other-grant-pending`, inspect the original receipt
  and provider inventory before authorizing further work. Never blindly retry.

## Roll back a private preview

Check `status` and `budget` first. Use the current settled, preview-enabled
head and a previously verified source generation in this project and workspace.
The earlier server may have been removed. Record a fresh lowercase request UUID
and the original full source digest. The current grant needs capacity and
budget for one new submission. The one-submission example above cannot also
fund a rollback.

```sh
node Preview/worker.mjs rollback "$head" "$source_generation" "$tree" "$request_id"
node Preview/worker.mjs status
node Preview/worker.mjs budget
```

The worker rebuilds the original source, checks its stage digest and verifies
the replacement before retiring older servers under this grant. The project
head stays unchanged. The next approved save can still replace the preview.
Check the rollback row by request UUID. Reuse that UUID for the same request
after a lost reply. Reconcile uncertain operations before trying new work.
This command only changes private previews. Published deployments have a
separate approval and recovery path.

## Tear down before deleting the account

Stop the worker loop, pause sync and wait for Hub confirmation. Pausing
leaves saved objects, accepted requests and deployments intact. Reconcile
outstanding operations. With each original grant use
`node Preview/worker.mjs remove "$generation"` for the primary server and
`node Preview/worker.mjs remove "$request_id"` for **each rollback**.
Check for `removed` and compare provider inventory with the starting inventory.
Removal requests deletion of the linked trace project. Check separately for
remaining companion tracing projects and remove only those attributed to this
trial by workspace, ID, name and creation time. Verify absence again.

Clear the pilot's object versions, revoke temporary secrets and retire its
private image. Stop the disposable services and database as described in the
linked guides. Deleting the account first can destroy the receipts needed for
cleanup. See the [verification record](../docs/verification/2026-12-28-project-sync-preview.md)
for the local rehearsal and single private preview.
