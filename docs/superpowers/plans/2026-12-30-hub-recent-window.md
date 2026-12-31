# Hub Recent Window Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** With a history entitlement set, a phone holds transcripts only for the threads inside the account's window; every other thread stays listed and loads its transcript live from the Mac.

**Architecture:** The hub keeps one `thread_window` row per thread (last activity, transcript bytes, served or not). A pure rule in `b4hub-core` picks the served set; `b4hub-db` runs it inside each push and in the daily pass, and stamps every change of state with a number from the feed's own sequence. Pulls and snapshots leave out `displayItems` of threads that are not served and carry the state changes in a new `window` field; the phone drops or refetches a transcript accordingly, refetching through a new endpoint. Older threads are read through a new read-only relay method that the Mac answers from its own database in chunks that fit the existing frame limit.

**Tech Stack:** Rust (axum, sqlx, clap) in `Hub/`, PostgreSQL 17, Swift (Mac coordinator, iPhone mirror, shared UI).

**Spec:** `docs/superpowers/specs/2026-12-30-hub-recent-window-design.md`

**Base:** branch `blove/hub-recent-window-design`, which sits on `blove/hub-entitlements-design` (pull request 526). Project 1's code is assumed present.

## Global Constraints

- Hub tests, from `Hub/`: `./Scripts/fetch-postgres.sh` once from the root, then `source <(./scripts/test-db.sh) && cargo test --workspace --locked`, and `./scripts/test-db.sh --stop` after. One `cargo test` per checkout at a time. Also `cargo fmt --all -- --check` and `cargo clippy --workspace --all-targets --locked -- -D warnings`.
- Swift tests, from the root: `./Scripts/test-swift.sh --filter 'SuiteName|OtherSuite'` for the suites a task names; `swift format lint --strict --recursive Sources Tests Apps Package.swift` before every commit that touches Swift.
- Never touch AWS, a hosted hub, or any database other than the local test cluster.
- The hub never deletes or truncates a stored row to enforce the window. It only leaves `displayItems` out of what it serves.
- Only `displayItems` is withheld. Thread rows, turns, runtime requests, background tasks and drafts are always served.
- With neither `history.servedDays` nor `history.servedBytes` set for a user, pulls, snapshots and the phone's mirror are identical to today and no `window` entry is ever sent.
- No new protocol version. Everything here is an addition to client protocol 2. Do not change `ClientProtocol::SUPPORTED`, the protocol floor, `HOST_FRAME_MAX`, `CLIENT_FRAME_MAX`, `WIRE_MAX`, or the phone socket's `maximumMessageSize`.
- Names, exactly: table `thread_window`; wire field `window`; entry fields `threadId`, `served`, `hasTranscript`; endpoint `GET /v1/threads/{id}/transcript`; error code `transcript_withheld` (HTTP 403); relay method `thread.history`; migration `0028_thread_window.sql`.
- `thread_window` is a tenant table: `ENABLE` and `FORCE ROW LEVEL SECURITY` with the standard `tenant_isolation` policy, `org_id ... REFERENCES orgs (id) ON DELETE CASCADE`, listed in `ORG_TABLES`. It is **not** added to `SYNCED_TABLES` and is not metered.
- "Not deleted" for a thread means `deleted_at IS NULL AND "userDeletedAt" IS NULL`. For a transcript row it means `deleted_at IS NULL`.
- Last activity is the mirror's definition, compared as text: the greatest of the thread's `createdAt`, the `updatedAt` of its latest turn (greatest `createdAt`, then `id`), and the greatest `updatedAt` of its runtime requests. Never the thread's own `updatedAt`. Timestamps are never parsed, so a malformed one cannot fail a push.
- A state change is stamped with `nextval` of the sequence behind `changes.hub_seq`, and only inside a transaction that holds `lock_org`.
- History read through the relay is never written to the mirror, the hub's database, or a log.
- Applied migrations never change. `0027_entitlements.sql` is frozen; do not edit it.
- Take the decision number with `Scripts/docs-index.sh --next` when opening the pull request, not before. Never add to `docs/decisions.md` or `docs/verification.md`.
- Secrets, tokens and row content never appear in command output or logs.

## Review Focus

1. **A fully filtered page.** A pull page whose every change is a withheld transcript row must still advance the cursor and must not long-poll while more is waiting. A reasonable phone keeps syncing instead of stalling. (Task 4)
2. **A refetch racing the feed.** Changes to a thread's transcript that land between the "available" entry and the end of the refetch must leave the phone with the newest payload, never an older one. (Task 9)
3. **An imported thread with no turns, withheld.** It must not read "No messages yet" in the list or in the thread. (Task 9, Task 10)
4. **A single message larger than one relay frame.** It must arrive whole through `thread.history`, and a page that changes on the Mac mid-read must restart, not splice. (Task 8, Task 10)
5. **A Mac that predates `thread.history`.** The phone must say the history is unavailable from that Mac, not show an empty thread or hang. (Task 10)

Each line's test is in the task named.

---

### Task 1: The per-thread numbers

**Files:**
- Create: `Hub/crates/b4hub-db/migrations/0028_thread_window.sql`
- Create: `Hub/crates/b4hub-db/src/window.rs` (register in `src/lib.rs`)
- Modify: `Hub/crates/b4hub-db/src/accounts.rs:751` (`ORG_TABLES` becomes 26)
- Modify: `Hub/crates/b4hub-db/tests/migrations_frozen.rs` (pin for 0028), `tests/migrate.rs:21,33` (27 → 28), `tests/environment_history_controls.rs:438-439`, `tests/entitlements.rs:139` (pending count), `tests/accounts.rs:933` (test copy of the table list)
- Test: `Hub/crates/b4hub-db/tests/window.rs`

**Interfaces:**
- Produces, SQL: table `thread_window (org_id uuid, user_id uuid, thread_id text, last_activity text NOT NULL DEFAULT '', transcript_bytes bigint NOT NULL DEFAULT 0, served boolean NOT NULL DEFAULT true, changed_seq bigint, PRIMARY KEY (org_id, thread_id))`, index on `(org_id, user_id)`; index `"displayItems_by_thread"` on `"displayItems" (org_id, "threadId")`.
- Produces, Rust, in `b4hub_db::window`:
  - `pub(crate) async fn refresh_activity(conn: &mut PgConnection, org_id: Uuid, thread_ids: &[String]) -> Result<()>`
  - `pub struct ThreadNumbers { pub thread_id: String, pub last_activity: String, pub transcript_bytes: i64, pub served: bool }`
  - `pub async fn numbers(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<Vec<ThreadNumbers>>`

