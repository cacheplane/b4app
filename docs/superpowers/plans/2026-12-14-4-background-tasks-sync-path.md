# Background Tasks Sync Path Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Carry `backgroundTasks` rows and `threads.tasksSeenAt` from the Mac through the hub to the phone, let the phone stop a task through the relay, and notify the phone when a task fails.

**Architecture:** Two pull requests. Phase A is the hub (table, table spec, relay method, notification rule) with the four shared fixtures and every Swift reader of them, and is released to both hubs before any Mac syncs the table. Phase B is the phone's mirror (schema 13), its `thread.read`, its relayed Stop and its `tasksSeenAt` write. The hub never interprets a task beyond its status, end reason, title, exit code and thread; `BANDS`, the badge and the turn rule are not touched.

**Tech Stack:** Rust (`b4hub-core`, `b4hub-db`, `b4hub`; sqlx, PostgreSQL), Swift 6 (`WorkspaceSync`, `WorkspaceMirror`, `WorkspaceProtocol`; SQLite, Swift Testing).

**Spec:** `docs/superpowers/specs/2026-12-14-background-tasks-design.md` (sections "Hub", "Phone mirror", "Commands, sync wire and relay", "Notifications", order steps 2 and 5). Shared names: `docs/superpowers/plans/2026-12-14-background-tasks-interfaces.md`; never rename one.

## Global Constraints

