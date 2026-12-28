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
of Release Team and builds two revisions. A simulated provider tests lost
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
8 MiB total limits. This is one-way backup. There is no cross-device restore
or writer handoff. A replacement session requires fresh enrollment.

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
  "maxSubmissions": 1
}
```

The grant permits changes to listed, existing agent entry points only.
The worker pins the rest of the inventory, graph mapping and trial auth.
A grant allows 1–100 submissions. Its deadline and cap do **not** stop billing
on running servers. Set these values in the worker's environment.

- `B4_PREVIEW_GRANT` and `B4_PREVIEW_REPORT` are protected file paths.
- `B4_PREVIEW_BUILD_IMAGE` must match the grant. Set `B4_PREVIEW_DOCKER_SOCKET`
  if the local engine uses a nondefault socket.
- `B4_PREVIEW_DATABASE_URL` uses the companion guide's restricted worker login.
- Inject `LANGSMITH_API_KEY` and a distinct, random `B4_PREVIEW_SEED`
  (20–4096 printable non-space ASCII characters each). Preserve the seed for
  recovery. Discovery uses two derived test bearers and sends no model prompt.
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
