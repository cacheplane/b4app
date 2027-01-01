# Prepare project sync on the existing beta

The only beta is `https://hub.test.b4.run`. The existing test Hub handles
account enrollment and device sessions. Production stays separate. Do not
run either throwaway stack launcher alongside the test Hub.

This is a review and local verification procedure. **Stop before paid
resources or credential storage.** No migration, image push, policy
attachment, key transfer or live deployment runs from these renderers.
Merging the app changes does not activate the service.

## Estimate the incremental cost

Use a new estimate and owner approval before activation. The existing
$70 monthly test budget is an alert threshold, not evidence of unused funds.

| Item | Estimate in USD |
| --- | --- |
| One 0.25 vCPU, 0.5 GiB [Linux ARM Fargate task](https://aws.amazon.com/fargate/pricing/) | About $7.21 for 730 hours using the US East example rates. Check Ohio before launch. |
| One [public IPv4 address](https://aws.amazon.com/vpc/pricing/) for task egress | $0.005/hour, or $3.65/month. The service only accepts the load balancer on port 8080. |
| One attended [t4g.medium worker](https://aws-pricing.com/t4g.medium.html), IPv4, 20 GiB [gp3](https://aws.amazon.com/ebs/pricing/) | About $0.041/hour at $0.0336 compute, $0.005 address and $1.60/month prorated disk. Termination timer at 210 minutes. Verify termination independently. |
| [Private LangSmith preview](https://docs.langchain.com/langsmith/usage-and-billing) | The operator estimates $0.05 per submission and $0.10 per started hour. Reserve $0.15 per attempt, at most $0.30 for two. Verify plan and rates. No model key. |

A four-hour service check with a 3.5-hour worker is roughly **$0.20 in
compute, IPv4 and disk**, plus the **$0.30** admission estimate. The service
alone would add approximately **$10.86/month** if kept running. Exclude
variable load balancer, storage, versions, ECR, traffic, requests, telemetry,
provider plan fees and delayed cleanup. Reuse the existing listener, network,
database, registration, DNS and certificate. Do not create another Hub.

## Inspect and render

Use the test profile described in [the recovery guide](BACKUP.md). The
`check` commands are read-only. Stop for any alert. Discovery follows the
running service to its task definition, subnets, listener and private RDS
instance. It reads the database secret reference only. It refuses additional
listener rules so that an existing integration cannot be overwritten.

```bash
python3 -B Preview/hosted/beta_ops.py hub
python3 -B Preview/hosted/infra/integration.py check
```

Keep the following review outputs in an owner-only directory outside the
repository. Supply one unique resource prefix `b4-preview-<12 lowercase hex>`
for all three templates. Use the synthetic account's organization and user
UUIDs from an operator-managed, nonpersonal test organization. Review a
single SSH public key, the pinned **projects image** digest URI in the test
Hub repository and the offline builder image ID. A local Docker image ID
cannot replace a registry manifest digest. The running Hub image is rejected.

```bash
umask 077
python3 -B Preview/hosted/infra/integration.py inventory > "$review/inventory.json"
python3 -B Preview/hosted/infra/storage.py "$prefix" > "$review/storage.json"
python3 -B Preview/hosted/infra/worker.py "$prefix" "$review/inventory.json" \
  "$review/id.pub" > "$review/worker.json"
python3 -B Preview/hosted/infra/integration.py render "$prefix" "$review/inventory.json" \
  "$projects_digest_uri" "$org" "$owner" > "$review/projects.json"
python3 -B Preview/hosted/window.py --inventory "$review/inventory.json" \
  --org "$org" --owner "$owner" --workspace "$b4run_workspace" \
  --builder "$builder_id" --out "$review/window"
```

Use `package.sh` with `--shared-web` and `--beta` in separate empty private
directories for the Linux arm64 images. Build from the reviewed commit.
The web task uses the shared-web image, no worker or Hub server. The worker
uses the supervised beta runtime and offline builder. The three templates
default to disabled and check the test account and region. Their scopes are
storage and IAM roles, an attended worker without inbound network access,
and a single service for `/hosted-beta`, `/v1/projects/*` and
`/v1/phone/status` on the test host. No other paths change.

## General project review

Use Node 24 and run `npm ci --prefix Preview --ignore-scripts --no-audit --no-fund`
before compiling the policy or running the hosted tests. The original
starter uses the command above. For another supported
[B4 project](../PROJECTS.md), prepare a separate window after saving its
source. Review the same tree and the private, operator-generated pack v2
report. Use a fresh private directory per project. Build the offline image
from the matching lock. The project ID comes from the saved backup.

```sh
python3 -B Preview/hosted/window.py --inventory "$review/inventory.json" \
  --org "$org" --owner "$owner" --workspace "$b4run_workspace" \
  --builder "$builder_id" --out "$review/first" --project "$project" \
  --report "$review/report.json" --max-submissions "$approved_count"
```

The 45-minute window starts at preparation. Choose one submission for
an initial private preview or two for an initial preview and one replacement
or rollback. Count US$0.15 per submission against the planned allowance.
The worker enforces each grant separately. Before opening any windows check
that their combined maximum and the AWS estimate fit the approved budget.
These are estimates. Verify provider charges independently.

During an approved trial export fresh private `receipts.json` files with
the [supervisor](SUPERVISOR.md). Check all of this owner's windows together
using their absolute private paths and a total reservation limit in cents.

```sh
python3 -B Preview/hosted/beta_ops.py windows --budget-cents "$approved_cents" \
  "$review/first" "$review/second"
```

This command reads only the supplied files. It reports totals, retains
removed submissions in spend and exits unsuccessfully for mismatched
owners, duplicate grants, uncertain jobs, overdue removal, excess planned
spend or stale active exports. Refresh active exports within five minutes.
It cannot find omitted projects or independently verify the provider.
The existing Hub health and backup checks remain separate.

## Activation gates for a later approved window

1. Confirm the AWS estimate, billing alerts, recovery owner, retention and
   source deletion policy. Review the IAM boundary, image provenance, backup
   and restore permissions, actual Docker startup and a change set. Reject
   replacement of any existing resource. Obtain approval for the proposed
   paid resources, private test data and credential handling separately.
2. Prepare and verify the storage roles before the web service or worker.
   Confirm independent recovery for project objects and RDS. RDS snapshots
   alone do not restore the objects. Never export the shared Hub database
   through the old single-tenant backup helper.
3. Check that the beta Hub has migration 0029 or later for user and
   organization suspension. This project rollout cannot migrate the Hub.
   Use the reviewed `install.sql` once on a database with no project schema.
   It stops if `b4projects`, `b4beta` or the worker role exists. An install
   without `b4projects.objects`, `b4projects.usage` and their triggers cannot
   be upgraded, and the project server refuses to start on it.
   **Do not replace a hosted install yet.** See
   [Replacing an install](#replacing-an-install). Use
   `psql -X` with a direct verified TLS connection to the exact beta host as
   `b4hub_owner`. Never put connection secrets in arguments. Each script
   rechecks its target. Use a fresh window directory for `open.sql` and its
   matching `grant.json` and `close.sql`. The 45 minutes start at render time.
   Opening creates a worker role without login. A later general-project
   window may reuse only the recorded worker role for that owner and
   workspace. An earlier v1 role needs explicit cleanup and retirement
   before the first general-project worker is installed. Closed grants
   reserve their project IDs. This beta has no same-project renewal.
   Review a separate, temporary worker login procedure
   before enabling it. Do not delete or replace the owner, writer or grant
   until all provider receipts have been reconciled.
4. Verify the exact dedicated US `b4run` workspace and an empty inventory.
   Preserve the build seed privately for recovery. The attended worker uses
   `/run/b4beta`, the pinned host with `/b4hub?sslmode=verify-full` and
   the existing [launcher](beta-worker.sh). No OpenAI key. Never send a
   LangSmith key to the Mac app, web task or build. For authorized rotation,
   invoke the installed launcher with `rotate` and a private pipe containing
   only the replacement key. It verifies the same workspace before atomic
   replacement. Keep the original seed and reconcile uncertain submissions.
5. Start the supervisor and [watch the window](BACKUP.md). Confirm HTTPS
   health, normal sign-in, and rejection of a second account. The tester
   follows the [Mac guide](MAC.md) and optional [phone guide](PHONE.md).
   The original starter needs no operator project ID. Only the invited
   writer can bind its first reviewed backup. Enabling requests a preview.
   A change to `src/app/release-notes/index.ts` can replace it. A rejected
   preview leaves the backup intact. A pause or handoff ends eligibility.
   For general projects use the project-specific launcher and report in
   [the supervisor guide](SUPERVISOR.md). Match the offer to the exact
   saved tree and review its permitted entries in the Mac app. Keep all
   workers in the same approved beta and account.
6. Close with the matching `close.sql` before explicit `drain`. Export
   receipts on every transition. Require confirmed empty provider inventory
   even for an unused window. Stop and reconcile lost responses instead of
   retrying creation. Verify the final receipt export, remove the worker key,
   revoke its login and verify teardown of the temporary worker. Preserve
   evidence on any uncertainty. Removing project routes must leave the
   original Hub service, load balancer, DNS, backups and authentication intact.
   Do not restore an active grant from a backup. Another window requires a
   reviewed retirement procedure.

## Replacing an install

The only existing install is the owner's local one. It is recreated by
recreating its local database, as the
[companion guide](../hub/README.md#run-against-a-dedicated-development-hub)
describes.

No reviewed procedure exists for retiring `b4projects`, `b4beta` and the
worker role from a shared hosted Hub database. None was written or run, and
`install.sql` refuses while any of them exists. One must be written and
reviewed before any hosted install is replaced. It must say what happens to
the cleanup ledger in `b4projects.jobs`, which can hold the only record of a
provider target that still needs removal. Moving to a new database instead
loses the Hub's own accounts, devices and sessions, so every Mac has to enroll
again.

## Project limits and usage totals

The `projects.count` and `projects.retainedBytes` entitlements limit each
owner's backups. With nothing assigned they are 32 projects and 128 MiB. Set
them with [`b4hub entitlements`](../../Infra/README.md#14-entitlements-usage-the-storage-ceiling-and-the-recent-window)
and read an account's totals with `b4hub accounts show`. They do not enable,
fund or extend a preview. Those limits stay in each grant.

The database keeps the totals in `b4projects.objects` and `b4projects.usage`.
If one is wrong, run the
[manual recount](../hub/README.md#stored-totals-and-the-recount) as
`b4hub_owner`, one organization at a time, over the same verified TLS
connection as `install.sql`. That organization's saves wait until its
transaction ends. Nothing schedules it. Totals after a dump and restore have
not been verified, so recount each organization in a restored database before
relying on them. The recount has run only in local tests, not on a hosted
database or as its real owner role.

## Repeatable local evidence

From the repository root, run the following on a disposable test cluster
only. The integration uses two synthetic registrations, the Rust project
server, private PostgreSQL roles, an in-memory object transport, checked
generated CLI files and a simulated provider. It never needs a cloud key.

```bash
python3 -B -m unittest discover -s Preview/hosted -p 'test_*.py'
npm test --prefix Preview
export CARGO_TARGET_DIR="$PWD/Hub/target"
source <(./Hub/scripts/test-db.sh)
cargo test --locked --manifest-path Preview/hub/Cargo.toml
cargo build --locked --manifest-path Preview/hub/Cargo.toml --example fixture
B4_SUPERVISOR_TEST=local-only node --test Preview/test/supervisor.test.mjs
./Hub/scripts/test-db.sh --stop
```

The seven files in `Preview/test/fixtures/release-team` are generated by
the CLI locked in `Preview/example/project`. The fixture overlays them on
the version retrieved through the object API. The worker checks every byte
against the reviewed report. The test covers the server boundary and
recovery. A live image, signed installation and provider trial remain separate gates.
