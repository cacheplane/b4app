# Hub entitlements and metering

Date: 2026-12-30. Owner: Brian Love. Status: draft for the owner's approval.

This is the first of the projects that take the hub from "it works for the owner" to "ready for the first people who sign in". The others (the recent window, the operator surface, and moving project sync and previews onto the standing hubs) are designed separately and depend on this one. Backup monitoring, retention and deletion policy, disaster recovery and alerting belong to the existing Hosted services workstream, not to a project here; that policy must record that the hub always retains conversation data, with account deletion the only removal.

The owner's direction on environments (2026-12-30): one beta environment and one production environment, with no separate environment for the developer beta. So the project services now rehearsed as disposable stacks (`Preview/hosted/`) will run on `hub.test.b4.run` and `hub.b4.run`, and their authorization and limits will read the entitlements defined here rather than a second mechanism. Context: `docs/deployment-architecture.md`, "Current state (inspected 2026-12-30)".

## Intent

Today anyone with a passkey or an Apple ID can sign in to `hub.b4.run`, and the hub accepts and keeps whatever their Mac sends, with no record of how much that is and no way to say what an account is allowed. Before more people arrive, the hub needs to know two things about every account: what it is entitled to, and how much it is storing. It needs to stop accepting history from an account only at a ceiling set far above any real use.

Nothing a normal user sees changes. Sign-in stays exactly as it is: passkey or Apple ID, no email step, no plan picker, no card.

The owner's direction:

- The hub retains all synced data. D-089 stands. Restrictions are on what an account may read back or add, never on what the hub keeps.
- Access is restricted by an **assigned entitlement**, not by a plan, "so that we can support teams and access controls in the future".
- "Recent" for the later access rule is 30 days of activity with pinned threads exempt, and up to a size. This project stores those values; it does not enforce them.
- Keep the safety ceiling.

## Goals

1. Every account has effective entitlements the hub can resolve on any request, with no step added to sign-in.
2. One account, or one organisation, can be given a different allowance without a release.
3. The hub knows each user's stored bytes, exactly enough that the ceiling is enforced on the push that reaches it.
4. An account at its ceiling is refused new history from its Mac with a reason the Mac can show. Nothing already stored is touched and the phone keeps working.
5. An app can read its own entitlements and usage.
6. The operator can read usage and read and change assignments and defaults from the hub's command line.
7. A self-hosted hub behaves exactly as it does today unless its operator sets limits.

## Non-goals

- Enforcing the served window or served size. That is project 2.
- Plans, billing, payment, or any purchase flow.
- Teams, membership, roles, invitations. The assignment shape allows an organisation subject; nothing assigns one.
- An admin HTTP API or UI. That is project 3.
- Turning device counts or request rates into entitlements. They stay the fixed limits they are.
- Any screen in the apps beyond the Mac's ceiling notice.
- Metering the change feed, column clocks, or anything outside the synced tables.

## Anti-goals

- Deleting, truncating or hiding stored rows to bring an account under a limit.
- A cloud-only code path, an AWS dependency, or a limit that applies on a hub whose operator did not set one.
- A new step, prompt or delay at sign-in.
- A usage number that can silently drift from the truth. Drift must be detected and logged, not assumed absent.
- A ceiling refusal that makes the Mac discard the refused changes. They must stay queued so a raised ceiling lets them through.
- Reading an entitlement or usage of another tenant. Both new tables are under forced row-level security like every tenant table.

## Constraints

- `Hub/` stays one image for cloud and self-hosting; the hosted hubs differ only in configuration and data.
- Migrations are forward-only and frozen once shipped (`tests/migrations_frozen.rs`); a release's migration must not break the release before it.
- The serving role `b4hub_app` can read `hub_settings` but not write it; only the owner role (the operator commands) writes it.
- Every tenant transaction sets `b4hub.org_id` (`b4hub-db/src/tenant.rs`); pushes to one organisation are serialised by `lock_org` (`b4hub-db/src/changes.rs`).
- The hub runs two tasks in production. Anything periodic runs on every instance and must be safe under that.
- Clients on protocol 2 are in the field. The API changes here are additive and must not need a protocol bump.
- `ORG_TABLES` in `b4hub-db/src/accounts.rs` is the hand-kept list account deletion uses; new tenant tables join it.

## Approaches

