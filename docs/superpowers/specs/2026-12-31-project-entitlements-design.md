# Entitlements for projects: design

Date: 2026-12-31. Status: approved by the owner 2026-12-31. Builds on PR 532
(`feat/project-library-general-previews`, head `bb656aa6`), which already contains the merged
hub entitlements, recent window and operator command line.

## Intent

The project server limits each owner to 32 projects and 128 MiB of retained source, as two
constants in `Preview/hub/src/registry/usage.rs`. The hub already has assigned entitlements
(user, then organization, then hub default, then a built-in fallback) and operator commands for
them. This change makes the two project limits entitlements, so an operator can raise, lower or
remove them per account or organization without a new build, and makes project usage a stored
figure the operator can read.

The owner chose: entitlements cover project count and project bytes only; a stored counter
rather than counting on each check.

## Goals

- Two new entitlement keys decide the project limits. With nothing assigned, behaviour is the
  same as PR 532 today (32 projects, 128 MiB).
- Project usage per owner is stored and kept current by the database, and matches what PR 532's
  query would compute.
- The operator can see an account's project usage and limits from `b4hub`.
- The Mac shows the account's real limits, including "no limit".

## Non-goals

- Previews. The per-project operator grant, its submission count, budget, expiry and consent
  stay exactly as PR 532 has them. No entitlement gates, funds or replaces a preview.
- Pruning revisions or deleting stored objects to get an account back under a limit.
- A customer-facing view of usage beyond the existing project library line.
- Adding project bytes to the hub's chat figure `user_usage.stored_bytes`.

## Anti-goals

- A restored backup must never authorize a deployment. Nothing here touches the offer or grant.
- A storage or count refusal must never be reported as a preview failure, and a closed preview
  window must never block a backup. The two refusals stay separate.
- Lowering a limit below what an account already holds must not lock that account out of
  pausing, handing off, or re-saving what it already has.
- The stored figure must not drift from the revisions it summarises without a way to detect and
  repair it.

## Constraints

- The project schema (`Preview/hub/schema.sql`) lives outside the hub's migrations, is installed
  whole by `Preview/hosted/window.py`, and is pinned there by SHA-256. Editing it means a new
  digest in the same commit.
- The project server connects as `b4hub_app` (no superuser, no BYPASSRLS). Every table is under
  forced row-level security keyed on `b4hub.org_id`.
- Hub migrations are frozen and pinned. This design adds none.
- Entitlement values are `Unlimited` or `Limit(u64)`.
- PR 532 is still moving. This branch is stacked on it and is rebased when it changes.

## Approaches considered

1. **Count on demand.** Keep PR 532's query, which reads every revision of the owner at each
   check, and swap the constants for entitlements. Smallest; no new schema. Cost grows with
   revisions, which are never pruned, and the operator has no cheap figure to list.
2. **Stored counter (chosen).** Totals kept by triggers, the way chat storage is metered. Checks
   and operator reads are one row. Costs new schema, triggers and a recount.
3. **Count on demand, after 532 merges.** Same as 1, started later.

The owner picked 2.

## Design

### Entitlement keys

In `Hub/crates/b4hub-core/src/entitlements.rs`, add to `KEYS`:

| Key | Fallback | Meaning |
|---|---|---|
| `projects.count` | `Limit(32)` | most projects an owner may hold |
| `projects.retainedBytes` | `Limit(134217728)` | most retained project source, in bytes |

The existing `b4hub entitlements` commands and `/v1/me` pick up new keys with no further work.
`b4hub-db` gains a public function that resolves one key for one user inside a caller's
transaction (today `effective_in` is crate-private), so the project server reads limits in the
same transaction as usage.

### Stored usage

Added to `Preview/hub/schema.sql`:

- `b4projects.objects (org_id, owner_id, project_id, sha256, size)`, primary key on all but
  `size`, foreign key to `projects` with `ON DELETE CASCADE`. One row per distinct object in a
  project across all its revisions. This is the billing rule PR 532 states: an object is billed
  once per project, including across rollbacks; the same digest in two projects is billed twice.
- `b4projects.usage (org_id, owner_id, project_count, retained_bytes)`, primary key
  `(org_id, owner_id)`.
- Triggers, `SECURITY DEFINER` with a pinned `search_path`:
  - after insert on `revisions`: insert the revision's files into `objects`, skipping digests
    the project already has;
  - after insert or delete on `objects`: add or subtract `size` in `usage`;
  - after insert or delete on `projects`: add or subtract one in `usage`.
  Cascading deletes (a deleted device, account or project) fire the row triggers, so the totals
  fall with the data.
- Both tables get forced row-level security with the same tenant policy as the rest, and
  `b4hub_app` gets `SELECT` only. Only the triggers write them.
- `b4projects.recount_usage()`: rebuilds `objects` and `usage` for the organization the
  session's tenant setting names, from that organization's `projects` and `revisions`, and
  returns how many owners' totals changed. It never lifts row-level security, so it is safe
  while the server is running; for each owner it takes the same advisory lock commits take
  before rewriting that owner's rows. With no tenant set it raises an error rather than
  reporting zero. It is the repair path and the test oracle. Execute is not granted to
  `b4hub_app`.