- [ ] **Step 1: Write the failing tests** in `tests/window.rs`, using `common::{migrated, enrolled, insert, update, delete}` and `changes::push`:

  - `an_item_moves_its_threads_bytes`: push a thread and one `displayItems` row; `transcript_bytes` equals `SELECT b4hub_row_bytes(to_jsonb(d)) FROM "displayItems" d` for that row. Update its `payload` to a longer value: the number moves by the difference. Push a `delete` for the item: the number returns to 0.
  - `a_thread_with_no_items_has_a_row_of_zero`: after pushing only a thread, `numbers` returns it with `transcript_bytes == 0`, `served == true`, `last_activity ==` its `createdAt`.
  - `activity_is_the_mirrors`: thread created `…T12:00:00Z`; turn A created `12:01`, updated `12:09`; turn B created `12:02`, updated `12:03`; request updated `12:05`. `last_activity == "…T12:05:00Z"` (latest turn is B, so `12:03`, and the request is newer). Then rename the thread and set `pinned`: unchanged.
  - `a_write_with_no_tenant_changes_nothing`: as owner with no `b4hub.org_id`, update a `displayItems` row; the statement succeeds and `thread_window` is unchanged.
  - `backfill_matches_a_recount`: `common::migrated_through_then_pushed` to 27 with threads and items, then `migrate_to_latest`; every thread has a row whose two numbers equal a direct computation.
  - `another_org_cannot_see_or_write_the_window` and `deleting_the_org_removes_it`, in the style of `tests/entitlements.rs`.
  - In `tests/accounts.rs`, extend `previous_release_org_delete_still_succeeds` so a `thread_window` row is present.

- [ ] **Step 2: Run them and see them fail.** `cargo test -p b4hub-db --locked --test window` → fails to compile (`window` missing).

- [ ] **Step 3: Write the migration.** `SET LOCAL lock_timeout = '10s'` first, as 0027 does. Create the table, policy and indexes. Create `b4hub_window_item()` as an `AFTER INSERT OR UPDATE` row trigger on `"displayItems"`: return at once when `NULLIF(current_setting('b4hub.org_id', true), '') IS NULL`; otherwise compute `new_bytes` (`b4hub_row_bytes(to_jsonb(NEW))` when `NEW.deleted_at IS NULL`, else 0) and `old_bytes` likewise for an update, skip when the thread id is null or the delta is 0, and upsert `thread_window` adding the delta for `NEW."threadId"` (and subtracting from `OLD."threadId"` if it differs). Backfill one row per existing thread with both numbers, lifting and restoring `FORCE` on `thread_window` as 0027's backfill does for `user_usage`.

- [ ] **Step 4: Implement `refresh_activity` and `numbers`.** `refresh_activity` upserts `last_activity` for the given threads with one statement using the definition in Global Constraints (`ANY($2)` over the ids; a thread id with no `threads` row is skipped). `numbers` reads a user's rows in a tenant transaction.

- [ ] **Step 5: Call `refresh_activity` from the push.** In `changes.rs`, after the change loop and before `push::decide` (:570), collect the thread ids this push touched: every applied change to `threads` (already in `threads`, :472), plus the `threadId` of every applied `turns` and `runtimeRequests` change (look it up by row id when the change is not an insert carrying it; precedent at :329-357). Call `refresh_activity` once with the distinct set.

- [ ] **Step 6: Update the pins and counts** listed under Files. Pin value: `shasum -a 256 Hub/crates/b4hub-db/migrations/0028_thread_window.sql`.

- [ ] **Step 7: Run.** `cargo test -p b4hub-db --locked` → all pass. `cargo fmt` and `cargo clippy` clean.

- [ ] **Step 8: Commit.** `git commit -m "Keep each thread's last activity and transcript size on the hub"`

---

### Task 2: The rule

**Files:**
- Create: `Hub/crates/b4hub-core/src/window.rs` (register in `src/lib.rs`)

**Interfaces:**
- Consumes: `b4hub_core::entitlements::Allowance { Unlimited, Limit(u64) }`.
- Produces:
  - `pub struct Candidate<'a> { pub thread_id: &'a str, pub pinned: bool, pub deleted: bool, pub last_activity: &'a str, pub transcript_bytes: i64 }`
  - `pub fn served<'a>(threads: &[Candidate<'a>], cutoff: Option<&str>, bytes: Allowance) -> std::collections::HashSet<&'a str>` — `cutoff` is `None` for unlimited days, else the text timestamp a thread's activity must be at or after.
  - `pub fn cutoff(now_unix_seconds: i64, days: u64) -> String` — `YYYY-MM-DDTHH:MM:SSZ`, the format the Mac writes.

- [ ] **Step 1: Write the failing tests** in the module:

  - `neither_limit_serves_everything_not_deleted`
  - `days_only`: activity at the cutoff is in; one second before is out.
  - `pinned_is_a_candidate_outside_the_days`
  - `deleted_is_never_served`, pinned or not.
  - `pinned_first_then_newest`: budget 100; pinned old thread 60, recent threads 50 (newest) and 30. Served: the pinned one and the 30.
  - `a_thread_that_does_not_fit_is_passed_over`: budget 100; newest 150, then 40, then 70. Served: 40 only (70 does not fit after 40). 
  - `a_thread_larger_than_the_budget_is_never_served`
  - `bytes_only`: no cutoff, budget 100: every not-deleted thread is a candidate, newest first.
  - `ties_are_stable`: equal activity orders by `thread_id`, so the result is the same on every call.
  - `growing_inputs_do_not_alternate`: for a fixed set, raise one served thread's bytes step by step across the budget; a thread that leaves the result never re-enters while every size only grows.
  - `cutoff_formats_like_the_mac`: `cutoff(1_793_448_000, 30) == "2026-10-01T12:00:00Z"` (1_793_448_000 is 2026-10-31T12:00:00Z), and `cutoff(1_793_448_000, 0) == "2026-10-31T12:00:00Z"`.