Two questions, decided by the owner on 2026-12-30.

**Where the usage number comes from**

| | Approach | Trade-off |
| --- | --- | --- |
| A (chosen) | Count as it is written, inside the push transaction, with a scheduled recount that corrects and reports drift | Exact ceiling and a one-row read; touches the push path |
| B | Recount on a schedule only | Push path untouched; the number is stale, the ceiling can be overshot between runs, and the scan grows with the data on a small database |
| C | Sum the change feed's recorded sizes | No new bookkeeping; measures bytes sent, not stored (a streaming reply rewrites one row many times), and the feed is pruned at 30 days |

**Where assignments live**

| | Approach | Trade-off |
| --- | --- | --- |
| 1 (chosen) | An assignments table in the hub's database, hub-wide defaults in `hub_settings` | Per-account allowances and the shape teams need; one migration |
| 2 | Environment variables only | Cheaper; no per-account difference, and teams would need the table anyway |

Dropped: a separate accounts service the hub calls (breaks the one-image rule, a second thing to run), and enforcement at the load balancer or WAF (neither knows the account or its usage).

A with 1 is the only pairing where the ceiling is exact and a single account can differ.

## Design

### Entitlements

An entitlement is a named allowance with a non-negative integer value, or unlimited. Three exist:

| Key | Meaning | Unit | Enforced by |
| --- | --- | --- | --- |
| `history.servedDays` | How far back the hub serves a thread's transcript by last activity; pinned threads are exempt | days | project 2 |
| `history.servedBytes` | The most transcript the hub serves an account | bytes | project 2 |
| `storage.retainedBytes` | The ceiling on what the hub stores for a user | bytes | this project |

"Assignment" is used throughout, not "grant": the project preview work already uses "grant" for the operator's time-boxed approval of a worker, which is a different thing and stays as it is.

The keys are a static list in `b4hub-core`. The `projects.*` family is reserved for project sync and preview limits and is not defined here. An unknown key is refused by the command line and ignored, with a warning, if found in stored data.

### Assignments and resolution

An assignment gives one entitlement a value for a subject. A subject is a user or an organisation. An assignment may expire and may carry an operator's note.

The effective value of an entitlement for a user is the first of these that exists:

1. an unexpired assignment to that user,
2. an unexpired assignment to the user's organisation,
3. the hub's default for that key,
4. the key's own fallback.

Each key declares its fallback in the static list. The three keys here are limits, and their fallback is unlimited. A later key that gates a feature (who may sync projects or run previews) declares a fallback of zero, so a feature is off until assigned. Without this, "nothing configured" would mean "allowed" for a feature that should be invitation-only.

The most specific wins, not the largest, so an operator can also lower one account. There is at most one live assignment per subject and key; assigning again replaces it.

Nothing is written at sign-up. A new account has no assignments and resolves to the hub's defaults, which is how every account "gets" the default allowance and how changing a default reaches everyone at once. This is my call; the owner asked for assigned entitlements, and a default that applies by resolution is the assignment for accounts with none of their own.

Hub defaults are one `hub_settings` value, `default_entitlements`, a map from key to value. A hub with no such value, or with a key absent from it, is unlimited for that key. So a self-hosted hub and a freshly upgraded hosted hub both behave as they do today until an operator sets defaults.

### Metering

Each user has one usage row: the bytes currently stored for them across the eleven synced tables (`SYNCED_TABLES` in `b4hub-core/src/change.rs`), counting soft-deleted rows, because the hub keeps those.

The number is maintained in the same transaction that changes the rows. Each time a synced row of the user is inserted or updated inside a tenant transaction, the usage row moves by the difference between the row's new and old size. A change that is rolled back at its savepoint gives its bytes back with it. This is my call for the mechanism: a row-level insert and update trigger on each synced table, so the push path and any later tenant-scoped writer are counted without each having to remember. The builder may instead measure in `apply` if a trigger proves unworkable.

Three writers are outside that, each with a stated rule so none is a silent miss:

- **Migrations.** They run as the owner with no tenant set, and the usage table is forced like every tenant table, so a trigger firing there would either fail the migration or update nothing. The trigger therefore does nothing when no tenant is set. Any migration that changes synced rows must end by recomputing usage for the rows it touched, lifting and restoring `FORCE` on the usage table as `0020_user_settings_rows.sql` does for the tables it rewrites. This migration's own backfill does the same. The daily recount is the backstop and reports anything a migration got wrong.
- **Account deletion and merge.** Neither writes synced rows. Deletion removes the organisation and everything in it; a merge moves sign-in identities and then deletes the source organisation (`accounts.rs`). Both remove the usage and assignment rows with the organisation. There is no delete trigger, because nothing else hard-deletes a synced row.
- **Soft delete and revive** are updates and are counted by the trigger like any other.

One size function defines "bytes stored" and is used by both the write path and the recount, so that a correct write path recounts to zero drift. The exact function is left to the builder; it must be deterministic for a given row and must not depend on storage compression.

**Recount.** The daily maintenance loop (`serve::prune_loop`), organisation by organisation and under that organisation's push lock, recomputes each user's stored bytes from the tables and compares. A difference is corrected and logged at `warn` with the organisation, the user and the size of the drift. An operator command runs the same recount on demand.

**Existing accounts.** The migration that adds the usage table fills it from the tables as they stand, so the first push after the upgrade is already checked against a real number.

### The ceiling

At the start of a push, after the organisation lock, the hub reads the user's stored bytes and effective `storage.retainedBytes`. If the device is a Mac and stored bytes are at or above the ceiling, the whole request is refused and nothing is recorded: no feed entry, no sequence, no applied row.

- The check is "already at the ceiling", not "this push would cross it". An account can therefore exceed its ceiling by at most one request body (32 MiB). That is acceptable for a limit whose purpose is to stop a runaway, and it avoids sizing a batch before applying it.
- Only Mac pushes are refused. A phone's writes are a short allowlist of small columns (pin, archive, title, drafts, settings); refusing them would break the phone for an account whose Mac is the cause. This is my call.
- The refusal is a whole-request error with its own code, `storage_ceiling`, carrying the stored bytes and the ceiling in its details. It is deliberately not one of the per-change rejection codes: a rejected change is one the client gives up on, and these must stay queued.
- Pulls, snapshots, the relay and sign-in are unaffected. The account keeps reading everything it has and its phone can still drive the Mac.
- A cheaper first check runs before the request body is read: if the caller is a Mac whose last known usage is at or above its ceiling, the hub answers `storage_ceiling` at once. The check after the lock stays as the authoritative one. This matters because a Mac build that does not know the code keeps retrying (below), and each retry would otherwise upload a full batch and take the organisation's lock.
- The response carries a retry hint (`Retry-After` and the same value in the error details), one hour by default.
- The refusal is logged at `warn` once per user per instance per hour, not once per attempt.
- Nothing lowers stored bytes short of deleting the account, since the hub removes no synced row. An account at its ceiling stays there until an operator assigns it more. The log line names the organisation, user and device, so the operator can see it.

**The Mac.** On `storage_ceiling` the Mac keeps its unsent changes, stops pushing until the retry hint has passed (the 30-second timer and the push after each local write both respect it), and shows that the hub is not accepting more history from this account, with local work unaffected. When a later push succeeds the notice clears. The wording and where it sits are left to the builder, following the existing sync-status surfaces. Pulls continue throughout.

A Mac build that predates this code sees an error it does not know. Checked on 2026-12-30: it keeps its changes, because rows are marked synced only after a successful response (`HubSync.swift`, the push around `markSynced`), and it retries on its normal schedule, every 30 seconds and 250 ms after each local write. That is why the hub refuses before reading the body. It is accepted for a limit only a runaway account reaches.

One thing was not traced and the builder must check it: logging out pushes once and signs out even if the push fails (`AccountCommands.swift`). If the unsent queue does not survive that, it is existing behaviour for any failed push and is not changed here, but the notice must say that history not yet at the hub stays on this Mac.

### What the apps can read

`GET /v1/me` gains two objects:

- `entitlements`: the three effective values for the caller, each a number or `null` for unlimited.
- `usage`: `storedBytes` and the time of the last recount.

Both are additive. Neither app shows them in this project.

### Operator commands

Added to the `b4hub` binary beside `maintenance` and `protocol`, run as the owner role through the admin task on the hosted hubs:

- Show and set the hub's default entitlements.
- Assign an entitlement to a user or an organisation, with a value or unlimited, an optional expiry and note; remove one; show a user's assignments and effective values with where each came from.
- Show a user's usage; list the largest users of the hub; run a recount for one organisation or all.

