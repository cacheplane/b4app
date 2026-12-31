# Supervise one private beta preview

Use a dedicated worker host, a reviewed project and an initially empty US
LangSmith workspace named `b4run`. Keep the worker separate from the web
host. The private operator controls the project, build image, allowed edits,
deployment budget and deadline. A signed-in Mac requests previews through
project sync. A phone can [check recorded status](PHONE.md).

## Review a project for the existing beta

Use the [existing beta integration](INTEGRATION.md) for shared Hub access.
The instructions here describe preparation and later authorized operation.
Obtain separate approval for the cost, infrastructure and credentials before
activation. Each v2 window covers one project, owner and workspace. The older
Release Notes window still allows only its original entry.

1. Start with a backup-only project on the invited Mac. Obtain its project UUID.
   Review a private copy of that revision, including dependencies, tools,
   imports and runtime access. Editable code can read this deployment's runtime
   tokens. Only use trusted projects. Prepare its [offline builder](../build/README.md).
2. Use a trusted operator copy of the `b4 pack --target langsmith --json`
   report from that exact build environment. Keep the report outside sync.
   Inspect the proposed grant locally with Node 24 and Preview dependencies.

   ```sh
   node Preview/hosted/project-policy.mjs "$review/report.json"
   ```

   The compiler reads file metadata, checks the three pinned authentication
   files and matches 1–32 static agent graphs to unambiguous `src/app/**/index.ts`
   entries. A parenthesized directory contributes no URL segment. The grant
   fixes the approved entries, source tree, stage, recipe and image ID.
   Editing tools, credentials policy, dependencies or route topology requires
   fresh review. The worker verifies source and generated files again before
   any provider submission.
3. When authorized, pass `--project "$project_id" --report "$review/report.json"`
   and `--max-submissions 1` or `--max-submissions 2` to the window command in
   the integration guide. Review the generated SQL and grant. Each admission
   reserves an estimated 15 US cents for up to 30 minutes. The 45-minute
   window starts at render time. Two submissions cover initial deployment and
   one replacement **or** one explicit rollback. Add the estimates across all
   concurrent projects. These limits exclude AWS charges and provider overruns.
4. For each window set `grant_id` to the generated grant UUID. Stage the
   four private files listed below plus the reviewed `report.json` under
   `/run/b4beta/$grant_id`, root-owned with directory mode 0700. Use the exact
   shared beta RDS host with `/b4hub?sslmode=verify-full`. Assign the verified
   dependency image to `b4-preview:builder-$grant_id`. Check the grant's pause
   bit before starting. A generated open grant can process an accepted,
   queued revision immediately. The Mac must accept its specific terms,
   source tree, grant ID and budget before any work is authorized.
5. Append `"$grant_id"` to **every** launcher command for this project.
   The container is `b4-beta-worker-$grant_id`. For example, use
   `sudo bash beta-worker.sh status "$grant_id"`. For rotation pipe the new
   key privately into `sudo bash beta-worker.sh rotate "$grant_id"`.
   Close the matching offer with `close.sql` before draining. A worker can
   recognize another deployment only by its confirmed receipt in the same
   organization, account and workspace. Cleanup targets only this grant.
   Trace inventory checks cover up to 256 companions across 32 projects.
   A partial inventory, unknown deployment or unrelated trace blocks
   confirmation. Reconcile it manually without deleting unrelated resources.
   Confirm the whole workspace is empty after the last grant drains.

### Recover or roll back a project

Keep the original grant, seed, image, report and ledger. Restarting the
watcher retries unavailable prerequisites and observes known revisions
without repeating a submission. If a build stops before recording any
provider intent, the worker retries the authorized head. It marks older
builds superseded and an unfinished build under a closed grant failed.
Preserve the evidence from an ambiguous
create or publish. A failed edit leaves the last verified deployment in place
until its lease ends. Check the private receipt export before spending a
remaining submission.

An operator can request a previously verified revision under the same
grant. Write a root-owned, mode 0600 `rollback.json` in that window's
directory. Use decimal strings for the current and older generations,
the older receipt's tree hash and a fresh request UUID.

```json
{"head":"3","sourceGeneration":"2","tree":"<64 lowercase hex digits>","requestId":"<UUID>"}
```

Run `sudo bash beta-worker.sh rollback "$grant_id"`. The same project lock,
consent, budget, isolated build and independent readiness checks apply.
If the worker is busy, retry with the same file. After an interrupted reply
check `receipts` for that UUID. Never generate a new UUID to retry the same
request. A rollback rebuilds the earlier verified stage and preserves the
current source head. The receipt export records the rollback separately
from the source generation's preview state.

## Standalone worker settings

1. Estimate the cost of the private deployment, build and hosting before
   approval. Set a short UTC deadline and conservative whole-cent estimates.
   Each submission reserves its fixed price plus each started hour of the
   lease, including failed submissions and early removal. These estimates
   limit admissions. Billing can continue through a provider or worker outage.
   Set independent billing alerts and allow time for cleanup before host shutdown.
2. Use the isolated Ohio beta stack. Migrate the Hub, install the
   [project schema](../hub/schema.sql) and create a dedicated
   `b4preview_worker` login with the column grants in the
   [fixture](../hub/examples/fixture.rs). Use `NOSUPERUSER NOBYPASSRLS`.
   The worker instance role is the stack name plus `-worker`. It needs versioning
   status and read access to the private source bucket. Keep web, database owner,
   recovery and model credentials off this host.
3. Verify the shipped Docker images before assigning the local names
   `b4-preview:beta` for the worker runtime and `b4-preview:builder` for the
   [offline builder](../build/README.md). The launcher resolves each to its image
   ID and refuses to pull. Only the trusted worker has access to the Docker
   socket. Customer builds receive a read-only copy of the source and no network.