- [ ] **Step 2: Run.** `cargo test -p b4hub-core --locked window` → fails to compile.

- [ ] **Step 3: Implement.** Candidates: not deleted, and pinned or `last_activity >= cutoff` (text comparison) or no cutoff. Order: pinned first; within each group `last_activity` descending, then `thread_id` ascending. Walk the order keeping a remaining budget (`i128`); a thread is served when `transcript_bytes <= remaining`. `Unlimited` bytes serves every candidate. `cutoff` formats UTC from the seconds without a time-zone database.

- [ ] **Step 4: Run.** → pass. fmt, clippy clean.

- [ ] **Step 5: Commit.** `git commit -m "Add the rule that picks which threads the hub serves"`

---

### Task 3: Deciding the set, in the push and daily

**Files:**
- Modify: `Hub/crates/b4hub-db/src/window.rs`
- Modify: `Hub/crates/b4hub-db/src/changes.rs` (after Task 1's `refresh_activity` call)
- Modify: `Hub/crates/b4hub/src/serve.rs` (`prune_loop`, after the recount at :403)
- Test: `Hub/crates/b4hub-db/tests/window.rs`, `Hub/crates/b4hub/tests/changes.rs` (`one_pass`)

**Interfaces:**
- Consumes: `b4hub_core::window::{served, cutoff, Candidate}`; `entitlements::effective_in(tx, org_id, user_id, key)`; `lock_org`.
- Produces, in `b4hub_db::window`:
  - `pub struct Transition { pub thread_id: String, pub served: bool }`
  - `pub(crate) async fn decide(tx: &mut Transaction<'_, Postgres>, org_id: Uuid, user_id: Uuid, now_unix_seconds: i64) -> Result<Vec<Transition>>` — caller holds `lock_org`.
  - `pub struct WindowDrift { pub user_id: Uuid, pub thread_id: String, pub recorded_bytes: i64, pub actual_bytes: i64 }`
  - `pub async fn recompute(db: &Db, org_id: Uuid, now_unix_seconds: i64) -> Result<Vec<WindowDrift>>` — takes `lock_org` itself.

- [ ] **Step 1: Write the failing tests** (`common::assign_user_ceiling` is the model for a helper `assign(admin, who, key, value)`):

  - `nothing_set_stamps_nothing`: push threads and items with no assignment; no row has `changed_seq` and all are served.
  - `a_push_over_the_budget_withholds_the_tail`: `history.servedBytes` set to fit two of three threads; after the push the oldest is `served = false` with a `changed_seq` greater than every `hub_seq` of that push.
  - `activity_on_an_older_thread_restores_it_in_that_push`: `history.servedDays = 30`, a thread with activity 40 days before a fixed `now`; `decide` withholds it; push a turn updated at `now`; it is served again with a newer `changed_seq`.
  - `a_pin_from_the_phone_restores_when_it_fits_and_not_when_it_does_not` (enrol an `ios` device with `enrolled_as`).
  - `a_user_deleted_thread_is_withheld`
  - `removing_the_assignment_restores_everything_on_the_next_decide`
  - `decide_is_quiet_when_nothing_changes`: a second `decide` returns no transitions and moves no `changed_seq`.
  - `recompute_corrects_and_reports_bytes`: set a row's `transcript_bytes` wrong as owner; `recompute` returns one `WindowDrift` and the row is right; a second run returns none.
  - `recompute_ages_a_thread_out`: with `now` moved past the cutoff, `recompute` withholds it.
  - In `b4hub/tests/changes.rs`: `one_pass` runs the window recompute for every organisation and logs drift at `warn`.

- [ ] **Step 2: Run** → fail to compile.

- [ ] **Step 3: Implement `decide`.** Read the user's two allowances. If both are `Unlimited` and the user has no row with `served = false`, return empty without reading further (this is the path every push takes on an unlimited hub). Otherwise load the user's rows joined to `threads` for `pinned`, `deleted_at` and `"userDeletedAt"`, call `served`, and for every row whose stored `served` differs, update it and set `changed_seq = nextval(pg_get_serial_sequence('changes', 'hub_seq'))`. Return the transitions.

- [ ] **Step 4: Call `decide` from the push** directly after `refresh_activity`, for the pushing user, with the push's `now` in seconds. Transitions are not part of `PushOutcome`.

- [ ] **Step 5: Implement `recompute`.** One transaction under `lock_org`: recompute `transcript_bytes` for every thread of the organisation from `"displayItems"` and `last_activity` through `refresh_activity`, collect differing byte counts as drift, correct them, then `decide` for every user of the organisation.

- [ ] **Step 6: Call `recompute` in `prune_loop`** after the usage recount, logging each drift at `warn` with organisation, user and thread id (never content), in the style of :406-422.

- [ ] **Step 7: Run** `cargo test --workspace --locked` → pass. fmt, clippy clean.

- [ ] **Step 8: Commit.** `git commit -m "Decide the served set in each push and in the daily pass"`

---

### Task 4: Pulls and snapshots apply the window

**Files:**
- Modify: `Hub/crates/b4hub-core/src/change.rs` (`Page` :377, `Snapshot` :398)
- Modify: `Hub/crates/b4hub-db/src/changes.rs` (`pull_within_for_protocol` :638)
- Modify: `Hub/crates/b4hub-db/src/snapshot.rs` (`take_for_protocol` :42)
- Modify: `Hub/crates/b4hub/src/routes/changes.rs` (`long_poll` :236)
- Test: `Hub/crates/b4hub-db/tests/window.rs`, `Hub/crates/b4hub/tests/changes.rs`

**Interfaces:**
- Produces: `pub struct WindowEntry { pub thread_id: String, pub served: bool, pub has_transcript: bool }` in `b4hub_core::change`, serialised camelCase (`threadId`, `served`, `hasTranscript`).
- `Page` and `Snapshot` each gain `pub window: Vec<WindowEntry>`, serialised as `window` and **omitted when empty** (`skip_serializing_if`), so an unlimited hub's responses are byte-for-byte today's.

- [ ] **Step 1: Write the failing tests:**

  - `a_withheld_threads_items_are_left_out_of_a_pull`: with one thread withheld, a pull from 0 by an `ios` device has no change whose table is `displayItems` and whose row belongs to that thread, has that thread's `threads` and `turns` changes, and has `displayItems` changes of served threads.
  - `the_pull_carries_the_state_change`: the same pull's `window` holds `{threadId, served: false, hasTranscript: true}`; a pull from the returned `next` has an empty `window`.
  - `a_restored_thread_is_reported_available`: after activity restores it, a pull from the earlier cursor reports `served: true`.
  - `a_page_that_filters_to_nothing_still_advances` (Review Focus 1): build a feed where a page of `limit = 2` is entirely withheld items and more follows; the page has no changes, `more == true`, and `next` is the last sequence of the cut. Pulling again from `next` reaches the rest.
  - `next_covers_a_state_change_newer_than_every_change`: after `recompute` withholds a thread with no new push, a pull whose `after` is the feed's maximum returns the entry and a `next` at or above its `changed_seq`; a pull from that `next` returns nothing.
  - `the_snapshot_leaves_out_withheld_transcripts_and_lists_them`: snapshot has no `displayItems` of the withheld thread, has its thread row and turns, and `window` lists every withheld thread of the user and nothing else.
  - `unlimited_responses_have_no_window_field`: serialise a pull and a snapshot on an unlimited hub; neither JSON object has a `window` key.
  - `a_mac_is_filtered_the_same_way`.
  - In `b4hub/tests/changes.rs`: `a_filtered_page_with_more_does_not_long_poll`: `GET /v1/changes?after=…&wait=20` returns at once when the page is empty but `more` is true or `window` is not empty.

- [ ] **Step 2: Run** → fail.

- [ ] **Step 3: Filter the pull.** In the rows query (:654), left-join `"displayItems"` on `c."table" = 'displayItems' AND d.org_id = c.org_id AND d."id" = c.row_id` and `thread_window` on the item's thread, and keep a row unless that window row has `served = false`. Leave `page_cut` as it is. Compute `next` from the cut, not from the surviving rows: when `cut.more`, the last `hub_seq` in `cut.hub_seqs`; otherwise the greater of the organisation's maximum `hub_seq`, its maximum `thread_window.changed_seq`, and `after`. Fill `window` with the caller's rows where `changed_seq > after AND changed_seq <= next`.

- [ ] **Step 4: Filter the snapshot.** For `displayItems`, add the same condition to the per-table SELECT (:60-67). Fill `window` with the caller's rows where `served = false`. Both reads are already inside the snapshot's repeatable-read transaction.

- [ ] **Step 5: Fix `long_poll`.** It waits whenever `page.changes` is empty (:249). Wait only when `changes` is empty, `window` is empty and `more` is false.

- [ ] **Step 6: Run** `cargo test --workspace --locked` → pass. fmt, clippy clean.

- [ ] **Step 7: Commit.** `git commit -m "Leave withheld transcripts out of pulls and snapshots and report the change"`

---

### Task 5: The transcript endpoint

**Files:**
- Modify: `Hub/crates/b4hub-db/src/window.rs`, `Hub/crates/b4hub-db/src/lib.rs` (`Error`, :28)
- Create: `Hub/crates/b4hub/src/routes/transcript.rs`; register in `Hub/crates/b4hub/src/serve.rs` (`router`, :154) and the routes module
- Modify: `Hub/crates/b4hub/src/error.rs` (`From<b4hub_db::Error>`, :336)
- Test: `Hub/crates/b4hub-db/tests/window.rs`, `Hub/crates/b4hub/tests/transcript.rs`

**Interfaces:**
- Produces:
  - `Error::ThreadNotFound` → `ApiError::not_found`; `Error::TranscriptWithheld` → HTTP 403, code `transcript_withheld`.
  - `pub struct TranscriptPage { pub changes: Vec<StoredChange>, pub more: bool }` in `b4hub_core::change`.
  - `pub async fn transcript(db: &Db, auth: &AuthedDevice, thread_id: &str, after: Option<(i64, String)>, limit: usize, max_bytes: usize, client: ClientProtocol) -> Result<TranscriptPage>` in `b4hub_db::window`.
  - `GET /v1/threads/{id}/transcript?afterSequence=<int>&afterId=<string>` → `TranscriptPage` as JSON. Both query parameters or neither.

- [ ] **Step 1: Write the failing tests:**

  - `it_returns_the_threads_items_as_inserts_in_order`: each change is a synthetic insert shaped exactly as the snapshot shapes a `displayItems` row (`snapshot.rs:90`), ordered by `"sequence"`, then `"id"`.
  - `it_pages`: with `limit = 2` and five items, three calls passing the last change's `sequence` and row id return 2, 2, 1 with `more` true, true, false, and no item twice.
  - `a_page_stops_at_the_byte_budget_but_holds_at_least_one`
  - `deleted_items_are_left_out`
  - `a_withheld_thread_is_refused`: `Error::TranscriptWithheld`; over HTTP, 403 with `details.code == "transcript_withheld"`.
  - `an_unknown_thread_and_another_users_thread_are_not_found`
  - `another_org_is_not_found`
  - HTTP: no token → 401; one of the two query parameters alone → 400.

- [ ] **Step 2: Run** → fail.

- [ ] **Step 3: Implement.** One `protocol_read_tx` transaction: find the thread for this organisation and user (else `ThreadNotFound`), read its `thread_window.served` (a missing row counts as served), refuse if false, then select with keyset `("sequence", "id") > ($after_sequence, $after_id)`, `deleted_at IS NULL`, `LIMIT limit + 1`, cutting at `max_bytes` the way `page_cut` does. Clamp `limit` to `MAX_PULL_LIMIT` and use `MAX_PAGE_BYTES`. The handler takes `AuthedDevice` and `SyncProtocol` like `pull`.

- [ ] **Step 4: Run** → pass. fmt, clippy clean.

- [ ] **Step 5: Commit.** `git commit -m "Serve one thread's transcript to a device that is owed it"`

---

### Task 6: `thread.history` on the relay (hub, and the shared wire)

**Files:**
- Modify: `Hub/crates/b4hub-core/src/relay.rs` (`RelayMethod` :58, `as_str` :81, the tests at :214, :222)
- Modify: `Hub/crates/b4hub/src/relay/route.rs` (`find_target` :730, `check_limits` :147, `holdable` :1097), `relay/limits.rs`, `relay/link.rs` (`writes`, :1085)
- Modify: `Tests/Fixtures/sync/relay.json` (one new command; element count 23 → 24)
- Modify: `Sources/WorkspaceSync/RelayWire.swift:5-15` (`case threadHistory = "thread.history"`), `Tests/WorkspaceSyncTests/RelayWireTests.swift` (:18 count, :55, :135)
- Modify: `Hub/crates/b4hub/tests/relay.rs` (`params_for`, :829)
- Test: `Hub/crates/b4hub/tests/relay.rs`

**Interfaces:**
- Produces: `RelayMethod::ThreadHistory`, wire string `thread.history`; params `{"threadId": string, "before": int | null, "offset": int}`; the hub does not interpret the result.
- Produces: `pub const HISTORY_PER_MINUTE: u32 = 600` in `relay/limits.rs`.

The Swift enum case and the fixture change are in this task because `relay.json` is read by both languages and each side asserts one command per method.

- [ ] **Step 1: Write the failing tests** in `hub/tests/relay.rs`, with `FakeDevice`:

  - `history_is_routed_to_the_threads_owner_and_answered`: a client's `thread.history` reaches the owning host; its reply reaches the client unchanged.
  - `history_for_a_thread_of_another_user_is_not_found`
  - `history_is_not_held_for_an_offline_owner`: the client gets the offline error at once.
  - `history_works_in_maintenance_mode` (it is a read).
  - `history_has_its_own_rate`: 100 `thread.history` commands in a minute from one device are all admitted (the general limit is 60), and `turn.send` is still limited at its own number afterwards; the 601st `thread.history` in the minute is refused with `rate_limited`.
  - Core: add `thread.history` to the method-string test (:222) and the fixture count (:214).

- [ ] **Step 2: Run** → fail to compile (non-exhaustive matches at `find_target` and `params_for`).

- [ ] **Step 3: Implement.** Add the variant and its string. In `find_target` route it through the thread arm (:731). It is not `holdable`, does not `starts_a_turn`, and is not in `writes`. In `Commands`, add a `SlidingWindow::new(HISTORY_PER_MINUTE, 60 s)` keyed by device; `check_limits` counts `thread.history` against it **instead of** the general per-device window, and still against the in-flight cap. Reply wait stays `REPLY_WAIT_OTHER`.

- [ ] **Step 4: Update the fixture and Swift.** Add a `thread.history` command to `relay.json` in the form of the `turn.lookup` one; add the enum case; update the three assertions in `RelayWireTests.swift`.

- [ ] **Step 5: Run.** `cargo test --workspace --locked` → pass; `./Scripts/test-swift.sh --filter 'RelayWireTests'` → pass. fmt, clippy, swift format lint clean. Other Swift targets may now have non-exhaustive `switch`es over `RelayMethod`; make each compile by refusing the method as `turnLookup` is refused where it is not handled (Tasks 8 and 10 give it real handlers). Run `swift build` to find them.

- [ ] **Step 6: Commit.** `git commit -m "Route thread.history through the relay"`

---

### Task 7: Operator commands

**Files:**
- Create: `Hub/crates/b4hub/src/cli/window.rs`; wire in `Hub/crates/b4hub/src/cli.rs` (`mod` :30-32, `Command` :56, `run` :546)
- Test: `Hub/crates/b4hub/tests/window_cli.rs` (model: `tests/entitlements_cli.rs`, helper `text(db, line)`)

**Interfaces:**
- Consumes: `window::numbers`, `window::recompute`, `entitlements::effective`, `cli::entitlements::{AccountArgs, find_org, account}`.
- Produces: `b4hub window show --org <slug> --user <name> [--thread <id>]`, `b4hub window recompute [--org <slug>]`.

- [ ] **Step 1: Write the failing tests:**

  - `show_totals`: output has the two effective limits with their source, threads served, threads withheld, and bytes served against the budget. No title, no content.
  - `show_one_thread_says_why`: for `--thread`, one of exactly: `served`, `withheld: deleted`, `withheld: outside the days`, `withheld: does not fit the size`.
  - `recompute_reports_changes_and_drift` for one organisation and for all; a failure in one organisation is reported and the rest still run, ending in the existing `CliError::RecountIncomplete` style.
  - `an_unknown_org_or_user_is_an_error`
  - A parse test beside the one at `cli.rs:1315`.

- [ ] **Step 2: Run** → fail.

- [ ] **Step 3: Implement** in the style of `run_usage` (:219). The "why" is derived by calling `b4hub_core::window::served` on the user's rows and classifying a thread that is not in the result.

- [ ] **Step 4: Run** → pass. fmt, clippy clean.

- [ ] **Step 5: Commit.** `git commit -m "Add operator commands for the recent window"`

---

### Task 8: The Mac answers `thread.history`

**Files:**
- Modify: `Sources/WorkspaceProtocol/Relay.swift` (beside `TurnLookup`, :53), `Sources/WorkspaceProtocol/Commands.swift` (`Method`, :91, :141)
- Modify: `Sources/WorkspaceStorage/WorkspaceDatabase.swift` (beside `displayItems(threadId:)`, :787)
- Modify: `Sources/Coordinator/HubSync/RelayExecutor.swift` (switches :95, :195; handler beside `turnLookup`, :221)
- Modify: the local socket's refusal, `Router.swift:147, 209-210, 284`
- Test: `Tests/CoordinatorTests/RelayExecutorTests.swift`, `Tests/CoordinatorTests/HubPullTests.swift`, `Tests/CoordinatorTests/RemoteApplyTests.swift`, the storage test target for the paged read

**Interfaces:**
- Produces, in `WorkspaceProtocol`:
  - `public struct ThreadHistoryPage: Codable, Sendable, Equatable { public var items: [DisplayItem]; public var next: Int? }` — `next` is the `before` to pass for the following, older page; `nil` at the start of the thread.
  - `public enum ThreadHistoryChunk: WorkspaceCommand` with `Params(threadId: String, before: Int?, offset: Int)` and `Result(total: Int, offset: Int, chunk: String)`; `chunk` is base64 of a slice of the page's JSON bytes.
  - `public static let chunkBytes = 131_072` and `public static let pageBytes = 196_608` on `ThreadHistoryChunk`.
- Produces: `public func displayItems(threadId: String, before: Int?, limit: Int) throws -> [DisplayItem]` on `WorkspaceDatabase` — the `limit` items with the greatest `sequence` below `before` (or the newest when `nil`), returned oldest first.

- [ ] **Step 1: Write the failing tests:**

  - Storage: `pagedItemsAreTheNewestBelowBefore` (order, the boundary is exclusive, an empty thread, `before` below the first sequence).
  - `historyReturnsTheNewestPageFirst`: 10 small items; one call with `before: nil, offset: 0` returns a chunk that decodes (base64 → JSON) to all ten, oldest first, `next == nil`.
  - `historyPagesByBytes`: items sized so a page holds three; the first page is the newest three and `next` is the lowest `sequence` in it; following `next` reaches the start with no item twice.
  - `anItemLargerThanAChunkArrivesWhole` (Review Focus 4): one item of 600 KiB; calls at `offset` 0, 131072, … return `total` unchanged each time; the concatenated bytes decode to that item with its payload equal to the database's.
  - `anItemOverTheSyncLimitIsTruncatedAsSyncTruncatesIt`: a 2 MiB payload arrives as `SyncFilter.truncated` would send it.
  - `aPageThatChangesMidReadReportsANewTotal`: after the first chunk, append to the page's last item; the next chunk's `total` differs. (The phone restarts on that; Task 10.)
  - `unchangedRowsGiveIdenticalBytes`: two calls for the same page with nothing changed return the same `total` and the same chunk.
  - `anOffsetPastTheEndIsInvalid` and `anUnknownThreadIsNotFound`.
  - `theLocalSocketRefusesIt`, as it refuses `turn.lookup`.
  - `HubPullTests`: a `PullResponse` and a `SnapshotResponse` carrying `window` entries apply exactly as the same responses without them; `RemoteApplyTests`: nothing is merged for them.

- [ ] **Step 2: Run** `./Scripts/test-swift.sh --filter 'RelayExecutorTests|HubPullTests|RemoteApplyTests'` → fail.

- [ ] **Step 3: Implement the paged read** with one query on `("threadId","sequence")`.

- [ ] **Step 4: Implement the handler.** Build the page: read items newest first below `before`, apply `SyncFilter.truncated` to each payload over `SyncFilter.payloadLimit`, and stop adding once the encoded size passes `pageBytes` (always at least one item). Encode `ThreadHistoryPage` with sorted keys so the same rows give the same bytes. Return bytes `offset ..< min(offset + chunkBytes, total)` as base64 with `total`. Encode the page afresh on every call; there is no cache. Sorted keys make unchanged rows give identical bytes, and a changed row shows as a different `total`, which is the phone's signal to restart. Nothing is logged but the thread id and sizes.

- [ ] **Step 5: Run** the three suites and the storage suite → pass. `swift format lint` clean.

- [ ] **Step 6: Commit.** `git commit -m "Answer thread.history from the Mac's own database"`

---

### Task 9: The phone's mirror follows the window

**Files:**
- Modify: `Sources/WorkspaceSync/Wire.swift` (`PullResponse` :443, `SnapshotResponse` :473), `Sources/WorkspaceSync/HubAPI.swift` (:10, default in the extension at :97), `Sources/WorkspaceSync/HTTPHubAPI.swift`, `Sources/WorkspaceSync/FakeHubAPI.swift`
- Modify: `Sources/WorkspaceMirror/MirrorSchema.swift` (version 15), `MirrorStore.swift` (`threadWithActivity`, :268-306), `MirrorApply.swift`, `MirrorSync.swift` (`syncLoop`, :206), `MirrorAccount.swift`
- Modify: `Tests/WorkspaceMirrorTests/MirrorMigrationTests.swift` (:100, :340, :449: 14 → 15), `MirrorSyncTests.swift` (`ProbedHub` :100 and `PrunedHub` :875 forward the new method)
- Test: `Tests/WorkspaceSyncTests/WireTests.swift`, `HTTPHubAPITests.swift`, `Tests/WorkspaceMirrorTests/MirrorStoreTests.swift`, `MirrorSyncTests.swift`

**Interfaces:**
- Produces, in `WorkspaceSync`:
  - `public struct WindowEntry: Codable, Sendable, Equatable { public var threadId: String; public var served: Bool; public var hasTranscript: Bool }`
  - `PullResponse.window: [WindowEntry]` and `SnapshotResponse.window: [WindowEntry]`, decoded as `[]` when the key is absent.
  - `public struct TranscriptPage: Codable, Sendable { public var changes: [StoredChange]; public var more: Bool }`
  - `func transcript(threadId: String, after: (sequence: Int, id: String)?) async throws -> TranscriptPage` on `HubAPI`, with a throwing default.
- Produces, in `WorkspaceMirror`:
  - table `threadWindow ("threadId" TEXT PRIMARY KEY, "served" INTEGER NOT NULL, "hasTranscript" INTEGER NOT NULL, "fetchOwed" INTEGER NOT NULL DEFAULT 0)`. It is **not** in `syncedTables`.
  - `public enum ThreadHistoryState: String, Codable, Sendable { case local, loading, onMac }`
  - `public func applyWindow(_ entries: [WindowEntry]) throws` , `public func historyState(threadId: String) throws -> ThreadHistoryState`, `func owedTranscripts() throws -> [String]`, `func beginTranscript(threadId: String) throws`, `func finishTranscript(threadId: String) throws` on `MirrorStore`.

- [ ] **Step 1: Write the failing tests:**

  - Wire: a pull and a snapshot with no `window` key decode with `window == []`; with the key they decode the entries; `HTTPHubAPITests`: `transcript` requests `/v1/threads/<id>/transcript` with both query items or neither, and a 403 `transcript_withheld` surfaces as `HubError` with that `code`.
  - `withdrawnRemovesTheTranscriptAndWritesNoOutbox`: a thread with items; `applyWindow([served: false, hasTranscript: true])`; `items(threadId:)` is empty, the outbox is empty, turns and the thread row remain, `historyState == .onMac`.
  - `availableMarksTheFetchOwed`: `historyState == .loading`, `owedTranscripts() == [id]`.
  - `noStateMeansLocal`
  - `aWithheldThreadWithNoTurnsStillHasMessages` (Review Focus 3): a thread with no turns and `hasTranscript: true`, withheld; the list row's `hasMessagesWithoutTurn` is true. With `hasTranscript: false` it is false.
  - `aSnapshotReplacesTheWindow`: stale `threadWindow` rows are gone after `applySnapshot`; the snapshot's entries are present with `fetchOwed == 0`.
  - `migrationFifteenAddsTheTable`, in the style of the version 14 test.
  - Sync: `anAvailableEntryFetchesEveryPage`: `FakeHubAPI` returns a pull with `served: true` and a two-page transcript; after one loop turn the items are in the mirror and nothing is owed.
  - `aFailedFetchStaysOwedAndIsRetried`: the first `transcript` call throws; the entry is still owed; the next turn fetches.
  - `aRefusedFetchClearsTheDebt`: `transcript_withheld` leaves the thread `.onMac` and owes nothing (the hub changed its mind; the next pull says so).
  - `aFetchRacingTheFeedEndsNewest` (Review Focus 2): the transcript page holds an item with payload A; the next pull holds an update of that item to payload B; the mirror ends with B. Then the reverse order of arrival within one turn (pull with B applied, then a fetch returning stale A, then the following pull re-sending B): ends with B.
  - `aWithdrawalDuringAFetchWins`: pages are interrupted by a pull that withdraws the thread; the mirror ends with no items and nothing owed.

- [ ] **Step 2: Run** `./Scripts/test-swift.sh --filter 'WireTests|HTTPHubAPITests|MirrorStoreTests|MirrorSyncTests|MirrorMigrationTests'` → fail.

- [ ] **Step 3: Wire and API.** Add the types; `HTTPHubAPI.transcript` beside `snapshot` (:70) with the same timeout as `pull`; `FakeHubAPI` gains a scripted transcript.

- [ ] **Step 4: Schema 15 and the store.** `applyWindow` runs in one `locked { transaction { } }`: for `served == false`, `DELETE FROM "displayItems" WHERE "threadId" = ?` with a direct statement (not through `record`, so no outbox row) and upsert the row with `fetchOwed = 0`; for `served == true`, upsert with `fetchOwed = 1`. Clear `undecodableRows` for the removed rows as `finish` does. `beginTranscript` deletes the thread's items; `finishTranscript` deletes its `threadWindow` row. `historyState`: no row → `.local`; `served == 0` → `.onMac`; otherwise `.loading`. In `threadWithActivity`, `hasMessagesWithoutTurn` becomes: an item exists, or a `threadWindow` row for the thread has `hasTranscript = 1`. `applySnapshot` empties `threadWindow` and inserts the snapshot's entries.

- [ ] **Step 5: The loop.** In `syncLoop`, after `store.apply` (:228): `store.applyWindow(page.window)`, then `setCursor`. After the pull step of each turn, for each owed thread: `beginTranscript`, fetch pages until `more` is false applying each with `store.apply`, then `finishTranscript`. Before each page, stop if the thread is no longer owed. A thrown error other than `transcript_withheld` leaves it owed and goes through `failed(_:backoff:)`; `transcript_withheld` calls `applyWindow([served: false, hasTranscript: true])`. Publish so an open thread refreshes after a withdrawal and after a completed fetch (`AppliedBatch` has no field for removed items; add what `publish` needs and cover it in `MirrorSyncTests`).

- [ ] **Step 6: Run** the five suites → pass. `swift format lint` clean.

- [ ] **Step 7: Commit.** `git commit -m "Drop and refetch transcripts on the phone as the hub's window moves"`

---

### Task 10: Opening an older thread on the phone

**Files:**
- Modify: `Sources/WorkspaceProtocol/Commands.swift` (`ThreadRead.Result`, :537, custom coding :555; `Method`)
- Modify: `Sources/WorkspaceProtocol/Relay.swift` (the UI-facing command)
- Modify: `Sources/WorkspaceMirror/MirrorTransport.swift` (`handle` :523-538, `read` :628, `relayed` :129, `relayCommand` :749)
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (`ThreadDetail` :66, `loadDetail` :1607, the list label :878-882), `TranscriptView.swift:425-426`, `Sidebar/PopoverContent.swift:124-126`, `SendState.swift` (`RelayCopy`, :105)
- Test: `Tests/WorkspaceMirrorTests/MirrorTransportTests.swift`, `MirrorRelayTests.swift`, `Tests/WorkspaceUITests/MirrorModelTests.swift`

**Interfaces:**
- Consumes: `MirrorStore.historyState`, `ThreadHistoryChunk`, `ThreadHistoryPage`, `MirrorRelay.command(id:method:params:)`.
- Produces:
  - `ThreadRead.Result.history: ThreadHistoryState`, decoded as `.local` when absent.
  - `public enum ThreadHistory: WorkspaceCommand` with `Params(threadId: String, before: Int?)` and `Result = ThreadHistoryPage`; `Method.threadHistory`. The transport answers it by assembling chunks; it is never sent to a Mac in this form.
  - On `WorkspaceModel`: `public enum RemoteHistory: Equatable { case none, loading, loaded(more: Bool), unavailable(String) }` and `public private(set) var remoteHistory: RemoteHistory`; `public func loadOlderHistory() async`.
- Strings, exactly (in `RelayCopy`):
  - `"Loading history from \(name)…"`
  - `"This thread's history is on \(name). It will load when that Mac is online."`
  - `"\(name) needs updating before it can show this thread's history."`
  - `"Loading history…"` (the `.loading` state from Task 9)
  - `name` resolves as `HostNotice.swift:105-106` does.

- [ ] **Step 1: Write the failing tests:**

  - Transport: `readReportsTheHistoryState` for each of the three states; a `.onMac` thread reads successfully with `items == []` (not `not_found`).
  - `historyAssemblesChunks`: a relay double returns a page in three chunks; `thread.history` returns the decoded page.
  - `aTotalThatChangesRestartsThePage` (Review Focus 4): the second chunk reports a different `total`; the transport starts again from `offset: 0` and returns the page; after three restarts it fails with `.relayTimeout`.
  - `historyIsNeverWrittenToTheMirror`: after a successful `thread.history`, `store.items(threadId:)` is still empty.
  - `anOfflineMacSurfacesDeviceOffline` and `anOlderMacSurfacesUnsupported` (Review Focus 5): `.unsupportedCapability` with reason `unknown_method`.
  - Model: `openingAnOlderThreadLoadsFromTheMac`: `remoteHistory` goes `.loading` → `.loaded(more:)` and `detail.items` holds the page; `loadOlderHistory()` prepends the next page.
  - `closingTheThreadDiscardsLoadedHistory`: after selecting another thread and returning, `detail.items` is empty until loaded again.
  - `anOfflineMacShowsWhereTheHistoryIs`: `remoteHistory == .unavailable(<the second string, with the Mac's name>)`.
  - `anOlderMacSaysItNeedsUpdating`: the third string.
  - `anOlderThreadIsNeverCalledEmpty` (Review Focus 3): for `history != .local`, neither the list label, the popover label nor the transcript's empty state is "No messages yet…"; for `.loading` the transcript shows "Loading history…".
  - `aLocalThreadIsUnchanged`: `remoteHistory == .none` and the existing empty state still shows for a thread with no items.
  - `liveEventsStillShowInAnOlderThread`: with history loaded, a `message.completed` event for the watched thread appears after the loaded items.
  - `sendingInAnOlderThreadUsesTheExistingPath`: the composer is enabled under the same presence rules as a local thread.

- [ ] **Step 2: Run** `./Scripts/test-swift.sh --filter 'MirrorTransportTests|MirrorRelayTests|MirrorModelTests'` → fail.

- [ ] **Step 3: Transport.** `read` fills `history` from `store.historyState`. Add `thread.history` to `relayed` with its own handler: loop `ThreadHistoryChunk` from `offset` 0, appending decoded base64 until the bytes received equal `total`; restart on a changed `total` (at most three times); decode `ThreadHistoryPage`. The handler for `thread.read` stays synchronous and never calls the relay.

- [ ] **Step 4: Model.** After `loadDetail` produces a detail whose `history == .onMac`, start loading the newest page; keep loaded items only in the model, merged into `detail.items` ahead of any live overlay items, and reset `remoteHistory` and the loaded items whenever the selected thread changes. Map `.deviceOffline`, `.endpointUnavailable` and `.relayTimeout` to the second string and `.unsupportedCapability` to the third.

- [ ] **Step 5: Views.** In `TranscriptView`, the empty state at :425-426 applies only when `history == .local`; otherwise show the loading line or the `unavailable` text in the same place and style as the existing presence notice. Older pages load when the user scrolls to the top, by `loadOlderHistory()`. The list shows older threads exactly as others (no mark). Apply the label rule at `WorkspaceModel.swift:878-882` and `PopoverContent.swift:124-126`.

- [ ] **Step 6: Run** the three suites, then `./Scripts/test-ios-layout.sh` → pass. `swift format lint` clean.

- [ ] **Step 7: Commit.** `git commit -m "Load an older thread's history from the Mac on the phone"`

---

### Task 11: Documents

**Files:**
- Modify: `Hub/API.md` (Errors :41, `GET /v1/changes` :1272, `GET /v1/snapshot` :1325, Commands :1625 — "outside the nine" becomes ten —, Limits :95; the entitlements text that says the history keys are not enforced)
- Modify: `docs/schema.md` (hub tables :242, the rule for later migrations :305; the mirror's schema 15)
- Modify: `Infra/README.md` (section 14, :837)
- Modify: `docs/milestones.md`
- Create: `docs/decisions/D-NNN-hub-recent-window.md` (number from `Scripts/docs-index.sh --next`)

- [ ] **Step 1: `Hub/API.md`.** Document the `window` field on both responses and that it is absent when empty; the filtering rule; the transcript endpoint with its parameters, page shape and the two errors; `thread.history` with its params, the chunked result, `chunkBytes` and `pageBytes`, and its rate; `transcript_withheld` in the error table.

- [ ] **Step 2: `docs/schema.md`.** `thread_window` and its trigger; that a migration changing `displayItems`, `turns`, `runtimeRequests` or `threads` rows must end by recomputing the affected `thread_window` rows; the mirror's `threadWindow`.

- [ ] **Step 3: Runbook.** Replace the sentence that only `storage.retainedBytes` is enforced. Add: the order (deploy the hub, update the Mac and the iPhone, then set a history entitlement), and that nothing refuses an older build; that an assignment or default takes effect at the next push, the daily pass, or `b4hub window recompute`; `b4hub window show`; that the daily pass and every instance start now also recompute the window under each organisation's push lock (the same cost project 1's runbook already flags for the recount, and covered by the same requirement before defaults are set). Add the live gate from the spec's Verification section as a numbered list, to be recorded in `docs/verification/` when run.

- [ ] **Step 4: Decision record.** One file, in the form of `D-424`: amends D-056 (every thread listed, every served thread readable, without the Mac), amends D-424's sentence on hiding (never deletes or truncates; withholds only transcripts outside the window), notes the M8 goal, records that there is no protocol raise and why, and that this needs revisiting before another person's device is signed in with a history entitlement set.

- [ ] **Step 5: `docs/milestones.md`.** One entry: `implemented`, `fixture-tested`; live gate open.

- [ ] **Step 6: Check.** `Scripts/docs-index.sh --check` → passes. `python3 Scripts/check_docs.py` if AGENTS.md lists it for docs changes.

- [ ] **Step 7: Commit.** `git commit -m "Document the recent window"`

---

## Not in this plan

- The live gate on the test hub and production. It needs the owner and is listed in the runbook by Task 11.
- Setting any default. The placeholders (30 days, 1 GiB) stay unset until measured.
- Project 1's open item, the recount freshness skip. This plan adds a second per-organisation pass to the same loop; the skip should cover both when it is built.