Exact subcommand names and output are left to the builder, in the style of the existing commands. Output never includes a token or secret.

### Rollout on the hosted hubs

1. Ship. No defaults are set, so every account is unlimited and nothing is refused. Usage is being counted.
2. Read real usage with the operator command on test, then production.
3. Set the defaults on test, then production, from what was measured. The placeholders until then are 30 days, 1 GiB served and 25 GiB retained; the two sizes are guesses and must be replaced by measurement before they are set.

Setting defaults is an operator action on each hub, recorded in `docs/verification/`. It is not part of a deploy.

## What changes

- **Hub database.** One migration: the assignments table and the usage table, both tenant tables under forced row-level security with the standard policy; the metering on the synced tables; the usage backfill. Both tables reference their organisation with `ON DELETE CASCADE` and also join `ORG_TABLES`. The cascade is for the rolling deploy: a task still on the previous release deletes only the tables it knows, and without the cascade its account deletion and phone merge would fail on the new tables' foreign keys while both releases are serving.
- **Hub core and db crates.** The entitlement keys; resolution; default settings read and write; the usage read; the ceiling check in the push path; the recount.
- **Hub service.** The `storage_ceiling` error; `GET /v1/me`; the recount in the maintenance loop; the operator commands.
- **Mac.** Handling `storage_ceiling` in hub sync and the notice.
- **Docs.** `Hub/API.md` (the error, `/v1/me`), `docs/schema.md`, the operator runbook in `Infra/README.md`, a decision record (next free number at the time of the pull request), and `docs/milestones.md`.
- **Unchanged.** The iOS app, the relay, sign-in, the Helm chart and Compose files (unlimited by default needs no new value), Terraform.

## Verification

Fixture tests, in the style of the existing `b4hub-db` and `b4hub` test suites:

- Resolution: user assignment over organisation assignment over default over the key's fallback; an expired assignment is skipped; a lower user assignment beats a higher default.
- Metering: insert, update, soft delete and revive each move the number by the row's size change; a change rolled back at its savepoint moves nothing; a change skipped because the row id belongs to another user moves nothing; a duplicate change moves nothing.
- Recount: a usage row made wrong on purpose is corrected and the drift is reported; a correct one reports none.
- Ceiling: a Mac push at the ceiling is refused whole, with no feed entry and no sequence consumed; a phone push at the ceiling is applied; a push under the ceiling that ends over it is applied and the next is refused; raising the assignment lets the same batch through.
- Tenancy: another organisation's assignments and usage are invisible and unwritable under row-level security; account deletion removes both.
- Unlimited: with no defaults and no assignments, behaviour is identical to today.
- Project companion: `Preview/hub/schema.sql` still installs, and the companion's tests still pass, against a database migrated through this project's migration.
- Migration: the frozen-migration pins are updated; the backfill matches a recount on a database with existing rows; a synced-table write with no tenant set neither fails nor changes usage.
- Previous release: deleting an organisation by removing only the previous release's table list, then its users and the organisation, succeeds with assignment and usage rows present.
- Early refusal: a Mac at its ceiling is refused without the body being read, the response carries the retry hint, and repeated attempts produce one log line in the hour.
- Mac: with the fake hub returning `storage_ceiling`, unsent changes are kept, the notice shows, and a later success clears it.

Live, recorded as a gate: on the test hub, usage for a known account matches a recount; a test account given a ceiling below its usage is refused from a Mac and still works from a phone; raising the assignment drains the Mac's queue.

## Left to the builder

- Table and column names, the assignment's uniqueness rule, and indexes.
- The size function, and trigger versus in-`apply` measurement, within the rules above.
- Whether the usage row is keyed by user alone or by organisation and user (a user belongs to exactly one organisation today).
- HTTP status for `storage_ceiling`, following `b4hub/src/error.rs`.
- The slow retry interval on the Mac and the notice's wording and placement.
- Command names, flags and output format.
- Where the early check gets the caller's platform and last known usage (whether `AuthedDevice` already carries the platform), and how the hourly log limit is kept per instance.
- How long the recount holds an organisation's push lock, and whether it should count table by table to keep that short.
- Whether the largest-users listing needs an index or is fine as a scan at today's size.