A project paused before its first upload has a `projects` row and so counts as one project with
no bytes, as in PR 532.

### Admission

`registry/usage.rs` keeps its two call sites (plan, and commit under the account-wide advisory
lock PR 532 added). The check becomes:

1. Read the owner's `usage` row (absent means zero) and the two effective limits.
2. Work out what this request would add: one project if the project does not exist yet; the
   sizes of the request's files whose digests the project does not already hold.
3. Refuse only when a figure would grow and would end above its limit. `Unlimited` never
   refuses. A request that adds nothing to a figure is never refused on that figure, even when
   the account is already over it.

The refusal stays `409 project_quota` with PR 532's wording, which the Mac in PR 532 already
recognises. PR 532's on-demand `retained` query is removed from the server and kept in the test
suite as the oracle for the stored totals.

Ending exactly at a limit is allowed (32 of 32), matching PR 532.

### Usage endpoint and the Mac

`GET /v1/projects/usage` reads the stored row and the effective limits. `projectLimit` and
`storageLimitBytes` become `null` when unlimited. On the Mac, the two limit fields become
optional, the client stops requiring them to be positive, and the library line and the command
line print the figure alone when there is no limit ("12 projects · 40 MB").

### Operator

`b4hub accounts show` adds a projects line: count and retained bytes. The two limits already
appear in its entitlements list, so they are not repeated. It has three states: the project
schema is not installed (`projects not installed`, `null` in `--json`); it is installed but the
connecting role cannot read it (`projects not readable by this role`, `{"readable": false}`);
or the totals. The command never fails because of the project schema. No new commands: limits
are set with the existing `entitlements` commands.

As built, three further points differ from the first draft of this document: `b4projects.usage`
has no CHECK constraints and its decrements stop at zero, so a drifted total can never block a
delete; a usage row is removed when both totals reach zero, so a deleted account leaves none;
and a limit of 0 is a real limit, while a limit too large for the client is reported as none.

### Recount

`recount_usage()` is run by the operator, one organization at a time, with the procedure
documented in `Preview/hub/README.md` and `Preview/hosted/INTEGRATION.md`. The project server
does not run it; it has no right to. It is not run at install: a fresh install has nothing to
count.

### Existing installs

The owner ruled (2026-12-31): the only install is the owner's own, so it is recreated, not
upgraded. There is no new upgrade script and no backfill.

- New SQL goes into `schema.sql` only. PR 532's upgrade scripts are left alone, and the new SQL
  is placed so the existing test that requires the tail of `schema.sql` (from `attach_source()`
  on) to equal `upgrade-usage.sql` still holds.
- The server's startup check (`Preview/hub/src/main.rs`) also requires the new objects, so an
  old database refuses to start instead of failing on each request.
- New digests in `window.py` for every pinned file that changes.

### Records

- One decision record, next number at PR time (`Scripts/docs-index.sh --next`, currently D-430):
  project limits are entitlements; project bytes are metered apart from chat storage.
- `Hub/API.md` and `Preview/hosted/INTEGRATION.md` updated for the keys, the nullable limits and
  the recount.
- `docs/milestones.md` kept current.

## Testing

- Hub: key resolution for the two keys, including fallbacks (the existing test that pins three
  keys with unlimited fallbacks is updated); `accounts show` with and without
  the project schema.
- Project server (`cargo test --manifest-path Preview/hub/Cargo.toml`): stored totals equal the
  PR 532 query after commits, rollbacks to an earlier tree, the same file in two projects,
  project deletion and device deletion; `recount_usage()` changes nothing after those,
  repairs a deliberately corrupted row, and errors with no tenant set. The recount tests
  connect as a role that is not a superuser and cannot bypass row-level security, since
  the existing admin test connection would hide a recount that sees no rows; admission at, under and over each limit; an over-limit
  account can still pause and re-save; unlimited; two concurrent commits to different projects
  cannot together pass a limit.
- Python and Node suites in `Preview/` for the new schema digest and install.
- Swift: decoding `null` limits, the library line and the command-line output.

Nothing here is exercised on the test hub or production; that needs the owner.

## Calls made by the author, for the owner to check

- Fallbacks are 32 and 128 MiB rather than unlimited, so approving this changes nothing for any
  account until something is assigned.
- An over-limit account is refused only for requests that grow the figure it is over.
- Unlimited is sent to the Mac as `null`.
- No dedicated operator command for project usage; it appears in `accounts show`.
- The recount works one organization at a time and is safe to run live, rather than a
  stop-the-server rebuild of everything.
- The recount is not scheduled. The hub's daily recount cannot reach a schema it does not own.

## Left to the builder

- Trigger and function bodies, index choices on `objects`, and whether the revision trigger
  expands the JSON in SQL or PL/pgSQL.
- The exact name and signature of the new public entitlement lookup in `b4hub-db`.
- How `accounts show` lays out the projects section, within the existing style.