- Phase A merges, is released and is deployed to the test hub and the production hub before the coordinator plan (`2026-12-14-5-background-tasks-coordinator-and-adapters.md`) merges: the hub skips a change for a table it does not know.
- Phase B starts only after the coordinator plan is on main (it consumes its protocol types).
- Never edit an applied hub migration (`0001` to `0024`); `Hub/crates/b4hub-db/tests/migrations_frozen.rs` pins them. The new one is `0025_background_tasks.sql`, or the next free number if main took 0025.
- A file under `Tests/Fixtures/sync/` changes only in a commit that also updates every Rust and Swift reader of it.
- Table name `backgroundTasks`; columns exactly the `BackgroundTask` fields: `id`, `threadId`, `turnId`, `displayItemId`, `parentTaskId`, `runtime`, `kind`, `nativeId`, `stopHandle`, `status`, `endReason`, `title`, `details`, `stopRequestedAt`, `startedAt`, `endedAt`, `updatedAt`. Position in every synced-table list: directly after `displayItems`.
- The table is Mac-only: not phone-writable, not phone-insertable, no clocked column. `threads.tasksSeenAt` is phone-writable and clocked.
- Relay method wire string `backgroundTask.stop`; params `{taskId}` or `{threadId, all: true}`; result `{tasks: [BackgroundTask]}`.
- Notification key `task:<id>`; reasons on the wire `taskFailed` and `taskLost`. A task notifies only for status `failed`, or status `lost` with end reason `vanished` or `runtimeExited`. A notification never changes the badge.
- `BANDS`, `needs_you_count`, `Attention.state(of:)` and the turn notification rule are not edited.
- Timestamps are compared bytewise (`COLLATE "C"` in PostgreSQL, SQLite's default `BINARY`), as everywhere else.
- Before each commit: Rust `cargo fmt --all -- --check` and `cargo clippy --workspace --all-targets --locked -- -D warnings` from `Hub/`; Swift `swift format lint --strict --recursive Sources Tests Apps Package.swift`.
- Hub tests: `cd Hub && source <(./scripts/test-db.sh) && cargo test --workspace --locked` (one run per checkout at a time). Swift: `swift build`, `swift test`.
- Decision numbers are taken when each pull request opens (`Scripts/docs-index.sh --next`); `Scripts/docs-index.sh --check` must pass.
- **Owner decision before Task A4 step 3 (notification body).** The spec's body is "`<title>` failed" with the exit code, and a task's title is its command. D-121 and `b4hub-core/src/push.rs` say a body is a fixed phrase and "never transcript, command, or path text" because the lock screen is public. This plan implements the spec and its decision file amends D-121. If the owner keeps D-121: `task_body` returns `Reason::body()` for every input, and the fixture's expected body becomes `Background task failed`. Nothing else changes.

## Review Focus

1. **Old failures uploaded again.** A Mac's first join, a resync or a re-upload pushes a task that failed yesterday, or a row whose `endedAt` is missing or not a timestamp: no notification, and the rest of the batch applies. (Task A5, `an_old_or_undated_failed_task_does_not_notify`.)
2. **A phone upgraded after tasks were already running.** A schema-12 mirror skipped the rows and moved its cursor past them; the upgraded app must show them, not an empty Background page for a dev server that has run for days. (Task B1, `version13OwesASnapshotThatBringsTheMissedRows`.)
3. **Stop for a task the hub cannot place.** A `taskId` the hub has no live row for (pruned after 24 hours, tombstoned, another user's), with or without a valid `threadId` beside it: `not_found`, never forwarded to a Mac. (Task A3, `a_task_stop_the_hub_cannot_place_is_not_found`.)
4. **A delivered `task:` notification the phone cannot judge.** A phone build without the mirror table, or one that still owes its snapshot, must leave the notification up; today's backstop removes any key with a prefix it does not know. (Task A4, `aTaskKeyIsLeftUpUntilTheMirrorCanJudgeIt`; Task B6, `aTaskKeyStaysWhileTheSnapshotIsOwed`.)
5. **`tasksSeenAt` going backwards.** Two devices, one with a slow clock, or a stale phone edit: an older value never replaces a newer one, so a seen failure never comes back as a marker or keeps its notification. (Task A2, `tasks_seen_at_merges_by_clock`; Task B4, `tasksSeenAtNeverMovesBack`.)

---

# Phase A: the hub (pull request 1)

## File structure

| File | Responsibility in this phase |
|---|---|
| `Hub/crates/b4hub-db/migrations/0025_background_tasks.sql` (create) | the table, `threads."tasksSeenAt"`, the ledger's `kind` check |
| `Hub/crates/b4hub-core/src/change.rs` | `SYNCED_TABLES`, `TABLES` |
| `Hub/crates/b4hub-core/src/writable.rs` | `PHONE_WRITABLE`, `CLOCKED` |
| `Hub/crates/b4hub-core/src/relay.rs` | `RelayMethod::BackgroundTaskStop` |
| `Hub/crates/b4hub-core/src/push.rs` | `Kind::Task`, the task reasons, `task_reason`, `task_body`, the payload's body |
| `Hub/crates/b4hub-db/src/{accounts,changes,relay,push}.rs` | `ORG_TABLES`, thread-child matches, the task's thread lookup, detection and withdrawal |
| `Hub/crates/b4hub/src/relay/{route,link}.rs`, `Hub/crates/b4hub/src/push.rs` | routing, hold, maintenance, the senders' body |
| `Tests/Fixtures/sync/{changes,relay,push,attention}.json` | the contracts |
| `Sources/WorkspaceSync/RelayWire.swift`, `Sources/WorkspaceMirror/{MirrorRelay,MirrorNotifications}.swift`, `Sources/Coordinator/HubSync/RelayExecutor.swift`, `Sources/WorkspaceProtocol/ThreadLink.swift` | the minimum Swift that reads the fixtures and compiles |
| `Hub/API.md`, `AGENTS.md`, `docs/schema.md`, `docs/milestones.md`, `Hub/chart/b4hub/Chart.yaml` | documents and the release |

### Task A1: The table, the thread column and the table lists

**Files:**
- Create: `Hub/crates/b4hub-db/migrations/0025_background_tasks.sql`
- Modify: `Hub/crates/b4hub-core/src/change.rs:29-41` (`SYNCED_TABLES`), `:57-205` (`TABLES`), tests at `:537-580`
- Modify: `Hub/crates/b4hub-core/src/writable.rs:6-48` and its two tests
- Modify: `Hub/crates/b4hub-db/src/accounts.rs:751-774` (`ORG_TABLES`)
- Modify: `Hub/crates/b4hub-db/src/changes.rs:271-353` (`affects_protocol_connection`)
- Test: `Hub/crates/b4hub-db/tests/migrations_frozen.rs` (`PINNED`), `tests/migrate.rs:214-240` (the row-security list), `tests/accounts.rs:933-957` (`ORG_TABLES`), `tests/changes.rs`, `tests/protocol_floor.rs:352-420`

**Interfaces:**
- Consumes: nothing.
- Produces: table `"backgroundTasks"` and column `threads."tasksSeenAt"` on the hub; `table_spec("backgroundTasks")` with `key: "id"`, `parent: Some(("threadId", "threads"))`; `is_phone_writable("threads", "tasksSeenAt")` and `is_clocked("threads", "tasksSeenAt")` true; `notifications_sent.kind` accepts `'task'`.

- [ ] **Step 1: Write the failing core tests** in `change.rs` and `writable.rs`:

```rust
// change.rs
#[test]
fn background_tasks_sync_under_their_thread() {
    let spec = table_spec("backgroundTasks").unwrap();
    assert_eq!(spec.key, "id");
    assert_eq!(spec.parent, Some(("threadId", "threads")));
    assert_eq!(
        spec.columns,
        &["id", "threadId", "turnId", "displayItemId", "parentTaskId", "runtime", "kind",
          "nativeId", "stopHandle", "status", "endReason", "title", "details",
          "stopRequestedAt", "startedAt", "endedAt", "updatedAt"]
    );
    assert_eq!(SYNCED_TABLES.len(), 11);
    assert_eq!(SYNCED_TABLES[6], "backgroundTasks");
    assert!(table_spec("threads").unwrap().columns.contains(&"tasksSeenAt"));
}
```

In `writable.rs`, change `the_phone_may_write_exactly_the_documented_columns` to expect `PHONE_WRITABLE.len() == 18`, add `("threads", "tasksSeenAt")` to its writable list, and add `("backgroundTasks", "status")` and `("backgroundTasks", "stopRequestedAt")` to its not-writable list. `clocked_is_phone_writable_plus_thread_environment` needs no edit.

- [ ] **Step 2: Run them.** `cd Hub && cargo test -p b4hub-core --locked background_tasks_sync the_phone_may_write` . Expected: FAIL (`table_spec` returns `None`; length 17).

- [ ] **Step 3: Write the migration.** Model on `0010_connection_usage.sql`. Exact statements:

```sql
CREATE TABLE "backgroundTasks" (
    "id" text NOT NULL,
    "threadId" text, "turnId" text, "displayItemId" text, "parentTaskId" text,
    "runtime" text, "kind" text, "nativeId" text, "stopHandle" text,
    "status" text, "endReason" text, "title" text, "details" jsonb,
    "stopRequestedAt" text, "startedAt" text, "endedAt" text, "updatedAt" text,
    org_id          uuid NOT NULL REFERENCES orgs (id),
    user_id         uuid NOT NULL REFERENCES users (id),
    device_id       uuid NOT NULL REFERENCES devices (id),
    owner_device_id uuid NOT NULL REFERENCES devices (id),
    deleted_at      timestamptz,
    PRIMARY KEY (org_id, "id")
);
CREATE INDEX "backgroundTasks_by_user" ON "backgroundTasks" (org_id, user_id);
CREATE INDEX "backgroundTasks_by_thread" ON "backgroundTasks" (org_id, user_id, "threadId");
ALTER TABLE "backgroundTasks" ENABLE ROW LEVEL SECURITY;
ALTER TABLE "backgroundTasks" FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON "backgroundTasks"
    USING (org_id = NULLIF(current_setting('b4hub.org_id', true), '')::uuid);
ALTER TABLE "threads" ADD COLUMN "tasksSeenAt" text;
ALTER TABLE notifications_sent DROP CONSTRAINT notifications_sent_kind_check;
ALTER TABLE notifications_sent ADD CONSTRAINT notifications_sent_kind_check
    CHECK (kind IN ('request', 'turn', 'task'));
```

A header comment says what the table is, that only the Mac writes it, and that the ledger now keys a third kind. Add the file's SHA-256 (`shasum -a 256`) to `PINNED` in `migrations_frozen.rs`.

- [ ] **Step 4: Extend the lists.**
  - `change.rs`: both arrays to length 11; the new `TableSpec` after `displayItems`; `"tasksSeenAt"` appended to the `threads` columns. `table_specs_match_the_synced_table_list` needs no edit (key `id`).
  - `writable.rs`: `("threads", "tasksSeenAt")` in `PHONE_WRITABLE` and `CLOCKED`, after `readTurnId`.
  - `accounts.rs`: `ORG_TABLES` to `[&str; 23]`, `"backgroundTasks"` after `"runtimeRequests"`.
  - `changes.rs` `affects_protocol_connection`: `"backgroundTasks"` joins the `"turns" | "displayItems" | "runtimeRequests" | "drafts"` arm and gets a `row_table` arm of its own (`"backgroundTasks" => Some("backgroundTasks")`).
  - Tests' own lists: `tests/accounts.rs` `ORG_TABLES` to 24 entries (sorted position after `auth_handoffs`); `tests/migrate.rs` adds `("backgroundTasks", true, true)` after `auth_handoffs`.

- [ ] **Step 5: Write the database tests** in `tests/changes.rs` (helpers `insert`, `update`, `delete`, `row`, `thread_fixture`, `mac_and_phone` exist there):

```rust
/// A task row as the Mac uploads it.
fn task_row(id: &str, thread: &str) -> Value {
    json!({"id": id, "threadId": thread, "turnId": null, "displayItemId": null,
           "parentTaskId": null, "runtime": "claude", "kind": "terminal",
           "nativeId": format!("native-{id}"), "stopHandle": null, "status": "running",
           "endReason": null, "title": "npm run dev",
           "details": {"v": 1, "command": "npm run dev", "url": null, "exitCode": null},
           "stopRequestedAt": null, "startedAt": "2026-12-14T10:00:00.000Z",
           "endedAt": null, "updatedAt": "2026-12-14T10:00:00.000Z"})
}
```

  - `a_background_task_is_mirrored_under_its_thread`: after the thread fixture, an insert stores `details` as an object and `status` `running`; an update of `status` to `stopping` applies; an insert naming thread `no-such` is recorded and skipped (no row); a delete sets `deleted_at` and keeps the row.
  - `a_phone_may_write_tasks_seen_at_and_nothing_of_a_task`: from the phone, `update(threads, thread-1, tasksSeenAt, "2026-12-14T10:05:00.000Z")` applies; a phone insert, a phone update of `status`, and a phone delete of a `backgroundTasks` row are each rejected `column_not_writable` and the row is unchanged.
  - `tasks_seen_at_merges_by_clock` (Review Focus 5): the phone writes `…10:05…` at wall `t`, then the Mac writes `…10:01…` with a clock at `t - 60_000` (helper `at`): the stored value stays `…10:05…`; a Mac write at `t + 1` replaces it.
  - `a_snapshot_carries_background_tasks_and_tasks_seen_at`: `snapshot::take` holds one `backgroundTasks` insert whose value equals the row (hub columns stripped), placed after every `displayItems` entry, and the thread's value carries `tasksSeenAt` with a `snapshot.clocks` entry for it. A deleted task is absent.
  - `tests/protocol_floor.rs`, `moving_a_protocol_child_to_a_legacy_parent_refuses_the_whole_staged_batch`: add `("backgroundTasks", "owned-task")` to its child list, seeded the way it seeds `owned-item`.

- [ ] **Step 6: Run.** `cd Hub && source <(./scripts/test-db.sh) && cargo test --workspace --locked`. Expected: PASS, including `mirrored_columns_are_the_macs_columns`, `row_level_security_is_forced_on_every_sync_table`, `delete_user_removes_every_tenant_row`, and the frozen-migration test.

- [ ] **Step 7: Commit.**

```bash
git add Hub/crates
git commit -m "feat(hub): the backgroundTasks table and threads.tasksSeenAt"
```

### Task A2: `changes.json` and every reader

**Files:**
- Modify: `Tests/Fixtures/sync/changes.json` (append two entries)
- Modify: `Hub/crates/b4hub-core/src/change.rs:401-448` (`fixture_decodes`)
- Modify: `Hub/crates/b4hub-db/tests/changes.rs`, `Hub/crates/b4hub/tests/changes.rs` (literals that count the fixture)
- Modify: `Tests/WorkspaceSyncTests/WireTests.swift:21-43`
- Modify: `Tests/WorkspaceMirrorTests/{MirrorStoreTests,MirrorSyncTests,MirrorSyncRefreshTests}.swift` and any other Swift test the run names

**Interfaces:**
- Consumes: Task A1's table spec.
- Produces: fixture entries 16 and 17 (0-based indexes 15 and 16), which Task B1 relies on:

```json
{"deviceSeq": 16, "wall": 1761900016000, "table": "backgroundTasks", "rowId": "task-1", "op": "insert",
 "hlc": "019a396cb180-0000-01a194cf-0d12-7418-b3b5-5559dbee2441",
 "value": {"id": "task-1", "threadId": "thread-1", "turnId": "turn-2", "displayItemId": "item-4",
           "parentTaskId": null, "runtime": "claude", "kind": "terminal", "nativeId": "bash-7",
           "stopHandle": null, "status": "running", "endReason": null, "title": "npm run dev",
           "details": {"v": 1, "command": "npm run dev", "cwd": "/Users/blove/repos/b4app",
                       "url": "http://localhost:5173", "exitCode": null, "monitor": false,
                       "backgroundedBy": "model"},
           "stopRequestedAt": null, "startedAt": "2026-10-31T10:00:16.000Z", "endedAt": null,
           "updatedAt": "2026-10-31T10:00:16.000Z"}},
{"deviceSeq": 17, "wall": 1761900017000, "table": "backgroundTasks", "rowId": "task-1", "op": "update",
 "column": "status", "value": "stopping",
 "hlc": "019a396cb568-0000-01a194cf-0d12-7418-b3b5-5559dbee2441"}
```

(Key order inside each entry follows the file's existing entries. The update is `stopping`, not a failure, so pushing the whole fixture never notifies.)

- [ ] **Step 1: Write the failing assertions.**
  - `change.rs` `fixture_decodes`: length 17, seqs `1..=17`, and

```rust
let tasks: Vec<(&str, ChangeOp, Option<&str>)> = changes.iter()
    .filter(|c| c.table == "backgroundTasks")
    .map(|c| (c.row_id.as_str(), c.op, c.column.as_deref())).collect();
assert_eq!(tasks, vec![("task-1", ChangeOp::Insert, None), ("task-1", ChangeOp::Update, Some("status"))]);
assert_eq!(changes[15].value.as_ref().unwrap()["details"]["v"], 1);
```

  - `WireTests.decodesTheSharedFixture`: `changes.count == 17`, `changes[15].table == "backgroundTasks" && changes[15].op == "insert"`, `changes[15].value?["details"]?["url"] == "http://localhost:5173"`, `changes[16].column == "status" && changes[16].value == "stopping"`.

- [ ] **Step 2: Run them.** `cargo test -p b4hub-core --locked fixture` and `swift test --filter WireTests`. Expected: FAIL on the counts.

- [ ] **Step 3: Append the two entries to `changes.json`.**

- [ ] **Step 4: Follow the count through the hub's tests.** Rule: a literal that is the fixture's length or its last sequence goes from 15 to 17, and a sequence a test appends after the fixture moves up by 2. Known places: `b4hub-db/tests/changes.rs` lines 104-105, 174-175, 184, 353-370 (`update(13…16)` become 18 to 21 only if they collide with the fixture: they follow `thread_fixture`, not the whole fixture, so check before editing), 507, 530-535, 551, 579, 620-622, 2239-2266 (the `sizes` indexes: the two new rows sit at 15 and 16 and the old last index moves); `b4hub/tests/changes.rs` lines 204, 216, 250, 255, 283, 294, 315-318, 404-406 (14 becomes 16), 443, 750, 768, 786-791, 853, 857. Run the two files and fix what still fails; do not weaken an assertion to make it pass.

- [ ] **Step 5: Follow it through the Swift tests.** The mirror is still at schema 12 in this phase, so it skips both new changes and counts them. Rule: where a test applies the whole fixture and expects `skipped == 0`, it expects `skipped == 2` with the comment `// backgroundTasks arrives with mirror schema 13 (sync-path plan, Task B1)`; a cursor of 15 after the whole fixture is 17 (16 becomes 18, 17 becomes 19 where a test appends). Known places: `MirrorStoreTests.swift:82`, `:98`, `:278`; `MirrorSyncTests.swift:170`, `:176` (the second batch skips 2), `:218`, `:239`, `:255`, `:260`, `:323`, `:334`, `:923-932`; `MirrorSyncRefreshTests.swift:71`, `:114`, `:133`, `:156`. Add to `MirrorStoreTests`:

```swift
@Test func aTableThisBuildDoesNotKnowIsSkippedAndTheRestApplies() throws {
  let store = try MirrorStore.inMemory()
  let batch = try store.apply(try fixtureAsStored())
  #expect(batch.skipped == 2)
  #expect(try store.thread(id: "thread-1")?.title == "Renamed")
  #expect(try store.viewSettings().quietThreads == .collapsed)
}
```

(Use the accessor the file's other view-settings assertions use if `quietThreads` is typed differently.)

- [ ] **Step 6: Run both suites.** `cd Hub && source <(./scripts/test-db.sh) && cargo test --workspace --locked`; `swift test`. Expected: PASS.

- [ ] **Step 7: Commit.**

```bash
git add Tests/Fixtures/sync/changes.json Hub/crates Tests
git commit -m "test(sync): a background task in the shared change fixture"
```

### Task A3: The relay method `backgroundTask.stop`

**Files:**
- Modify: `Hub/crates/b4hub-core/src/relay.rs:57-91` and tests `:206-232`
- Modify: `Hub/crates/b4hub-db/src/relay.rs` (`impl Admission`, after `request` at `:372`)
- Modify: `Hub/crates/b4hub/src/relay/route.rs:715-800` (`find_target`), `:1081-1086` (`holdable`)
- Modify: `Hub/crates/b4hub/src/relay/link.rs:1085-1097` (`writes`)
- Modify: `Tests/Fixtures/sync/relay.json`
- Modify: `Sources/WorkspaceSync/RelayWire.swift:5-14`, `Sources/WorkspaceMirror/MirrorRelay.swift:48-54`, `Sources/Coordinator/HubSync/RelayExecutor.swift:67-96` and `:171-199`
- Test: `Hub/crates/b4hub/tests/relay.rs`, `Hub/crates/b4hub/tests/relay_support/mod.rs`, `Tests/WorkspaceSyncTests/RelayWireTests.swift`, `Tests/WorkspaceMirrorTests/MirrorRelayTests.swift:310-313`, `Tests/CoordinatorTests/RelayExecutorTests.swift`

**Interfaces:**
- Consumes: Task A1's table.
- Produces:
  - Rust `RelayMethod::BackgroundTaskStop`, serde name and `as_str` `"backgroundTask.stop"`, declared last.
  - Rust `Admission::background_task_thread(&mut self, id: &str) -> Result<Option<String>>`: the `threadId` of the caller's live (`deleted_at IS NULL`) task row, scoped to its org and user.
  - Swift `RelayMethod.backgroundTaskStop = "backgroundTask.stop"`, declared last.
  - Swift `MirrorRelay.wait(for: .backgroundTaskStop) == .seconds(90)`.
  - **Seam for the coordinator plan:** `RelayExecutor.run`'s `.backgroundTaskStop` case throws `WorkspaceError(.unsupportedCapability, "Stopping a background task from another device arrives with background tasks on the Mac.")`. The coordinator plan replaces that one case with the call to `BackgroundTaskService`; `RelayExecutor.execute` already treats the method like `.turnInterrupt` (no idempotency table).
  - Routing: `taskId` (a string) wins: the hub reads the task's thread from its own row and routes to that thread's owner; with no `taskId` it routes by `threadId`; with neither, or a `taskId` it has no live row for, `not_found`.

- [ ] **Step 1: Write the failing wire tests.**
  - `b4hub-core/src/relay.rs`: `relay_fixture_round_trips` expects 23 elements; `methods_use_their_wire_strings` gains `(RelayMethod::BackgroundTaskStop, "backgroundTask.stop")`.
  - `RelayWireTests`: `relayFixtureRoundTrips` expects 23; `methodsAndRolesUseTheirWireStrings` appends `"backgroundTask.stop"`. (`decodesTheShapes` already requires a command frame per case.)
  - `MirrorRelayTests.aCommandWithNoReplyIsNotConfirmedAfterThePhonesWait`: add the argument `(.backgroundTaskStop, 90)`.
  - `RelayExecutorTests`:

```swift
@Test func aRelayedTaskStopSaysItIsNotBuiltYet() async throws {
  // Same rig as expiredCommandRunsNothing.
  let reply = await executor.execute(
    id: "c1", method: .backgroundTaskStop, params: ["taskId": "task-1"], deadline: later, hubNow: now)
  guard case .reply(_, _, let error?) = reply else { Issue.record("not an error"); return }
  #expect(error.errorCode == .unsupportedCapability)
}
```

- [ ] **Step 2: Run them.** Expected: compile failures (no such case) in both languages.

- [ ] **Step 3: Add the case and the fixture frame.** Insert in `relay.json` after the `environment.delete` command frame:

```json
{"type": "command", "id": "6e2b9d70-4c1a-4f83-a2d5-3b7c8e9f0a12", "method": "backgroundTask.stop", "params": {"taskId": "task-1"}}
```

Rust enum and `as_str`; Swift enum; `MirrorRelay.wait(for:)` puts the case with `.turnInterrupt, .requestRespond`; `RelayExecutor.execute` adds it to the plain-reply case list and `run` gets the throwing case above.

- [ ] **Step 4: Write the failing routing tests** in `Hub/crates/b4hub/tests/relay.rs`. First the support: `Hub::seed_background_task(&self, who: &Seeded, owner: Uuid, task_id: &str, thread_id: &str)` in `relay_support/mod.rs`, inserting `("id", "threadId", "status" = 'running')` with the tenant columns as `seed_request` does; `World::new` seeds `task-1` on `thread-1`; `METHODS` becomes six with `BackgroundTaskStop`; `params_for(BackgroundTaskStop)` is `json!({"taskId": "task-1"})`. Then:
  - `each_method_reaches_the_owning_mac_with_a_deadline` covers the new method through `METHODS`.
  - `a_task_stop_routes_by_thread_when_it_names_no_task`: `{"threadId": "thread-1", "all": true}` reaches the Mac with those params unchanged.
  - `a_task_stop_the_hub_cannot_place_is_not_found` (Review Focus 3): each of `{"taskId": "no-such"}`, `{"taskId": "no-such", "threadId": "thread-1"}`, `{}`, `{"taskId": 7}` with no `threadId`, a task whose row has `deleted_at` set, and another user's task id answers `not_found`, and the Mac sees no frame (`expect_quiet`).
  - `a_task_stop_is_held_and_delivered_on_reconnect`: the body of `interrupt_is_held_and_delivered_on_reconnect` with the new method; the reply `{"tasks": []}` reaches the phone and `held` returns to 0.
  - `maintenance_refuses_link_writes_and_keeps_reads`: add `RelayMethod::BackgroundTaskStop` to its refused list (make `environment_params` fall through to `params_for` for it if it does not already).
  - In `route.rs`, a unit test `a_task_stop_is_holdable_and_starts_no_turn`: `holdable(RelayMethod::BackgroundTaskStop)` and `!starts_a_turn(RelayMethod::BackgroundTaskStop)` (add a `#[cfg(test)] mod tests` if the file has none).

- [ ] **Step 5: Run them.** `cargo test -p b4hub --locked --test relay task_stop`. Expected: FAIL (`find_target` does not compile without the arm; then `not_found` for everything).

- [ ] **Step 6: Implement.** `Admission::background_task_thread`; in `find_target` a `RelayMethod::BackgroundTaskStop` arm that resolves the thread id as the Produces block says and then goes through `thread_target` exactly as the `TurnInterrupt` arm does (so eligibility, the pending-thread fallback and the protocol requirement are shared); `holdable` and `writes` gain the method, and `writes`' comment says a task stop is refused in maintenance by the spec's rule although `turn.interrupt` is not. No change in `limits.rs`: the method counts against the device's 60 a minute and not against the user's start limit.

- [ ] **Step 7: Run both suites.** `cd Hub && source <(./scripts/test-db.sh) && cargo test --workspace --locked`; `swift build && swift test --filter "RelayWireTests|MirrorRelayTests|RelayExecutorTests"`. Expected: PASS.

- [ ] **Step 8: Commit.**

```bash
git add Hub/crates Tests/Fixtures/sync/relay.json Sources Tests
git commit -m "feat(relay): backgroundTask.stop is routed, held and fenced like a stop"
```

### Task A4: The notification's rules and payload

**Files:**
- Modify: `Hub/crates/b4hub-core/src/push.rs`
- Modify: `Hub/crates/b4hub-db/src/push.rs:29-42` (`Notification`), `:520-560` (where it is built)
- Modify: `Hub/crates/b4hub/src/push.rs:171-181`, `:531`; `Hub/crates/b4hub/tests/push.rs:754`, `:928`
- Modify: `Tests/Fixtures/sync/push.json`
- Modify: `Sources/WorkspaceProtocol/ThreadLink.swift:4-9`, `Sources/WorkspaceMirror/MirrorNotifications.swift:16-33`
- Test: `Tests/WorkspaceProtocolTests/ThreadLinkTests.swift`, `Tests/WorkspaceMirrorTests/MirrorNotificationsTests.swift`

**Interfaces:**
- Consumes: nothing from earlier tasks.
- Produces (Rust, `b4hub_core::push`):
  - `Reason::TaskFailed` (`as_str` `"taskFailed"`, `body` `"Background task failed"`) and `Reason::TaskLost` (`"taskLost"`, `"Background task stopped unexpectedly"`).
  - `Kind::Task`, `as_str` `"task"`; `key(Kind::Task, "t")` is `"task:t"`.
  - `pub const TASK_RECENCY_SECS: i64 = 600;`
  - `pub fn task_reason(status: &str, end_reason: Option<&str>, recent: bool) -> Option<Reason>`
  - `pub fn task_body(reason: Reason, task_title: Option<&str>, exit_code: Option<i64>) -> String`
  - `pub fn payload(thread_id: &str, title: &str, body: &str, reason: Reason, key: &str, badge: i64) -> Value` and `spool_payload(thread_id, title, body, reason, key, badge, bundle_id)`: `body` is new, after `title`.
  - `b4hub_db::push::Notification` gains `pub body: String` (in `Debug` too). Request and turn notifications set it to `reason.body()`.
- Produces (Swift): `PushReason.taskFailed = "taskFailed"`, `.taskLost = "taskLost"`; `MirrorStore.stillOutstanding(keys:)` returns every `task:<id>` key it is given (the mirror cannot judge one before Task B6).

- [ ] **Step 1: Write the failing core tests** in `b4hub-core/src/push.rs`:

```rust
#[test]
fn a_task_notifies_only_for_a_failure_it_did_not_ask_for() {
    let r = |s, e| task_reason(s, e, true).map(|r| r.as_str());
    assert_eq!(r("failed", Some("exited")), Some("taskFailed"));
    assert_eq!(r("failed", None), Some("taskFailed"));
    assert_eq!(r("lost", Some("vanished")), Some("taskLost"));
    assert_eq!(r("lost", Some("runtimeExited")), Some("taskLost"));
    for (status, reason) in [("lost", Some("coordinatorRestarted")), ("lost", Some("runtimeStopped")),
        ("lost", Some("unknown")), ("lost", None), ("completed", Some("exited")),
        ("stopped", Some("userStop")), ("stopped", Some("unknown")), ("running", None),
        ("stopping", None), ("paused", None)] {
        assert_eq!(r(status, reason), None, "{status} {reason:?}");
    }
    assert_eq!(task_reason("failed", Some("exited"), false), None);
}

#[test]
fn a_task_body_names_the_task() {
    assert_eq!(task_body(Reason::TaskFailed, Some("npm run dev"), Some(1)), "npm run dev failed (exit 1)");
    assert_eq!(task_body(Reason::TaskFailed, Some(" npm run dev "), None), "npm run dev failed");
    assert_eq!(task_body(Reason::TaskLost, Some("npm run dev"), Some(1)), "npm run dev stopped unexpectedly");
    assert_eq!(task_body(Reason::TaskFailed, Some("  "), None), "Background task failed");
    assert_eq!(task_body(Reason::TaskLost, None, None), "Background task stopped unexpectedly");
    let long = "x".repeat(300);
    assert_eq!(task_body(Reason::TaskFailed, Some(&long), None), format!("{} failed", "x".repeat(100)));
    assert_eq!(task_body(Reason::Replied, Some("npm run dev"), None), "Replied");
}
```

`keys_name_their_kind` gains `Kind::Task` and `"task:task-1"`. `fixture_cases` reads an optional `taskTitle` and `exitCode` per payload case: the body is `task_body(reason, taskTitle, exitCode)` when `taskTitle` is present, else `reason.body()`, and its reason parser gains the two names.

- [ ] **Step 2: Add to `push.json`.** One entry appended to `payloads` and one to `withdrawals`:

```json
{"threadId": "thread-5", "title": "Fix the build", "reason": "taskFailed", "taskTitle": "npm run dev",
 "exitCode": 1, "bundleId": "com.cacheplane.b4app.dev", "key": "task:task-1", "badge": 0,
 "expected": {"aps": {"alert": {"title": "Fix the build", "body": "npm run dev failed (exit 1)"},
                      "sound": "default", "badge": 0, "content-available": 1, "thread-id": "thread-5"},
              "threadId": "thread-5", "reason": "taskFailed", "key": "task:task-1",
              "Simulator Target Bundle": "com.cacheplane.b4app.dev"}}
```

```json
{"keys": ["task:task-1", "turn:turn-9"], "bundleId": "com.cacheplane.b4app.dev",
 "expected": {"aps": {"content-available": 1}, "withdraw": ["task:task-1", "turn:turn-9"],
              "Simulator Target Bundle": "com.cacheplane.b4app.dev"}}
```

- [ ] **Step 3: Write the failing Swift tests.**
  - `ThreadLinkTests.readsTheReasonFromANotification`: `["reason": "taskFailed"]` is `.taskFailed`, `["reason": "taskLost"]` is `.taskLost`. `readsTheKeyFromANotification`: `["key": "task:t-1"]` is `"task:t-1"`. (The two fixture tests then cover the new entries.)
  - `MirrorNotificationsTests` (Review Focus 4):

```swift
@Test func aTaskKeyIsLeftUpUntilTheMirrorCanJudgeIt() throws {
  let store = try MirrorStore.inMemory()
  #expect(try store.stillOutstanding(keys: ["task:task-1", "task:", "other:x"]) == ["task:task-1"])
}
```

- [ ] **Step 4: Run.** `cargo test -p b4hub-core --locked push`; `swift test --filter "ThreadLinkTests|MirrorNotificationsTests"`. Expected: FAIL (unknown names; `reason` nil; empty set).

- [ ] **Step 5: Implement.** `task_body` trims the title, uses `Reason::body()` when it is empty or the reason is not a task reason, and cuts the title to `TITLE_LIMIT` characters. The two senders in `b4hub/src/push.rs` pass `&n.body`. `Notification` construction sites in `b4hub-db/src/push.rs` and `b4hub/tests/push.rs` set `body`. Swift: the two enum cases; `stillOutstanding` gets a third branch for the `task:` prefix that is always outstanding, with a comment naming Task B6. Update the module comment at the top of `b4hub-core/src/push.rs` ("one of four fixed phrases") and `bodies_are_the_four_phrases` stays as it is.

- [ ] **Step 6: Run both suites, then commit.**

```bash
git add Hub/crates Tests/Fixtures/sync/push.json Sources Tests
git commit -m "feat(hub): the payload and rules of a failed-task notification"
```

### Task A5: Detecting and withdrawing task notifications; bands untouched

**Files:**
- Modify: `Hub/crates/b4hub-db/src/push.rs:135-141` (`kind_of_table`), `:258-296` (`decide`), `:303-392` (`withdraw`), `:560-720` (`subjects`, row structs)
- Modify: `Tests/Fixtures/sync/attention.json`
- Modify: `Tests/WorkspaceUITests/AttentionModelTests.swift:378-384` and any other Swift reader the run names
- Test: `Hub/crates/b4hub-db/tests/push.rs`

**Interfaces:**
- Consumes: Task A1's table and ledger check; Task A4's `Kind::Task`, `task_reason`, `task_body`, `TASK_RECENCY_SECS`, `Notification.body`.
- Produces: a push that applies a `backgroundTasks` change may return a `Notification` with `key` `task:<id>`, `title` the thread's title (`alert_title`), `body` from `task_body`, and the badge as it stands; a push that applies `threads.tasksSeenAt`, deletes a task row or deletes a thread may return a `Withdrawal` naming `task:<id>` keys. `attention.json` gains the top-level array `backgroundTasks` and the thread `t-task-running`, which Task B2 reads.

- [ ] **Step 1: Extend `attention.json`.**
  - `threads`: `t-task-running`, same shape as `t-completed-read`, `createdAt` and `updatedAt` `2026-10-31T05:00:00Z`, `readTurnId` `u-tr1`, not pinned, not archived.
  - `turns`: `u-tr1` on it, `terminal`, `acknowledged`, `completed`, `createdAt` `2026-10-31T05:10:00Z`, `updatedAt` `2026-10-31T05:20:00Z`, `openWork` 0.
  - New top-level `backgroundTasks` with one row: `id` `bt-1`, `threadId` `t-task-running`, `turnId` `u-tr1`, `runtime` `claude`, `kind` `terminal`, `nativeId` `native-bt-1`, `status` `running`, `title` `npm run dev`, `details` `{"v": 1, "command": "npm run dev", "url": "http://localhost:5173", "exitCode": null, "monitor": false}`, `startedAt` and `updatedAt` `2026-10-31T05:12:00Z`, every other field `null`.
  - `expected.bands["t-task-running"]` is `"quiet"`; `expected.order` gets `"t-task-running"` appended last (its activity, 05:20, is the oldest of the quiet threads).

- [ ] **Step 2: Write the failing tests** in `Hub/crates/b4hub-db/tests/push.rs`. Helpers beside `turn` and `request`:

```rust
/// An insert of task `id` on `thread-1`, titled `npm run dev`, exit code 1.
fn task(seq: i64, id: &str, status: &str, end_reason: Option<&str>, ended_at: Option<&str>) -> Change
/// One update of a task's column.
fn task_set(seq: i64, id: &str, column: &str, value: Value) -> Change
```

  - `bands_match_the_shared_fixture`: its table loop becomes `["connections", "threads", "turns", "runtimeRequests", "backgroundTasks"]`.
  - `a_failed_task_notifies_each_other_phone`: `with_thread(&w, "Fix the build")`, then `task(3, "task-1", "failed", Some("exited"), Some(&now))`. Each phone gets one notification with `reason == Reason::TaskFailed`, `key == "task:task-1"`, `title == "Fix the build"`, `body == "npm run dev failed (exit 1)"`, `badge == 0`; `ledger` holds `("task", "task-1", "taskFailed")`; `needs_you(&w)` is 0 before and after.
  - `only_an_unasked_failure_notifies`: for each of `(lost, vanished)` and `(lost, runtimeExited)` one `TaskLost` notification with body `npm run dev stopped unexpectedly`; for `(lost, coordinatorRestarted)`, `(lost, runtimeStopped)`, `(completed, exited)`, `(stopped, userStop)`, `(running, None)` none and an empty ledger. Use a fresh task id per case.
  - `a_task_that_fails_in_a_later_batch_notifies_once`: insert `running` (nothing), then `status` `failed`, `endReason` `exited`, `endedAt` now in one batch (one notification per phone), then the same batch again and a later `updatedAt` change (nothing).
  - `an_old_or_undated_failed_task_does_not_notify` (Review Focus 1): `endedAt` one hour ago, `endedAt` null, and `endedAt` `"yesterday"` each notify nobody and leave the ledger empty; a `request` in the same batch as the malformed one still notifies.
  - `a_failed_task_in_a_deleted_thread_does_not_notify`: `userDeletedAt` set first.
  - `seeing_the_tasks_withdraws_the_notification_once`: after a notified failure ended at `E`, a phone's push of `threads.tasksSeenAt = E` returns a withdrawal of `["task:task-1"]` to both phones (the reader included, as in `withdrawal_reaches_the_reader_too`); the same value again, and a later one, return none.
  - `a_seen_time_before_the_failure_keeps_the_notification`: `tasksSeenAt` one second before `E`: no withdrawal, `withdrawn_in_ledger` empty.
  - `a_failure_the_owner_has_already_seen_is_silent`: `tasksSeenAt` later than `E` is stored first, then the failed row arrives: no notification and no withdrawal (the ledger row is written and withdrawn in that push).
  - `deleting_a_task_withdraws_its_notification` and `deleting_the_thread_withdraws_a_task_notification` (the second by `userDeletedAt`).
  - `a_running_or_failed_task_never_moves_a_band`: a thread whose only turn is completed and read is `quiet`; after a `running` task it is `quiet`; after the task fails it is `quiet` and `needs_you` is 0; a second thread that is `unread` stays `unread` with a running task; a thread with no turns and a running task is `quiet`.

- [ ] **Step 3: Run them.** `cd Hub && source <(./scripts/test-db.sh) && cargo test -p b4hub-db --locked --test push task`. Expected: FAIL (no notification; the fixture's unknown table is skipped and the band test still passes, which is the point of it).

- [ ] **Step 4: Implement in `b4hub-db/src/push.rs`.**
  - `kind_of_table`: `"backgroundTasks" => Some(Kind::Task)`.
  - `subjects`, `Kind::Task`: read the live row with its thread: `status`, `endReason`, `threadId`, the row's `title`, the exit code (`details->'exitCode'` only when `jsonb_typeof` is `number`), the thread's `title` and deleted flag, `recent` (the `endedAt` guarded by the same `~ '^\d{4}-\d{2}-\d{2}T'` test as a turn's `updatedAt`, within `TASK_RECENCY_SECS`), and `seen` (`t."tasksSeenAt" >= b."endedAt"`, both `COLLATE "C"`). No subject when the thread is missing or deleted. Otherwise `task_reason(status, end_reason, recent)` decides. `Subject` gains `body: String`; `detect` copies it into the `Notification`. A subject that is `seen` is still returned: the withdrawal below ends it in the same push, which is how an already-read reply is silenced.
  - `withdraw`: two more statements. (1) Touched tasks whose row is gone or has `deleted_at`: every outstanding ledger row of kind `task` with that `row_id`. (2) For the threads in `threads` and the threads of the touched tasks: every outstanding ledger row of kind `task` whose task has `endedAt` and whose thread's `tasksSeenAt` is at or after it. The thread-deleted statement already covers every kind. The kind mapping at the end gains `"task" => Kind::Task`.
  - The module comment's list of what is withdrawn gains the task rule.

- [ ] **Step 5: Run the hub suite, then the Swift readers.** `cargo test --workspace --locked`; `swift test --filter "AttentionTests|ActivityQueryTests|MirrorActivityTests|AttentionModelTests"`. Expected Swift failure: `AttentionModelTests.ordersByStateThenPinThenActivity`, whose literal list needs `"t-task-running"` appended last. Fix it and any other reader the run names by adding the thread, never by dropping an assertion. (The Swift readers decode named keys, so the new top-level array is ignored until Task B2.)

- [ ] **Step 6: Commit.**

```bash
git add Hub/crates Tests/Fixtures/sync/attention.json Tests
git commit -m "feat(hub): a failed background task notifies and is withdrawn once seen"
```

### Task A6: Documents, decision and release

**Files:**
- Modify: `Hub/API.md` (`### Limits`/command table at `:1519-1560`, "When the hub notifies" `:956-997`, "Push payload" `:999-1046`, `### Change` types `:1276-1347`, "Maintenance mode" `:1740-1778`)
- Modify: `AGENTS.md:37`, `docs/schema.md` (the hub table at `:247`), `docs/milestones.md`
- Modify: `Hub/chart/b4hub/Chart.yaml` (`version: 0.6.3` to `0.6.4`)
- Create: `docs/decisions/D-NNN-background-tasks-sync-through-the-hub.md`

**Interfaces:**
- Consumes: Tasks A1 to A5.
- Produces: the wire reference the coordinator and mirror work reads.

- [ ] **Step 1: `Hub/API.md`.** State, in the existing sections' style: the `backgroundTasks` table (columns, Mac-only, parent `threadId`, migration 0025) and `threads.tasksSeenAt` (phone-writable, clocked); the command table's ninth row (`backgroundTask.stop`, routed by `params.taskId` through the hub's own `backgroundTasks` row, else `params.threadId`, to the owner of the thread) and "outside the eight" becoming nine; held like `turn.interrupt`; refused in maintenance; the notification rule (what notifies, the 10 minute window on `endedAt`, once per task id), the two reasons, the body's three forms and the title limit, `key` `task:<id>`, the three withdrawals, and that a task changes no band and no badge.
- [ ] **Step 2: `AGENTS.md:37`.** "runs the five relayed methods through `SessionService`" becomes "runs the relayed methods (`RelayMethod`)". Add to the Notifications paragraph: a third key, `task:<id>`, for a background task that failed (`b4hub-core/src/push.rs` `task_reason`, withdrawn when the thread's `tasksSeenAt` reaches the task's `endedAt`).
- [ ] **Step 3: `docs/schema.md`** hub table: a `backgroundTasks` row and `tasksSeenAt` on the `threads` row, both citing `0025`. `docs/milestones.md`: the background tasks line reads hub implemented and fixture-tested, Mac and phone not started.
- [ ] **Step 4: The decision file.** Take the number with `Scripts/docs-index.sh --next` when the pull request opens. It records: the hub mirrors `backgroundTasks` as an eleventh synced table and never reads it for a band or the badge; `backgroundTask.stop` is routed by the hub's own row; a task notification's body names the task (amends D-121, unless the owner kept D-121: then say the body is fixed); the ledger's third kind; that `writable.rs` lists `threads.tasksSeenAt` before Swift's `SyncColumns` does, until the coordinator pull request lands. Run `Scripts/docs-index.sh --check`.
- [ ] **Step 5: Bump the chart** to `0.6.4` (every release publishes a chart version not yet published; Infra runbook 12).
- [ ] **Step 6: Commit and open the pull request.**

```bash
git add Hub/API.md AGENTS.md docs Hub/chart/b4hub/Chart.yaml
git commit -m "docs: background tasks on the hub's wire, and the chart for the next release"
```

- [ ] **Step 7: Release and deploy (after merge; needs the owner).** The merge to main builds the image and deploys the test hub. Check `https://hub.test.b4.run/readyz` says `"migrations":"current"`. Publish the next `hub-v*` minor release from that commit (`hub-v0.7.0` when `hub-v0.6.x` is the highest tag on origin); the owner approves the `production` Environment; check `https://hub.b4.run/readyz`. Write `docs/verification/YYYY-MM-DD-hub-vX-Y-Z-on-production.md` in the form of `2026-12-13-hub-v0-6-0-on-production.md` (before, release, after, not checked), stating "migrated: 25 applied, 0 pending". The coordinator plan's pull request does not merge before this record exists.

---

# Phase B: the phone's mirror and the phone's Stop (pull request 2)

## Consumes from the coordinator plan

From `docs/superpowers/plans/2026-12-14-5-background-tasks-coordinator-and-adapters.md`, exactly as the interfaces sheet gives them:

- `public struct BackgroundTask: Codable, Sendable, Equatable, Identifiable` (`Sources/WorkspaceProtocol/BackgroundTask.swift`) with `id`, `threadId`, `turnId?`, `displayItemId?`, `parentTaskId?`, `runtime`, `kind`, `nativeId`, `stopHandle?`, `status`, `endReason?`, `title`, `details: JSONValue`, `stopRequestedAt?`, `startedAt`, `endedAt?`, `updatedAt`, and `state`, `isOpen`, `isFailure`; every field decodes leniently.
- `ThreadActivity.runningTasks: Int` and `failedTasks: Int` (lenient, default 0).
- `ConversationThread.tasksSeenAt: String?`.
- `ThreadRead.Result.backgroundTasks: [BackgroundTask]` (lenient, default `[]`).
- `Method.backgroundTaskStop = "backgroundTask.stop"` and `enum BackgroundTaskStop: WorkspaceCommand` with `Params { taskId: String?; threadId: String?; all: Bool? }` and `Result { tasks: [BackgroundTask] }`.
- `ThreadUpdate.Params.tasksSeenAt: String?`.
- `EventKind.backgroundTaskChanged` (payload `backgroundTask`) and `.backgroundTaskRemoved` (payload `id`, `threadId`).
- The Mac's `RelayExecutor.run` case for `.backgroundTaskStop` (the seam Task A3 left).

Needed but not on the interfaces sheet; Task B0 checks it: `SyncColumns.phoneWritable["threads"]` contains `"tasksSeenAt"` (the mirror's clocks and the hub's acceptance both read it). It can only change with the Mac's migration, because `OrganisationSchemaTests` holds `SyncColumns.clocked` equal to the Mac's trigger function.

## File structure

| File | Responsibility in this phase |
|---|---|
| `Sources/WorkspaceMirror/MirrorSchema.swift` | version 13, `syncedTables`, `jsonColumns` |
| `Sources/WorkspaceMirror/MirrorApply.swift` | `parentColumns`, the touched sets |
| `Sources/WorkspaceMirror/MirrorStore.swift` | `AppliedBatch`, `decodes`, `threadWithActivity`, `snapshotOwed` |
| `Sources/WorkspaceMirror/MirrorBackgroundTasks.swift` (create) | the two task reads |
| `Sources/WorkspaceMirror/MirrorWrites.swift` | `tasksSeenAt` |
| `Sources/WorkspaceMirror/MirrorTransport.swift` | `thread.read`, events, the relayed Stop and its overlay |
| `Sources/WorkspaceMirror/MirrorNotifications.swift` | `task:` keys |
| `Sources/WorkspaceMirror/MirrorAccount.swift:554-564` | start from a snapshot when one is owed |

### Task B0: Preconditions

- [ ] **Step 1: Check the consumed names exist.** `grep -n "struct BackgroundTask" Sources/WorkspaceProtocol/BackgroundTask.swift`; `grep -n "runningTasks\|failedTasks" Sources/WorkspaceProtocol/Attention.swift`; `grep -n "tasksSeenAt" Sources/WorkspaceProtocol/{Domain,Commands,HybridClock}.swift`; `grep -n "backgroundTaskStop\|backgroundTaskChanged\|backgroundTaskRemoved" Sources/WorkspaceProtocol/{Commands,Events}.swift`; `grep -n "backgroundTaskStop" Sources/Coordinator/HubSync/RelayExecutor.swift` shows a call into the service, not the Task A3 throw. Any miss: stop, this phase is early.
- [ ] **Step 2: Check Phase A is deployed.** `curl -fsS https://hub.b4.run/readyz` and the verification record from Task A6 step 7 exists.

### Task B1: Mirror schema 13 and applying task rows

**Files:**
- Modify: `Sources/WorkspaceMirror/MirrorSchema.swift:44-84` and a new `version13`
- Modify: `Sources/WorkspaceMirror/MirrorApply.swift:24-56` (`applySnapshot`), `:76-78`, `:113-125`
- Modify: `Sources/WorkspaceMirror/MirrorStore.swift:56-82` (`AppliedBatch`), `:563-576` (`decodes`), the "Sync state" section at `:453`
- Modify: `Sources/WorkspaceMirror/MirrorAccount.swift:554-564`
- Test: `Tests/WorkspaceMirrorTests/{MirrorMigrationTests,MirrorStoreTests,MirrorSyncTests}.swift`

**Interfaces:**
- Consumes: `BackgroundTask`, `ConversationThread.tasksSeenAt`; Task A2's fixture entries.
- Produces:
  - `MirrorSchema.version == 13`; table `backgroundTasks` (`details` in `jsonColumns`); `threads.tasksSeenAt`; `syncState.snapshotOwed`.
  - `AppliedBatch.touchedTaskIds: Set<String>` (rows written) and `AppliedBatch.removedTasks: [RemovedTask]` with `public struct RemovedTask: Sendable, Equatable { public var id: String; public var threadId: String }`; both default empty in `init`.
  - `MirrorStore.snapshotOwed: Bool { get }`: true for a file upgraded from a schema before 13 that had pulled anything, until `applySnapshot` succeeds.

- [ ] **Step 1: Write the failing tests.**
  - `MirrorMigrationTests.version13AddsBackgroundTasksAndTasksSeenAt`: a version-12 file built as `version11AddsOpenWorkAndOriginToTurns` builds its version-10 one (migrations 2 to 12, `user_version = 12`) opens; `try store.thread(id: "thread-1")?.tasksSeenAt == nil`; applying Task A2's insert (`fixtureAsStored()[15]`) is `.skipped == 0` and the stored row decodes with `details["url"] == "http://localhost:5173"`.
  - `MirrorMigrationTests.version13OwesASnapshotThatBringsTheMissedRows` (Review Focus 2): the same file with `syncState.cursor = 87`; after open `store.snapshotOwed == true`; reopening keeps it true; `applySnapshot` of a snapshot holding the connection, the thread and `task-1` makes `snapshotOwed == false`, persists that across a reopen, and the task row is stored.
  - `MirrorMigrationTests.aNewFileOwesNoSnapshot`: `MirrorStore.inMemory().snapshotOwed == false`.
  - `MirrorStoreTests`: return the three `skipped == 2` expectations Task A2 left (and `MirrorSyncTests.swift:176`) to `0`, delete their comments, and replace `aTableThisBuildDoesNotKnowIsSkippedAndTheRestApplies` with

```swift
@Test func taskRowsApplyOneByOneAndTouchTheirThread() throws {
  let store = try MirrorStore.inMemory()
  let fixture = try fixtureAsStored()
  _ = try store.apply(Array(fixture.prefix(15)))
  let inserted = try store.apply([fixture[15]])
  #expect(inserted.skipped == 0 && inserted.undecodableRows == 0)
  #expect(inserted.touchedTaskIds == ["task-1"] && inserted.touchedThreadIds == ["thread-1"])
  let updated = try store.apply([fixture[16]])
  #expect(updated.touchedTaskIds == ["task-1"] && updated.touchedThreadIds == ["thread-1"])
  let removed = try store.apply([change("backgroundTasks", "task-1", "delete")])
  #expect(removed.removedTasks == [.init(id: "task-1", threadId: "thread-1")])
  #expect(removed.touchedTaskIds.isEmpty && removed.touchedThreadIds == ["thread-1"])
  // A task whose thread is not here is skipped, as an orphan item is.
  var orphan = try #require(fixture[15].value?.objectValue)
  orphan["id"] = "task-2"
  orphan["threadId"] = "missing"
  #expect(try store.apply([change("backgroundTasks", "task-2", "insert", value: .object(orphan))]).skipped == 1)
}
```

- [ ] **Step 2: Run them.** `swift test --filter "MirrorMigrationTests|MirrorStoreTests"`. Expected: FAIL (no table, no members).

- [ ] **Step 3: Add `version13`.** Exact statements:

```sql
CREATE TABLE "backgroundTasks" (
  "id" TEXT PRIMARY KEY,
  "threadId" TEXT NOT NULL REFERENCES "threads" ("id") ON DELETE CASCADE,
  "turnId" TEXT, "displayItemId" TEXT, "parentTaskId" TEXT,
  "runtime" TEXT, "kind" TEXT, "nativeId" TEXT, "stopHandle" TEXT,
  "status" TEXT, "endReason" TEXT, "title" TEXT, "details" TEXT,
  "stopRequestedAt" TEXT, "startedAt" TEXT, "endedAt" TEXT, "updatedAt" TEXT
) STRICT;
CREATE INDEX "backgroundTasksByThread" ON "backgroundTasks" ("threadId", "startedAt");
ALTER TABLE "threads" ADD COLUMN "tasksSeenAt" TEXT;
ALTER TABLE "syncState" ADD COLUMN "snapshotOwed" INTEGER NOT NULL DEFAULT 0;
UPDATE "syncState" SET "snapshotOwed" = 1 WHERE "cursor" > 0;
```

`turnId` and `displayItemId` carry no foreign key (a task is never refused because its step has not arrived). Its doc comment says why the snapshot is owed. Register `(13, version13)`; `syncedTables` gets `("backgroundTasks", "id")` after `displayItems`; `jsonColumns["backgroundTasks"] = ["details"]`. Extend the type's header comment with a "Version 13" paragraph.

- [ ] **Step 4: Apply and bookkeeping.** `parentColumns["backgroundTasks"] = "threadId"`. In the touched switch: `"backgroundTasks"` adds its parents to `touchedThreadIds`, and its row id to `touchedTaskIds` on insert and update or a `RemovedTask` (with the parent read before the delete, which the existing `parents` lookup already does) on delete. `decodes` gets `case "backgroundTasks": decode(BackgroundTask.self, …)`. `snapshotOwed` reads the column; `applySnapshot` sets it to 0 in its transaction. `MirrorAccount.startSync` passes `startFromSnapshot: fromSnapshot || store.snapshotOwed`.

- [ ] **Step 5: Run.** `swift test --filter "WorkspaceMirrorTests"`. Expected: PASS (`MirrorGlance` opens read-only at the current version, so its tests cover the bump).

- [ ] **Step 6: Commit.**

```bash
git add Sources/WorkspaceMirror Tests/WorkspaceMirrorTests
git commit -m "feat(mirror): schema 13 holds background tasks and tasksSeenAt"
```

### Task B2: Reading tasks and the thread's two counts

**Files:**
- Create: `Sources/WorkspaceMirror/MirrorBackgroundTasks.swift`
- Modify: `Sources/WorkspaceMirror/MirrorStore.swift:232-257` (`threadWithActivity`)
- Test: `Tests/WorkspaceMirrorTests/MirrorActivityTests.swift`

**Interfaces:**
- Consumes: Task B1's table; `BackgroundTask`; `ThreadActivity.runningTasks`, `failedTasks`; `attention.json`'s `backgroundTasks` (Task A5).
- Produces:
  - `public func backgroundTasks(threadId: String, endedSince: String) throws -> [BackgroundTask]` on `MirrorStore`: the thread's rows with no `endedAt`, and those whose `endedAt >= endedSince`; ordered by `startedAt`, then `id`.
  - `public func backgroundTask(id: String) throws -> BackgroundTask?`.
  - `thread.activity.runningTasks`: rows with status `running` or `stopping`. `failedTasks`: rows with status `failed`, or `lost` with `endReason` `vanished` or `runtimeExited`, whose `endedAt` is after the thread's `tasksSeenAt` (or the thread has none). These must equal the Mac's `threadWithActivity` in `WorkspaceDatabase`; if that query landed a different rule for a null `endedAt`, copy it and say so in the commit.

- [ ] **Step 1: Write the failing tests** in `MirrorActivityTests`. `AttentionFixture` gains `var backgroundTasks: [JSONValue]` and its `inserts` list ends with `("backgroundTasks", backgroundTasks)`. `activityMatchesTheFixtureValueForValue`'s expected `ThreadActivity` takes `runningTasks` from the fixture's rows of that thread with status `running` or `stopping`. New:

```swift
@Test func tasksAreCountedAndNeverChangeAState() throws {
  let store = try AttentionFixture.load().store()
  func thread() throws -> ConversationThread { try #require(try store.thread(id: "t-task-running")) }
  #expect(try thread().activity?.runningTasks == 1 && thread().activity?.failedTasks == 0)
  #expect(Attention.state(of: try thread()) == .quiet)
  _ = try store.apply([
    change("backgroundTasks", "bt-1", "update", column: "status", value: "failed"),
    change("backgroundTasks", "bt-1", "update", column: "endReason", value: "exited"),
    change("backgroundTasks", "bt-1", "update", column: "endedAt", value: "2026-10-31T06:00:00Z"),
  ])
  #expect(try thread().activity?.runningTasks == 0 && thread().activity?.failedTasks == 1)
  #expect(Attention.state(of: try thread()) == .quiet)
  _ = try store.apply([
    change("threads", "t-task-running", "update", column: "tasksSeenAt", value: "2026-10-31T06:00:00Z")
  ])
  #expect(try thread().activity?.failedTasks == 0)
  _ = try store.apply([
    change("backgroundTasks", "bt-1", "update", column: "status", value: "lost"),
    change("backgroundTasks", "bt-1", "update", column: "endReason", value: "coordinatorRestarted"),
    change("threads", "t-task-running", "update", column: "tasksSeenAt", value: .null),
  ])
  #expect(try thread().activity?.failedTasks == 0)
  _ = try store.apply([change("backgroundTasks", "bt-1", "update", column: "endReason", value: "vanished")])
  #expect(try thread().activity?.failedTasks == 1)
}

@Test func tasksAreReadOpenFirstByStartAndEndedOnlyIfRecent() throws {
  // Three rows on t-task-running: bt-1 running; bt-2 ended 2026-10-31T06:00:00Z; bt-3 ended 2026-10-30T05:00:00Z.
  let rows = try store.backgroundTasks(threadId: "t-task-running", endedSince: "2026-10-30T06:00:00Z")
  #expect(rows.map(\.id) == ["bt-1", "bt-2"])
  #expect(try store.backgroundTask(id: "bt-3")?.endedAt == "2026-10-30T05:00:00Z")
  #expect(try store.backgroundTasks(threadId: "t-working", endedSince: "").isEmpty)
}
```

- [ ] **Step 2: Run.** `swift test --filter MirrorActivityTests`. Expected: FAIL.
- [ ] **Step 3: Implement** the two reads through `all`/`one` with table `"backgroundTasks"`, and the two `json_object` entries in `threadWithActivity` as scalar subqueries on `"backgroundTasks"`. Update the constant's doc comment.
- [ ] **Step 4: Run** `swift test --filter "MirrorActivityTests|MirrorGlanceTests|MirrorNotificationsTests"`. Expected: PASS (`needsYouCountMatchesFixture` is unchanged: the new thread is quiet).
- [ ] **Step 5: Commit.**

```bash
git add Sources/WorkspaceMirror Tests/WorkspaceMirrorTests
git commit -m "feat(mirror): a thread's task rows and its running and failed counts"
```

### Task B3: `thread.read` and task events from the mirror

**Files:**
- Modify: `Sources/WorkspaceMirror/MirrorTransport.swift:168-176` (`init`), `:266-340` (`publish`), `:520-553` (`read`)
- Test: `Tests/WorkspaceMirrorTests/MirrorTransportTests.swift`

**Interfaces:**
- Consumes: Task B1's `AppliedBatch` members; Task B2's reads; `ThreadRead.Result.backgroundTasks`; the two event kinds.
- Produces: `MirrorTransport.init(…, wallNow: @escaping @Sendable () -> Date = { Date() })`, appended last. `thread.read` answers `backgroundTasks` from `store.backgroundTasks(threadId:endedSince:)` with `endedSince` 24 hours before `wallNow()` (`Timestamp.string(from:)`). `publish(_:)` emits, after the `thread.updated` events, one `background_task.changed` per id in `touchedTaskIds` that still reads (payload `["backgroundTask": row]`, `threadId` the row's, `connectionId` its thread's) and one `background_task.removed` per `removedTasks` entry (payload `["id", "threadId"]`).

- [ ] **Step 1: Write the failing tests.**
  - `threadReadCarriesOpenAndRecentlyEndedTasks`: `wallNow` fixed at `2026-12-14T12:00:00Z`; tasks on `thread-1`: `task-1` running, `task-a` ended `2026-12-14T11:00:00.000Z`, `task-b` ended `2026-12-13T11:00:00.000Z`. `ThreadRead` returns `backgroundTasks.map(\.id) == ["task-1", "task-a"]`; a `peek` read returns the same.
  - `aSyncedTaskIsAnnouncedAndARemovedOneIsToo`: after `publish(try store.apply([fixture[15]]))` the client's events are `thread.updated` for `thread-1` then `background_task.changed` whose `payload["backgroundTask"]?["id"] == "task-1"`; after publishing a delete they are `thread.updated` then `background_task.removed` with `payload["id"] == "task-1"` and `payload["threadId"] == "thread-1"`.
- [ ] **Step 2: Run.** `swift test --filter MirrorTransportTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** `read(_:overlay:)` builds its result as today and then sets `result.backgroundTasks` (assign the property, so the initializer the coordinator plan landed does not matter), in both the overlay and no-overlay paths.
- [ ] **Step 4: Run, then commit.**

```bash
git add Sources/WorkspaceMirror Tests/WorkspaceMirrorTests
git commit -m "feat(mirror): thread.read and events carry background tasks"
```

### Task B4: Writing `tasksSeenAt` from the phone

**Files:**
- Modify: `Sources/WorkspaceMirror/MirrorWrites.swift:26-63` (`updateThread`)
- Modify: `Sources/WorkspaceMirror/MirrorTransport.swift:476-489` (`.threadUpdate`)
- Test: `Tests/WorkspaceMirrorTests/MirrorWritesTests.swift`, `MirrorTransportTests.swift`

**Interfaces:**
- Consumes: `ThreadUpdate.Params.tasksSeenAt`; `SyncColumns` listing `threads.tasksSeenAt`; Task B2's counts.
- Produces: `MirrorStore.updateThread(id:title:pinned:archived:model:permission:tasksSeenAt:)`, the new parameter `tasksSeenAt: String? = nil` last. It writes and queues one `threads.tasksSeenAt` update only when the value is after the stored one (bytewise) or none is stored.

- [ ] **Step 1: Write the failing tests** in `MirrorWritesTests`:

```swift
@Test func tasksSeenAtIsWrittenQueuedAndClearsTheFailedCount() throws {
  // thread-1 with task-1 failed (endReason exited) at 2026-12-14T10:00:00.000Z.
  #expect(try store.thread(id: "thread-1")?.activity?.failedTasks == 1)
  let seen = try store.updateThread(
    id: "thread-1", title: nil, pinned: nil, archived: nil, tasksSeenAt: "2026-12-14T10:05:00.000Z")
  #expect(seen?.tasksSeenAt == "2026-12-14T10:05:00.000Z" && seen?.activity?.failedTasks == 0)
  let queued = try store.outbox(limit: 10)
  #expect(queued.map(\.column) == ["tasksSeenAt"] && queued.first?.value == "2026-12-14T10:05:00.000Z")
}

@Test func tasksSeenAtNeverMovesBack() throws {   // Review Focus 5
  _ = try store.updateThread(id: "thread-1", title: nil, pinned: nil, archived: nil, tasksSeenAt: "2026-12-14T10:05:00.000Z")
  let before = store.outboxCount
  let again = try store.updateThread(id: "thread-1", title: nil, pinned: nil, archived: nil, tasksSeenAt: "2026-12-14T10:01:00.000Z")
  #expect(again?.tasksSeenAt == "2026-12-14T10:05:00.000Z" && store.outboxCount == before)
  // A pulled write with an older clock loses to the phone's; one with a newer clock wins.
  let older = try store.apply([change("threads", "thread-1", "update", column: "tasksSeenAt",
    value: "2026-12-14T09:00:00.000Z", hlc: "000000000001-0000-mac-1")])
  #expect(older.touchedThreadIds.isEmpty)
  #expect(try store.thread(id: "thread-1")?.tasksSeenAt == "2026-12-14T10:05:00.000Z")
}
```

and in `MirrorTransportTests`, `threadUpdateSetsTasksSeenAtAndAnnouncesTheThread`: `ThreadUpdate` with only `tasksSeenAt` answers the thread with it set, emits one `thread.updated`, and calls `onLocalWrite`.

- [ ] **Step 2: Run.** Expected: FAIL (no such parameter).
- [ ] **Step 3: Implement.** One more `LocalChange` in `updateThread` under the guard above; the transport passes `params.tasksSeenAt`.
- [ ] **Step 4: Run** `swift test --filter "MirrorWritesTests|MirrorTransportTests"`, then commit.

```bash
git add Sources/WorkspaceMirror Tests/WorkspaceMirrorTests
git commit -m "feat(mirror): the phone records when it saw a thread's tasks"
```

### Task B5: Stop from the phone, and its reply overlaid

**Files:**
- Modify: `Sources/WorkspaceMirror/MirrorTransport.swift:85-105` (`Overlay`), `:123-127` (`relayed`), `:137-159` (`refusal`), `:266-340` (`publish`), `:520-553` (`read`), `:592-634` (`relayCommand`)
- Test: `Tests/WorkspaceMirrorTests/MirrorTransportTests.swift`

**Interfaces:**
- Consumes: `Method.backgroundTaskStop`, `BackgroundTaskStop`, Task A3's `RelayMethod.backgroundTaskStop` and its 90 second wait, Task B3's read and events.
- Produces: `MirrorTransport.relayed[.backgroundTaskStop] == .backgroundTaskStop`. `Overlay.tasks: [String: BackgroundTask]` (by task id): the rows of the Mac's reply, held for a thread that has an overlay (the open thread). A held row replaces the stored one in `thread.read` while its `updatedAt` is after the stored row's, is appended when the mirror has no such row, and is dropped when a published batch brings a row whose `updatedAt` is at or after it, or removes the row. On a successful reply the transport also emits `background_task.changed` for each returned row.

- [ ] **Step 1: Write the failing tests** (rig `relayedMirror()`, with `task-1` running on `thread-1` from the fixture and the thread read first):
  - `stoppingATaskGoesToTheMacAndTheReplyShowsAtOnce`: `client.request(BackgroundTaskStop.self, <params with taskId "task-1">)` puts `.command(id: <any>, method: .backgroundTaskStop, params: ["taskId": "task-1"])` on the socket; the harness replies `{"tasks": [task-1 with status "stopping", stopRequestedAt set, updatedAt "2026-10-31T10:05:00.000Z"]}`; the request returns that row; the next event is `background_task.changed` with status `stopping`; a following `ThreadRead` shows `stopping` although the mirror row says `running`; `thread.activity.runningTasks` is still 1.
  - `theSyncedRowReplacesTheReply`: then publish `status = stopped`, `updatedAt = 2026-10-31T10:05:02.000Z`: `ThreadRead` shows `stopped`; a later older-looking overlay cannot return (read again: `stopped`).
  - `anOlderSyncedRowDoesNotTakeStoppingBack`: publish an update whose row `updatedAt` stays `2026-10-31T10:00:16.000Z` (the `url` column): `ThreadRead` still shows `stopping`.
  - `stopAllSendsTheThreadAndOverlaysEveryRow`: params `threadId: "thread-1", all: true` go out unchanged and two returned rows are both overlaid.
  - `aRefusedStopChangesNothing`: an error reply (`device_offline`) is thrown to the caller with its code, no event, and `ThreadRead` shows `running`.
  - `withoutARelayStoppingATaskIsDoneOnTheMac`: no relay: `unsupportedCapability`, message ending "is done on the Mac.".
- [ ] **Step 2: Run.** `swift test --filter MirrorTransportTests`. Expected: FAIL (the method is refused as unserved).
- [ ] **Step 3: Implement.** The map entry; `refusal(for:)` lists `.backgroundTaskStop` with the chatting methods; in `relayCommand`, after a `.success` for this method, decode `BackgroundTaskStop.Result` and, under the state lock, store each row in the overlay of its thread when one exists and emit the events before answering; the merge in `read`; the drop in `publish` (using Task B1's `touchedTaskIds` and `removedTasks`). `focus` already discards an overlay when the thread is left.
- [ ] **Step 4: Run** `swift test --filter "MirrorTransportTests|MirrorRelayTests"`, then commit.

```bash
git add Sources/WorkspaceMirror Tests/WorkspaceMirrorTests
git commit -m "feat(mirror): the phone stops a background task through the relay"
```

### Task B6: Judging `task:` notifications, and documents

**Files:**
- Modify: `Sources/WorkspaceMirror/MirrorNotifications.swift`
- Modify: `docs/schema.md` (the mirror table at `:292`), `docs/milestones.md`, `AGENTS.md` (the mirror schema sentence in "Layout": "mirror schema 13" for background tasks)
- Create: `docs/decisions/D-NNN-the-phone-mirrors-background-tasks.md`
- Test: `Tests/WorkspaceMirrorTests/MirrorNotificationsTests.swift`

**Interfaces:**
- Consumes: Task B1's table and `snapshotOwed`.
- Produces: `stillOutstanding(keys:)` judges `task:<id>` as the hub does: outstanding when the row exists, is a failure (status `failed`, or `lost` with `vanished` or `runtimeExited`), its thread is not deleted, and the thread's `tasksSeenAt` is nil or before the row's `endedAt`; every `task:` key is outstanding while `snapshotOwed`.

- [ ] **Step 1: Write the failing tests** (replacing Task A4's `aTaskKeyIsLeftUpUntilTheMirrorCanJudgeIt`):
  - `aTaskNotificationFollowsTheRowAndTheSeenTime`: failed row ended at `E`, nothing seen: outstanding; `tasksSeenAt == E`: not; `tasksSeenAt` one second before `E`: outstanding; row deleted: not; thread `userDeletedAt` set: not; status `lost` with `coordinatorRestarted`: not; unknown id: not; `"task:"`: not.
  - `aTaskKeyStaysWhileTheSnapshotIsOwed` (Review Focus 4): a version-12 file with a cursor, opened by this build: `stillOutstanding(keys: ["task:unknown"]) == ["task:unknown"]`; after `applySnapshot` of a snapshot without that task it is empty.
- [ ] **Step 2: Run.** `swift test --filter MirrorNotificationsTests`. Expected: FAIL.
- [ ] **Step 3: Implement** a `taskIsOutstanding(_:)` beside `turnIsOutstanding`, one query joining the task to its thread; update the doc comment's list.
- [ ] **Step 4: Documents.** `docs/schema.md` mirror table: `backgroundTasks` (13) and `threads.tasksSeenAt`, `syncState.snapshotOwed`. `docs/milestones.md`: the phone's mirror and Stop implemented and fixture-tested; live check outstanding. The decision file (number from `Scripts/docs-index.sh --next` at pull-request time) records: mirror schema 13 owes a snapshot after an upgrade; a Stop's reply is overlaid until the row syncs; `tasksSeenAt` only moves forward on the phone; the mirror emits the coordinator's two task events. `Scripts/docs-index.sh --check`.
- [ ] **Step 5: Full verification.** `swift build && swift test`; `swift format lint --strict --recursive Sources Tests Apps Package.swift`; `./Scripts/generate-project.sh && xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'` (the app links `MirrorAccount` and the widget opens the mirror read-only). Expected: all pass.
- [ ] **Step 6: Commit and open the pull request.**

```bash
git add Sources/WorkspaceMirror Tests/WorkspaceMirrorTests docs AGENTS.md
git commit -m "feat(mirror): task notifications are judged from the mirror; schema 13 documented"
```

- [ ] **Step 7: Live check (after merge; needs the owner's Mac and iPhone).** On the `beta` flavour: start `python3 -m http.server` in the background from a Claude thread on the Mac; on the phone the thread's `thread.read` lists it; Stop from the phone (through the UI when plan 7 has landed, else `agent-workspace` cannot reach the relay, so this waits for plan 7) ends it on the Mac within a few seconds; kill the process by hand and confirm one notification arrives and leaves when the Background view is opened on the Mac. Record it as `docs/verification/YYYY-MM-DD-background-tasks-on-the-phone.md`.

---

## Self-Review

**Spec coverage (this plan's share).**

| Spec requirement | Task |
|---|---|
| Hub migration, table, `tasksSeenAt`, row security | A1 |
| `SYNCED_TABLES` / `TABLES` to 11; `writable.rs`; `ORG_TABLES`; thread-child matches | A1 |
| Snapshot carries the table | A1 (test; `snapshot.rs` iterates `SYNCED_TABLES`, no code change) |
| `changes.json` +2, both suites | A2 |
| `RelayMethod` in Rust and Swift; routed by task row or thread; holdable; refused in maintenance; 90 s on the phone; `relay.json` +1 | A3 |
| `Kind::Task`, key `task:<id>`, what notifies, text, badge unchanged; `push.json` +2 | A4, A5 |
| Withdrawal on seen, row deleted, thread deleted; ledger | A5 (ledger check in A1) |
| `BANDS` untouched; `attention.json` +1 thread, band `quiet` | A5 |
| `Hub/API.md`; AGENTS.md's relayed-method count | A6 |
| Released and deployed before the Mac syncs | A6 step 7, Global Constraints |
| Mirror schema 13, `syncedTables`, `jsonColumns`, `parentColumns`, touched switch, `decodes` | B1 |
| `threadWithActivity` counts; rows apply one by one | B1, B2 |
| `thread.read` on the phone serves `backgroundTasks` (open, and ended within 24 h) | B3 |
| `tasksSeenAt` written from the phone | B4 |
| `MirrorTransport.relayed`; reply overlaid until sync | B5 |
| `MirrorNotifications.stillOutstanding` for `task:` | A4 (hold), B6 (judge) |
| `MirrorGlance` and the widget do not read tasks | no task; B1's version bump is covered by their existing tests |

Not in this plan, by the split: the Mac's table, `SyncColumns`, `RemoteApply`, `RelayExecutor`'s real case (coordinator plan); opening a task notification on the Background page and every view (UI plans).

**Gaps found against the code and closed here.** The ledger's `kind` check allowed only `request` and `turn` (A1). `PushReason` had to learn the two reasons or the Swift payload test fails (A4). The phone's backstop removed any key with an unknown prefix (A4). A schema-12 phone loses rows it skipped (B1). `RelayExecutor` switches exhaustively in two places (A3).

**Type consistency.** `Notification.body`, `payload(…, body, …)`, `task_reason`, `task_body`, `Kind::Task`, `Admission::background_task_thread`, `AppliedBatch.touchedTaskIds` / `removedTasks`, `MirrorStore.backgroundTasks(threadId:endedSince:)`, `backgroundTask(id:)`, `snapshotOwed`, `updateThread(…tasksSeenAt:)`, `Overlay.tasks` and `wallNow` are each defined in one task's Produces block and used under the same name later.

**Proportion.** The spec gives this path about 80 lines; the plan is longer because the fixtures have eleven readers and each needed naming. Code blocks are fixture entries, SQL the spec pins column by column, and test assertions; no function body is written out.