4. Preserve the grant, random seed and ledger privately for recovery. The worker
   host's `/run` directory is temporary. Stage a root-owned `/run/b4beta`
   directory with mode 0700. Place four root-owned regular files there with
   mode 0600 or 0400 and no links.

| File | Contents |
| --- | --- |
| `env` | The seven settings below, one unquoted assignment per line. Use hex random secrets and percent-encode URL password characters. |
| `key` | Authorized workspace control key, optionally followed by one newline. |
| `ca.pem` | Trusted RDS certificate bundle. The worker uses full TLS hostname verification. |
| `grant.json` | The [worker grant](../README.md#authorize-one-worker) for this specific organization, owner, project, workspace and builder image ID. Start with `"paused": true`. |

```dotenv
B4_PREVIEW_SUPERVISOR=private-b4run-us
B4_HOSTED_ACCOUNT_ID=355069727528
B4_HOSTED_WORKSPACE=<approved-workspace-uuid>
AWS_REGION=us-east-2
B4_PREVIEW_BUCKET=b4-preview-<12-hex-digits>-data
B4_PREVIEW_DATABASE_URL=postgres://b4preview_worker:<password>@<host>.us-east-2.rds.amazonaws.com:5432/b4preview?sslmode=verify-full
B4_PREVIEW_SEED=<independent-random-64-hex-digits>
```

For the Release Team trial, use `Preview/example/package/report.json`'s
`stageSha256` as the baseline and allow edits only to
`src/app/release-notes/index.ts`. Use one submission and one active server for
a single deployment. For a separately approved replacement, allow two
overlapping servers and budget for both. This supervisor permits at most
three submissions per grant so final trace inventory fits the verifier.
Do not include `modelTree` or any model key. Readiness checks the active
private revision, owner and peer assistant discovery and anonymous rejection.
It does not run a model.

## Run and observe

On the dedicated host, use the staged launcher.

```sh
sudo bash beta-worker.sh start
sudo docker inspect -f '{{.State.Status}}' b4-beta-worker
sudo docker logs --tail 10 b4-beta-worker
sudo bash beta-worker.sh status
```

Confirm the watcher is running. Confirm the intended backup, grant and empty
provider inventory before atomically changing only `paused` to `false`.
An existing queued preview becomes eligible immediately. Replacing the
grant's identity, permissions, budget or expiration requires a reviewed
restart. Rotate the control key by atomically replacing `key` under the
same ownership and permissions.

The watch loop normally checks every five seconds. It backs off to 30 seconds
on unavailable dependencies. A PostgreSQL advisory lock serializes each
project pass. `busy` means another pass owns that lock. Logs report changes
and aggregate counts. `status` reads the ledger and cannot validate provider
credentials. Docker retries a failed watcher up to five times. After host
loss, restage the original inputs and images on a replacement worker.

- `preflight-unavailable` means the control credential, workspace identity or
  initial inventory could not be verified. Correct the binding before retrying.
- `unconfirmed` means provider observation is incomplete. The watcher can
  observe a recorded revision or prior deletion after restart. A missing
  creation or publication receipt requires operator investigation. Never guess
  the ID, repeat a write or issue another grant to bypass the fence.
- Capacity pressure preserves the queued save. An exhausted offer marks
  the preview failed while retaining the saved project. Check reserved cents,
  outstanding servers and overdue leases independently.
- To stop new submissions and retire known servers, atomically set
  `paused` to `true`. A disabled Hub preview, revoked writer, maintenance or
  expired grant also triggers removal for this grant. Missing credentials
  delay removal. Restore them before the deadline. After grant expiry the
  watcher allows up to two more minutes to begin cleanup passes. A running
  provider request can finish later.

## Confirm teardown

1. Pause and wait for confirmation. `sudo bash beta-worker.sh stop` stops
   supervision only. It leaves any remote deployment running.
2. Use `sudo bash beta-worker.sh receipts` to save the scoped receipt projection
   in `/run/b4beta/receipts.json` with mode 0600. Retry after a busy pass.
   Keep this audit private. It includes identifiers and no bearer credentials.
3. Run `sudo bash beta-worker.sh drain`. It stops the watcher, removes known
   targets, checks trace ownership using the original names and creation windows,
   and requires two empty provider inventories. It cannot create a deployment.
   Require `drained`, zero outstanding servers and zero unconfirmed operations.
   For `inventory-unconfirmed`, inspect the provider before retrying. Preserve
   receipts and original credentials until every discrepancy is accounted for.
4. Export the final receipts before discarding the host. Only then revoke
   credentials and remove the project or database. A source deletion cannot
   confirm trace cleanup. Preserve the beta receipts until final reconciliation.

## Offline verification

Run from the app repository root with Node 24 and Preview dependencies installed.
The first command uses simulated dependencies. For the second test, prepare
the checkout's [test database binaries](../hub/README.md#local-tests) and
build the companion fixture. The opt-in test uses a disposable database,
a real Rust queue and storage gateway, loopback S3 emulation, a prebuilt
test stage and a synthetic LangSmith transport. It requires no Docker or
cloud account.

```sh
node --test Preview/test/{project-policy,supervisor}.test.mjs
CARGO_TARGET_DIR="$PWD/Hub/target" cargo +1.93.1 build --locked \
  --manifest-path Preview/hub/Cargo.toml --example fixture
source <(./Hub/scripts/test-db.sh)
B4_SUPERVISOR_TEST=local-only node --test Preview/test/supervisor.test.mjs
./Hub/scripts/test-db.sh --stop
```
