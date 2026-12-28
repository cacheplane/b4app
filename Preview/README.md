# Project sync and private previews

This pilot runs beside a disposable local Hub. One signed-in Mac sends approved
source snapshots to a private object store. Hub queues the newest committed
generation for a server build only when previews are enabled. A separately
authorized worker can publish a billable, private US LangSmith server. Live
publishing stays manual. No hosted Hub or AWS rollout is part of this setup.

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

The rehearsal starts loopback services, injects test consent, edits a copy
of Release Team and builds two revisions. It removes the source copy and
uses a second synthetic Mac session to find and restore the original tree.
A simulated provider tests lost
observations, coalescing, replacement and removal. The harness disposes
of the fixture database and object store. Retire the image after testing.
The remaining steps describe manual setup for an authorized preview.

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

   With the AWS CLI installed, initialize only this disposable emulator.

   ```sh
   AWS_ACCESS_KEY_ID=local-test AWS_SECRET_ACCESS_KEY=local-test \
   aws --endpoint-url "$B4_PREVIEW_LOCAL_S3" s3api create-bucket \
     --bucket "$B4_PREVIEW_BUCKET" --region us-east-1
   AWS_ACCESS_KEY_ID=local-test AWS_SECRET_ACCESS_KEY=local-test \
   aws --endpoint-url "$B4_PREVIEW_LOCAL_S3" s3api put-bucket-versioning \
     --bucket "$B4_PREVIEW_BUCKET" --versioning-configuration Status=Enabled
   ```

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
Deleting the original device row or the account cascades to project
metadata and receipts. Restore copies and clean up previews before deletion.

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
  "maxActiveServers": 2
}
```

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
- `node Preview/worker.mjs status` shows receipts bound to this grant.
  `ready` means the exact revision serves distinct assistants, both test
  identities agree and anonymous discovery fails.
- For `unconfirmed`, stop the watch loop and run
  `node Preview/worker.mjs reconcile` with the original grant and seed.
  This observes the provider without repeating writes. For an unresolved
  mutation, missing ID or `other-grant-pending`, inspect the original receipt
  and provider inventory before authorizing further work. Never blindly retry.

## Tear down before deleting the account

Stop the worker loop, pause sync and wait for Hub confirmation. Pausing
leaves saved objects, accepted requests and deployments intact. Reconcile
outstanding operations, then run `node Preview/worker.mjs remove "$generation"`
for each confirmed server using its original grant and recorded generation.
Check for `removed` and compare provider inventory with the starting inventory.
Removal requests deletion of the linked trace project. Check separately for
remaining companion tracing projects and remove only those attributed to this
trial by workspace, ID, name and creation time. Verify absence again.

Clear the pilot's object versions, revoke temporary secrets and retire its
private image. Stop the disposable services and database as described in the
linked guides. Deleting the account first can destroy the receipts needed for
cleanup. See the [verification record](../docs/verification/2026-12-28-project-sync-preview.md)
for the local rehearsal and single private preview.
