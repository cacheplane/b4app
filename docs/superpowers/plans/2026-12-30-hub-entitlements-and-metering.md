# Hub Entitlements and Metering Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The hub resolves each account's assigned entitlements, counts each user's stored bytes as they are written, and refuses new history from a Mac whose account is at its retention ceiling.

**Architecture:** One migration adds an assignments table, a per-user usage table, and a row trigger on the eleven synced tables that moves the usage row inside the writing transaction. Resolution (user assignment, organisation assignment, hub default, the key's fallback) lives in `b4hub-core` as a pure function and in `b4hub-db` as the queries that feed it. The push path checks the ceiling twice: cheaply before the body is read, and authoritatively under the organisation lock.

**Tech Stack:** Rust (axum, sqlx, clap) in `Hub/`, PostgreSQL 17, Swift for the Mac coordinator.

**Spec:** `docs/superpowers/specs/2026-12-30-hub-entitlements-and-metering-design.md`

## Global Constraints

- Run every command from the repository root unless a step says `Hub/`. Hub tests: `cd Hub && source <(./scripts/test-db.sh) && cargo test --workspace --locked`; one `cargo test` per checkout at a time. Also `cargo fmt --all -- --check` and `cargo clippy --workspace --all-targets --locked -- -D warnings` from `Hub/`.
- The hub never deletes, truncates or hides a stored synced row to enforce a limit (D-089 stands).
- No cloud-only code path. With no defaults and no assignments, behaviour is identical to today.
- No new step at sign-in. Nothing is written at sign-up.
- The word is "assignment", never "grant" (the preview worker already has grants).
- Entitlement keys, exactly: `history.servedDays`, `history.servedBytes`, `storage.retainedBytes`. All three fall back to unlimited. Only `storage.retainedBytes` is enforced here.
- `hub_settings` key, exactly: `default_entitlements`. The serving role reads it and never writes it.
- Both new tables are tenant tables: `ENABLE` and `FORCE ROW LEVEL SECURITY` with the standard `tenant_isolation` policy, `org_id ... REFERENCES orgs (id) ON DELETE CASCADE`, and listed in `ORG_TABLES`.
- Applied migrations never change. The new file is `0027_entitlements.sql` and gets its pin in `tests/migrations_frozen.rs`.
- The ceiling refusal is HTTP 403 with code `storage_ceiling`. It must not be a 5xx: the load balancer's 5xx alarm would fire on a retrying Mac.
- The retry hint is one hour: `Retry-After: 3600` and `retryAfterMs: 3600000`.
- `GET /v1/me` changes are additive; no protocol bump.
- Secrets, tokens and row content never appear in command output or logs.
- Take the decision number with `Scripts/docs-index.sh --next` when opening the pull request, not before.
- Import specifiers, formatting and test layout follow the crate or Swift target being edited.

## Review Focus

1. **A Mac build that does not know `storage_ceiling` retries every 30 s and 250 ms after each write.** The hub must answer before reading the body and log once an hour. Pinned in Task 5 (`early_refusal_does_not_read_the_body`, `ceiling_refusals_log_once_an_hour`).
2. **A task still on the previous release deletes an organisation during a rolling deploy.** It must succeed with assignment and usage rows present. Pinned in Task 1 (`previous_release_org_delete_still_succeeds`).
3. **A streaming reply rewrites one row hundreds of times.** Usage must end at the final row's size, not the sum of the writes. Pinned in Task 3 (`repeated_updates_count_the_final_size_once`).
4. **A stored default or assignment names a key this build does not know, or a default holds a non-number.** Resolution ignores the unknown key with a warning and treats a malformed default as a database error, never as unlimited. Pinned in Task 2 (`unknown_stored_key_is_ignored`, `malformed_default_is_an_error`).
5. **An assignment expires between the early check and the locked check, or mid-session.** The locked check is the one that decides; an expired assignment falls through to the next source. Pinned in Task 2 (`expired_assignment_falls_through`) and Task 4 (`locked_check_decides`).

---

## File Structure

| File | Responsibility |
| --- | --- |
| `Hub/crates/b4hub-db/migrations/0027_entitlements.sql` (create) | Tables, size function, metering trigger, backfill |
| `Hub/crates/b4hub-core/src/entitlements.rs` (create) | Keys, fallbacks, `Allowance`, pure resolution |
| `Hub/crates/b4hub-db/src/entitlements.rs` (create) | Assignments CRUD, defaults read and write, effective values |
| `Hub/crates/b4hub-db/src/usage.rs` (create) | Usage read, recount, largest users |
| `Hub/crates/b4hub-db/src/changes.rs` (modify) | Locked ceiling check in `push_for_protocol` |
| `Hub/crates/b4hub-db/src/accounts.rs` (modify) | `ORG_TABLES` |
| `Hub/crates/b4hub-db/src/lib.rs` (modify) | Modules, `Error::StorageCeiling` |
| `Hub/crates/b4hub/src/error.rs` (modify) | `ApiError::storage_ceiling` and the mapping |
| `Hub/crates/b4hub/src/routes/changes.rs` (modify) | Early check extractor, hourly log limit |
| `Hub/crates/b4hub/src/routes/me.rs` (modify) | `entitlements` and `usage` in `GET /v1/me` |
| `Hub/crates/b4hub/src/serve.rs` (modify) | Recount in `prune_loop`, `CeilingLog` in `AppState` |
| `Hub/crates/b4hub/src/cli.rs` (modify) | `entitlements` and `usage` commands |
| `Sources/WorkspaceSync/Wire.swift` (modify) | `MeResponse` fields, `HubError.storageCeiling` |
| `Sources/Coordinator/HubSync/HubSync.swift` (modify) | Hold pushes on `storage_ceiling` |
| `Hub/API.md`, `docs/schema.md`, `Infra/README.md`, `docs/milestones.md`, `docs/decisions/D-NNN-*.md` (modify/create) | Documentation |

---

### Task 1: Migration, tables and deletion

**Files:**
- Create: `Hub/crates/b4hub-db/migrations/0027_entitlements.sql`
- Modify: `Hub/crates/b4hub-db/src/accounts.rs` (`ORG_TABLES`, around line 751)
- Modify: `Hub/crates/b4hub-db/tests/migrations_frozen.rs` (`PINNED`)
- Test: `Hub/crates/b4hub-db/tests/entitlements.rs` (create), `Hub/crates/b4hub-db/tests/rls.rs`, `Hub/crates/b4hub-db/tests/accounts.rs`

**Interfaces:**
- Produces, as SQL other tasks rely on:
  - `entitlement_assignments (id uuid PK DEFAULT gen_random_uuid(), org_id uuid NOT NULL REFERENCES orgs (id) ON DELETE CASCADE, user_id uuid REFERENCES users (id) ON DELETE CASCADE, key text NOT NULL, value bigint CHECK (value >= 0), expires_at timestamptz, note text, created_at timestamptz NOT NULL DEFAULT now(), UNIQUE NULLS NOT DISTINCT (org_id, user_id, key))`. `user_id IS NULL` means the organisation is the subject. `value IS NULL` means unlimited.
  - `user_usage (org_id uuid NOT NULL REFERENCES orgs (id) ON DELETE CASCADE, user_id uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE, stored_bytes bigint NOT NULL DEFAULT 0, recounted_at timestamptz, PRIMARY KEY (org_id, user_id))`.
  - `b4hub_row_bytes(jsonb) RETURNS bigint`, `IMMUTABLE`: `octet_length($1::text)`. Callers pass `to_jsonb(row)`. This is the one definition of "bytes stored".
  - `b4hub_meter_row()` trigger function and one `AFTER INSERT OR UPDATE ... FOR EACH ROW` trigger named `meter_row` on each of the eleven tables in `SYNCED_TABLES` (`b4hub-core/src/change.rs:29`).

- [ ] **Step 1: Write the failing tests** in `Hub/crates/b4hub-db/tests/entitlements.rs`

```rust
mod common;
use common::{enrolled, migrated};
use sqlx::PgPool;

#[sqlx::test(migrations = false)]
async fn new_tables_are_tenant_tables(pool: PgPool) {
    let _ = migrated(&pool).await;
    for table in ["entitlement_assignments", "user_usage"] {
        let (enabled, forced): (bool, bool) = sqlx::query_as(
            "SELECT relrowsecurity, relforcerowsecurity FROM pg_class WHERE relname = $1",
        )
        .bind(table)
        .fetch_one(&pool)
        .await
        .unwrap();
        assert!(enabled && forced, "{table} must be forced row-secured");
    }
}

#[sqlx::test(migrations = false)]
async fn write_with_no_tenant_neither_fails_nor_counts(pool: PgPool) {
    // As the owner with FORCE lifted on "threads" only, exactly as a later data migration would.
    let (admin, app) = migrated(&pool).await;
    let device = enrolled(&admin, &app, "ada").await;
    common::push_fixture(&app, &device).await;
    let before = common::stored_bytes(&app, &device).await;
    common::owner_touches_a_thread_without_tenant(&admin, &device).await; // UPDATE "threads" SET "title" = 'x'
    assert_eq!(common::stored_bytes(&app, &device).await, before);
}

#[sqlx::test(migrations = false)]
async fn backfill_matches_the_size_function(pool: PgPool) {
    // Migrate through 0026, push the fixture, then apply 0027 and compare.
    let (admin, app, device) = common::migrated_through_then_pushed(&pool, 26).await;
    common::migrate_to_latest(&pool).await;
    let actual: i64 = common::sum_row_bytes(&admin, &device).await; // sum of b4hub_row_bytes(to_jsonb(t)) over SYNCED_TABLES
    assert!(actual > 0);
    assert_eq!(common::stored_bytes(&app, &device).await, actual);
}
```

In `tests/accounts.rs`:

```rust
#[sqlx::test(migrations = false)]
async fn previous_release_org_delete_still_succeeds(pool: PgPool) {
    // The 23 tables the previous release knew, then users and orgs, with rows in both new tables.
    let (admin, app) = migrated(&pool).await;
    let device = enrolled(&admin, &app, "ada").await;
    common::push_fixture(&app, &device).await;
    common::assign_user_ceiling(&admin, &device, 1).await;
    common::delete_org_as_previous_release(&app, device.org_id).await.unwrap();
    assert_eq!(common::count_rows_any_tenant(&admin, "user_usage").await, 0);
    assert_eq!(common::count_rows_any_tenant(&admin, "entitlement_assignments").await, 0);
}
```

Add the helpers these name to `tests/common/mod.rs`. `delete_org_as_previous_release` holds the 23 table names copied from `ORG_TABLES` as it is before this task, so it does not follow later edits. In `tests/rls.rs`, add both tables to whatever list the cross-tenant test iterates. `delete_user_removes_every_tenant_row` in `tests/accounts.rs` already lists tables from the catalogue and will fail until Step 4.

- [ ] **Step 2: Run to verify they fail**

Run: `cd Hub && source <(./scripts/test-db.sh) && cargo test -p b4hub-db --locked --test entitlements --test accounts`
Expected: FAIL, relation "user_usage" does not exist.

- [ ] **Step 3: Write `0027_entitlements.sql`**

Header comment in the style of `0025_background_tasks.sql`, then: both tables with policy; `b4hub_row_bytes`; `b4hub_meter_row()`; the eleven triggers; the backfill. The trigger function's body is fixed by the spec:

```sql
CREATE FUNCTION b4hub_meter_row() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    delta bigint;
BEGIN
    -- No tenant set means a migration or an operator statement: uncounted by rule; such a writer
    -- recomputes usage itself, and the daily recount is the backstop.
    IF NULLIF(current_setting('b4hub.org_id', true), '') IS NULL THEN
        RETURN NULL;
    END IF;
    delta := b4hub_row_bytes(to_jsonb(NEW));
    IF TG_OP = 'UPDATE' THEN
        delta := delta - b4hub_row_bytes(to_jsonb(OLD));
    END IF;
    INSERT INTO user_usage (org_id, user_id, stored_bytes) VALUES (NEW.org_id, NEW.user_id, delta)
    ON CONFLICT (org_id, user_id) DO UPDATE SET stored_bytes = user_usage.stored_bytes + EXCLUDED.stored_bytes;
    RETURN NULL;
END $$;
```

Backfill: lift `FORCE` on the eleven synced tables and on `user_usage` (as `0020_user_settings_rows.sql:29-47` does), insert one `user_usage` row per `(org_id, user_id)` from a `UNION ALL` of `sum(b4hub_row_bytes(to_jsonb(t)))` over the eleven tables with `recounted_at = now()`, then restore `FORCE` on all twelve.

- [ ] **Step 4: Add both tables to `ORG_TABLES`** (first two entries, length 25) and pin the migration: `shasum -a 256 Hub/crates/b4hub-db/migrations/0027_entitlements.sql` into `PINNED`.

- [ ] **Step 5: Run to verify they pass**

Run: `cd Hub && cargo test -p b4hub-db --locked`
Expected: PASS, including `delete_user_removes_every_tenant_row`, `rls`, `migrations_frozen` and `migrate`.

- [ ] **Step 6: Commit**

```bash
git add Hub/crates/b4hub-db
git commit -m "Add entitlement assignments, per-user usage and row metering to the hub schema"
```

---

### Task 2: Entitlement keys, assignments and resolution

**Files:**
- Create: `Hub/crates/b4hub-core/src/entitlements.rs`, `Hub/crates/b4hub-db/src/entitlements.rs`
- Modify: `Hub/crates/b4hub-core/src/lib.rs`, `Hub/crates/b4hub-db/src/lib.rs` (module lines)
- Test: unit tests in `b4hub-core/src/entitlements.rs`; `Hub/crates/b4hub-db/tests/entitlements.rs`

**Interfaces:**
- Consumes: Task 1's tables; `Db::tenant_tx`; `hub_settings`.
- Produces, in `b4hub_core::entitlements`:

```rust
pub const HISTORY_SERVED_DAYS: &str = "history.servedDays";
pub const HISTORY_SERVED_BYTES: &str = "history.servedBytes";
pub const STORAGE_RETAINED_BYTES: &str = "storage.retainedBytes";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Allowance { Unlimited, Limit(u64) }

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source { User, Org, Default, Fallback }

pub struct KeySpec { pub key: &'static str, pub fallback: Allowance }
pub const KEYS: [KeySpec; 3]; // all three: fallback Allowance::Unlimited
pub fn spec(key: &str) -> Option<&'static KeySpec>;

/// First present of user, org, default; else the key's fallback.
pub fn resolve(
    spec: &KeySpec,
    user: Option<Allowance>,
    org: Option<Allowance>,
    default: Option<Allowance>,
) -> (Allowance, Source);

impl Allowance {
    pub fn from_stored(value: Option<i64>) -> Allowance; // None => Unlimited
    pub fn to_json(self) -> serde_json::Value;           // Unlimited => null
    pub fn admits(self, used: i64) -> bool;              // used < limit; Unlimited => true
}
```

- Produces, in `b4hub_db::entitlements`:

```rust
pub struct Effective { pub key: &'static str, pub allowance: Allowance, pub source: Source }
pub struct Assignment {
    pub key: String, pub subject_user: Option<Uuid>, pub value: Allowance,
    pub expires_at: Option<String>, pub note: Option<String>,
}

pub async fn effective(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<Vec<Effective>>; // one per KEYS entry, in KEYS order
pub(crate) async fn effective_in(
    tx: &mut Transaction<'_, Postgres>, org_id: Uuid, user_id: Uuid, key: &'static str,
) -> Result<Allowance>;
pub async fn assign(
    db: &Db, org_id: Uuid, user_id: Option<Uuid>, key: &str, value: Allowance,
    expires_in: Option<Duration>, note: Option<&str>,
) -> Result<()>; // upsert on (org_id, user_id, key); unknown key => Error::UnknownEntitlement
pub async fn remove(db: &Db, org_id: Uuid, user_id: Option<Uuid>, key: &str) -> Result<bool>;
pub async fn list(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<Vec<Assignment>>; // the user's and the org's
pub async fn defaults(db: &Db) -> Result<BTreeMap<String, Allowance>>;
pub async fn set_default(db: &Db, key: &str, value: Option<Allowance>) -> Result<()>; // None removes the key; owner role only
```

- `b4hub_db::Error` gains `UnknownEntitlement(String)`.
- Stored default shape: `{"storage.retainedBytes": 26843545600, "history.servedDays": null}`: a non-negative integer, or `null` for unlimited; an absent key means "no default".

- [ ] **Step 1: Write the failing tests**

Core unit tests:

```rust
#[test]
fn most_specific_wins_not_largest() {
    let spec = spec(STORAGE_RETAINED_BYTES).unwrap();
    let (a, s) = resolve(spec, Some(Allowance::Limit(10)), Some(Allowance::Limit(99)), Some(Allowance::Unlimited));
    assert_eq!((a, s), (Allowance::Limit(10), Source::User));
    let (a, s) = resolve(spec, None, Some(Allowance::Limit(99)), Some(Allowance::Limit(5)));
    assert_eq!((a, s), (Allowance::Limit(99), Source::Org));
    let (a, s) = resolve(spec, None, None, Some(Allowance::Limit(5)));
    assert_eq!((a, s), (Allowance::Limit(5), Source::Default));
    assert_eq!(resolve(spec, None, None, None), (Allowance::Unlimited, Source::Fallback));
}

#[test]
fn admits_is_strictly_below_the_limit() {
    assert!(Allowance::Limit(10).admits(9));
    assert!(!Allowance::Limit(10).admits(10));
    assert!(Allowance::Unlimited.admits(i64::MAX));
    assert!(!Allowance::Limit(0).admits(0));
}
```

DB tests in `tests/entitlements.rs`:

```rust
#[sqlx::test(migrations = false)]
async fn nothing_configured_is_unlimited(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let all = entitlements::effective(&app, d.org_id, d.user_id).await.unwrap();
    assert_eq!(all.len(), 3);
    assert!(all.iter().all(|e| e.allowance == Allowance::Unlimited && e.source == Source::Fallback));
}

#[sqlx::test(migrations = false)]
async fn user_over_org_over_default(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let key = STORAGE_RETAINED_BYTES;
    entitlements::set_default(&admin, key, Some(Allowance::Limit(300))).await.unwrap();
    assert_eq!(common::retained(&app, &d).await, (Allowance::Limit(300), Source::Default));
    entitlements::assign(&admin, d.org_id, None, key, Allowance::Limit(200), None, None).await.unwrap();
    assert_eq!(common::retained(&app, &d).await, (Allowance::Limit(200), Source::Org));
    entitlements::assign(&admin, d.org_id, Some(d.user_id), key, Allowance::Limit(100), None, None).await.unwrap();
    assert_eq!(common::retained(&app, &d).await, (Allowance::Limit(100), Source::User));
    assert!(entitlements::remove(&admin, d.org_id, Some(d.user_id), key).await.unwrap());
    assert_eq!(common::retained(&app, &d).await, (Allowance::Limit(200), Source::Org));
}

#[sqlx::test(migrations = false)]
async fn expired_assignment_falls_through(pool: PgPool) {
    // assign with expires_in = Some(Duration::ZERO); effective is the default again.
}

#[sqlx::test(migrations = false)]
async fn assigning_again_replaces(pool: PgPool) {
    // two assigns for one subject and key leave one row holding the second value.
}

#[sqlx::test(migrations = false)]
async fn unknown_stored_key_is_ignored(pool: PgPool) {
    // a default map and an assignment row with key "nope.x": effective still returns exactly KEYS.
}

#[sqlx::test(migrations = false)]
async fn malformed_default_is_an_error(pool: PgPool) {
    // hub_settings default_entitlements = '{"storage.retainedBytes": "big"}' => effective is Err, not unlimited.
}

#[sqlx::test(migrations = false)]
async fn unknown_key_cannot_be_assigned(pool: PgPool) {
    // assign(.., "nope.x", ..) => Err(Error::UnknownEntitlement)
}

#[sqlx::test(migrations = false)]
async fn app_role_cannot_write_defaults(pool: PgPool) {
    // set_default(&app, ..) is an error; defaults(&app) reads.
}

#[sqlx::test(migrations = false)]
async fn another_org_sees_no_assignments(pool: PgPool) {
    // list(&app, other.org_id, other.user_id) is empty after assigning in d's org.
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd Hub && cargo test -p b4hub-core --locked entitlements; cargo test -p b4hub-db --locked --test entitlements`
Expected: FAIL to compile, module `entitlements` not found.

- [ ] **Step 3: Implement `b4hub_core::entitlements`** as in Interfaces.

- [ ] **Step 4: Implement `b4hub_db::entitlements`** as in Interfaces. `effective` and `effective_in` read live assignments with `expires_at IS NULL OR expires_at > now()` inside a tenant transaction, and the default map with the same malformed-value rule as `settings::maintenance` (`settings.rs:43-56`). An unknown stored key is skipped with `tracing::warn!`. `assign` and `remove` run as the caller's `Db` in a `tenant_tx`.

- [ ] **Step 5: Run to verify they pass**

Run: `cd Hub && cargo test -p b4hub-core --locked && cargo test -p b4hub-db --locked --test entitlements`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add Hub/crates/b4hub-core Hub/crates/b4hub-db
git commit -m "Resolve entitlements from user, organisation and hub default assignments"
```

---

### Task 3: Usage read, recount and metering behaviour

**Files:**
- Create: `Hub/crates/b4hub-db/src/usage.rs`
- Modify: `Hub/crates/b4hub-db/src/lib.rs` (module line)
- Test: `Hub/crates/b4hub-db/tests/usage.rs` (create)

**Interfaces:**
- Consumes: Task 1's `user_usage`, `b4hub_row_bytes`; `changes::lock_org`; `SYNCED_TABLES`.
- Produces, in `b4hub_db::usage`:

```rust
pub struct Usage { pub stored_bytes: i64, pub recounted_at: Option<String> } // RFC 3339 UTC; zero and None when no row
pub struct Drift { pub user_id: Uuid, pub recorded: i64, pub actual: i64 }
pub struct Largest { pub org_slug: String, pub user_id: Uuid, pub username: String, pub stored_bytes: i64 }

pub async fn usage(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<Usage>;
pub(crate) async fn stored_bytes_in(tx: &mut Transaction<'_, Postgres>, org_id: Uuid, user_id: Uuid) -> Result<i64>;
/// Recomputes every user of the org from the tables under the org's push lock, writes the true
/// number and recounted_at, and returns only the users whose recorded number was wrong.
pub async fn recount(db: &Db, org_id: Uuid) -> Result<Vec<Drift>>;
/// The hub's largest users, by iterating `orgs::list` and reading each org in its own tenant
/// transaction; sorted descending, truncated to `limit`.
pub async fn largest(db: &Db, limit: usize) -> Result<Vec<Largest>>;
```

- [ ] **Step 1: Write the failing tests** in `tests/usage.rs`

```rust
#[sqlx::test(migrations = false)]
async fn insert_update_delete_and_revive_move_usage_by_the_row_change(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    assert_eq!(usage::usage(&app, d.org_id, d.user_id).await.unwrap().stored_bytes, 0);
    for step in common::lifecycle_batches() { // insert thread, update title, delete, re-insert
        changes::push(&app, &d, &step).await.unwrap();
        let recorded = usage::usage(&app, d.org_id, d.user_id).await.unwrap().stored_bytes;
        assert_eq!(recorded, common::sum_row_bytes(&admin, &d).await);
    }
}

#[sqlx::test(migrations = false)]
async fn repeated_updates_count_the_final_size_once(pool: PgPool) {
    // 200 updates of one displayItems payload, growing then shrinking to 10 bytes.
    // usage == sum_row_bytes, and is far below the sum of the 200 payload sizes.
}

#[sqlx::test(migrations = false)]
async fn skipped_lost_and_duplicate_changes_move_nothing(pool: PgPool) {
    // (a) a value the column type refuses (savepoint rollback), (b) another user's row id in a
    // shared org, (c) the same batch pushed twice: usage unchanged by each.
}

#[sqlx::test(migrations = false)]
async fn usage_is_per_user_within_an_org(pool: PgPool) {
    // two users seeded into one org; each push moves only its own row.
}

#[sqlx::test(migrations = false)]
async fn recount_corrects_and_reports_drift(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    changes::push(&app, &d, &common::fixture()).await.unwrap();
    assert!(usage::recount(&app, d.org_id).await.unwrap().is_empty());
    common::set_stored_bytes(&app, &d, 7).await;
    let drift = usage::recount(&app, d.org_id).await.unwrap();
    assert_eq!(drift.len(), 1);
    assert_eq!(drift[0].recorded, 7);
    assert_eq!(drift[0].actual, common::sum_row_bytes(&admin, &d).await);
    assert!(usage::usage(&app, d.org_id, d.user_id).await.unwrap().recounted_at.is_some());
}

#[sqlx::test(migrations = false)]
async fn recount_creates_a_missing_row_and_zeroes_an_empty_user(pool: PgPool) {}

#[sqlx::test(migrations = false)]
async fn largest_orders_across_orgs_and_truncates(pool: PgPool) {}

#[sqlx::test(migrations = false)]
async fn deleting_the_account_removes_usage(pool: PgPool) {}
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd Hub && cargo test -p b4hub-db --locked --test usage`
Expected: FAIL to compile, module `usage` not found.

- [ ] **Step 3: Implement `b4hub_db::usage`** as in Interfaces. `recount` opens `tenant_tx`, takes `lock_org`, computes one `sum(b4hub_row_bytes(to_jsonb(t)))` per user across `SYNCED_TABLES` (table names from the static list only, quoted as `changes.rs` quotes them), upserts, and returns the differences. If any metering test fails, the fault is in Task 1's trigger; fix it in a new migration only if `0027` has shipped, otherwise in place with the pin updated.

- [ ] **Step 4: Run to verify they pass**

Run: `cd Hub && cargo test -p b4hub-db --locked`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Hub/crates/b4hub-db
git commit -m "Read, recount and rank per-user stored bytes"
```

---

### Task 4: The ceiling under the push lock

**Files:**
- Modify: `Hub/crates/b4hub-db/src/changes.rs` (`push_for_protocol`, after `lock_org` at line ~421), `Hub/crates/b4hub-db/src/lib.rs` (`Error`)
- Modify: `Hub/crates/b4hub/src/error.rs`
- Test: `Hub/crates/b4hub-db/tests/changes.rs`, unit test in `b4hub/src/error.rs`

**Interfaces:**
- Consumes: `entitlements::effective_in`, `usage::stored_bytes_in`, `Platform::Macos`, `STORAGE_RETAINED_BYTES`.
- Produces:
  - `b4hub_db::Error::StorageCeiling { stored_bytes: i64, ceiling: u64 }`.
  - `pub async fn b4hub_db::changes::at_ceiling(db: &Db, auth: &AuthedDevice) -> Result<Option<(i64, u64)>>`: `None` for a non-Mac device, an unlimited allowance, or usage below the ceiling. Reads without the org lock.
  - `ApiError::storage_ceiling(stored_bytes: i64, ceiling: u64) -> ApiError`: status 403, code `storage_ceiling`, message `"this account has reached the hub's storage ceiling"`, `extra` holding `storedBytes`, `ceilingBytes`, `retryAfterMs: 3_600_000`, and a `Retry-After: 3600` header set the way `rate_limited_after` sets it (`error.rs:240`). `From<b4hub_db::Error>` maps the new variant to it.

- [ ] **Step 1: Write the failing tests** in `tests/changes.rs`

```rust
#[sqlx::test(migrations = false)]
async fn mac_push_at_the_ceiling_is_refused_whole(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let mac = enrolled_as(&admin, &app, "ada", "macos").await;
    changes::push(&app, &mac, &common::fixture()).await.unwrap();
    let stored = usage::usage(&app, mac.org_id, mac.user_id).await.unwrap().stored_bytes;
    entitlements::assign(&admin, mac.org_id, Some(mac.user_id), STORAGE_RETAINED_BYTES,
        Allowance::Limit(stored as u64), None, None).await.unwrap();
    let feed_before = common::max_hub_seq(&app, &mac).await;
    let error = changes::push(&app, &mac, &common::second_batch()).await.unwrap_err();
    assert!(matches!(error, Error::StorageCeiling { stored_bytes, ceiling }
        if stored_bytes == stored && ceiling == stored as u64));
    assert_eq!(common::max_hub_seq(&app, &mac).await, feed_before); // no feed entry, no sequence
    assert_eq!(usage::usage(&app, mac.org_id, mac.user_id).await.unwrap().stored_bytes, stored);
}

#[sqlx::test(migrations = false)]
async fn phone_push_at_the_ceiling_is_applied(pool: PgPool) {
    // same account, an "ios" device, a title update: Ok, applied.
}

#[sqlx::test(migrations = false)]
async fn push_that_ends_over_the_ceiling_is_applied_and_the_next_refused(pool: PgPool) {
    // ceiling = stored + 1: the next batch lands, the one after is Err(StorageCeiling).
}

#[sqlx::test(migrations = false)]
async fn raising_the_assignment_lets_the_same_batch_through(pool: PgPool) {
    // refused, assign Unlimited, push the identical batch: Ok, and accepted_through covers it.
}

#[sqlx::test(migrations = false)]
async fn locked_check_decides(pool: PgPool) {
    // at_ceiling says Some; the assignment is removed; push succeeds. And the reverse:
    // at_ceiling says None; a ceiling of 0 is assigned; push is Err(StorageCeiling).
}

#[sqlx::test(migrations = false)]
async fn at_ceiling_is_none_for_phones_and_unlimited(pool: PgPool) {}
```

In `error.rs` tests:

```rust
#[tokio::test]
async fn storage_ceiling_is_403_with_a_retry_hint() {
    let response = ApiError::storage_ceiling(10, 10).into_response();
    assert_eq!(response.status(), StatusCode::FORBIDDEN);
    assert_eq!(response.headers()["retry-after"], "3600");
    // body: details.code == "storage_ceiling", storedBytes 10, ceilingBytes 10, retryAfterMs 3600000
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd Hub && cargo test -p b4hub-db --locked --test changes ceiling; cargo test -p b4hub --locked storage_ceiling`
Expected: FAIL to compile, no variant `StorageCeiling`.

- [ ] **Step 3: Implement.** In `push_for_protocol`, immediately after `lock_org` and before the loop: when `auth.platform == Platform::Macos`, read `effective_in(.., STORAGE_RETAINED_BYTES)` and `stored_bytes_in`; if `!allowance.admits(stored)`, return `Err(Error::StorageCeiling { .. })`. The transaction is dropped without a commit, so nothing is recorded. Add `at_ceiling` and the `ApiError` constructor and mapping.

- [ ] **Step 4: Run to verify they pass**

Run: `cd Hub && cargo test -p b4hub-db --locked && cargo test -p b4hub --locked storage_ceiling`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Hub/crates
git commit -m "Refuse a Mac's push when its account is at the retention ceiling"
```

---

### Task 5: Early refusal, `/v1/me`, and the recount in the maintenance loop

**Files:**
- Modify: `Hub/crates/b4hub/src/routes/changes.rs`, `Hub/crates/b4hub/src/routes/me.rs` (`describe`, line ~386), `Hub/crates/b4hub/src/serve.rs` (`AppState`, `prune_loop` line ~365)
- Test: `Hub/crates/b4hub/tests/changes.rs`, `Hub/crates/b4hub/tests/accounts.rs` (or wherever `GET /v1/me` is asserted), `Hub/crates/b4hub/tests/maintenance.rs`

**Interfaces:**
- Consumes: `changes::at_ceiling`, `ApiError::storage_ceiling`, `entitlements::effective`, `usage::usage`, `usage::recount`.
- Produces:
  - `pub struct UnderCeiling;` in `routes/changes.rs`, a `FromRequestParts<AppState>` extractor placed in `push`'s signature after `WritesAllowed` and before `ApiJson`, so it runs before the body is read. It needs the `AuthedDevice`; obtain it the way `WritesAllowed` or `SyncProtocol` obtain request state, or by extracting `AuthedDevice` inside it.
  - `pub struct CeilingLog` in `routes/changes.rs` with `pub fn should_log(&self, user_id: Uuid, now: Instant) -> bool`: true at most once per user per 3600 s; entries older than 3600 s are dropped on each call. Held in `AppState` as `ceiling_log: Arc<CeilingLog>`. Both the early check and the mapped locked-check error log through it at `warn` with `org`, `user`, `device`, `stored_bytes`, `ceiling`.
  - `GET /v1/me` gains `"entitlements": {"history.servedDays": <n|null>, "history.servedBytes": <n|null>, "storage.retainedBytes": <n|null>}` and `"usage": {"storedBytes": <n>, "recountedAt": <string|null>}`.
  - `prune_loop` calls `usage::recount` for each org right after its `prune`, inside the same `select!` shutdown pattern; each `Drift` is logged at `warn` with `org`, `user`, `recorded`, `actual`; a failure is logged at `error` and the loop continues.

- [ ] **Step 1: Write the failing tests** using the `Hub` test harness in `b4hub/tests/common/mod.rs`

```rust
#[sqlx::test(migrations = false)]
async fn early_refusal_does_not_read_the_body(pool: PgPool) {
    // A Mac at its ceiling POSTs /v1/changes with a body that is not JSON.
    // Under the ceiling that body is 400 invalid_request; at the ceiling it is 403 storage_ceiling,
    // which proves the refusal came before the body was parsed.
}

#[sqlx::test(migrations = false)]
async fn ceiling_refusal_carries_the_hint_and_numbers(pool: PgPool) {
    // status 403; header retry-after: 3600; details.code storage_ceiling;
    // details.retryAfterMs 3600000; storedBytes and ceilingBytes equal the account's.
}

#[sqlx::test(migrations = false)]
async fn phone_and_pull_and_snapshot_are_unaffected_at_the_ceiling(pool: PgPool) {
    // iOS POST /v1/changes 200; Mac GET /v1/changes 200; Mac GET /v1/snapshot 200.
}

#[test]
fn ceiling_refusals_log_once_an_hour() {
    let log = CeilingLog::default();
    let (user, t0) = (Uuid::from_u128(1), Instant::now());
    assert!(log.should_log(user, t0));
    assert!(!log.should_log(user, t0 + Duration::from_secs(3599)));
    assert!(log.should_log(user, t0 + Duration::from_secs(3600)));
    assert!(log.should_log(Uuid::from_u128(2), t0)); // another user is independent
}

#[sqlx::test(migrations = false)]
async fn me_reports_entitlements_and_usage(pool: PgPool) {
    // nothing configured: all three entitlements null, usage.storedBytes 0, recountedAt null.
    // after a default of 30 for history.servedDays and a push: 30, and storedBytes > 0.
    // every field GET /v1/me returned before is still present and unchanged.
}

#[sqlx::test(migrations = false)]
async fn maintenance_pass_recounts_and_corrects(pool: PgPool) {
    // set a wrong stored_bytes, run one prune_loop pass (as tests/maintenance.rs drives it),
    // usage equals the tables again and recountedAt is set.
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd Hub && cargo test -p b4hub --locked --test changes --test accounts --test maintenance`
Expected: FAIL, `UnderCeiling` and `CeilingLog` not found.

- [ ] **Step 3: Implement** `UnderCeiling`, `CeilingLog`, the two `describe` fields and the recount call.

- [ ] **Step 4: Run to verify they pass**

Run: `cd Hub && cargo test --workspace --locked && cargo fmt --all -- --check && cargo clippy --workspace --all-targets --locked -- -D warnings`
Expected: PASS, no warnings.

- [ ] **Step 5: Commit**

```bash
git add Hub/crates/b4hub
git commit -m "Refuse at the ceiling before reading the body, report entitlements and usage, recount daily"
```

---

### Task 6: Operator commands

**Files:**
- Modify: `Hub/crates/b4hub/src/cli.rs`
- Test: `cli.rs` unit tests for argument parsing; `Hub/crates/b4hub/tests/entitlements_cli.rs` (create) for behaviour

**Interfaces:**
- Consumes: `entitlements::{effective, assign, remove, list, defaults, set_default}`, `usage::{usage, recount, largest}`, `orgs::{resolve_org, find_user, list}`, `Settings::admin_url`.
- Produces two `Command` variants, both connecting with `DATABASE_ADMIN_URL` like `maintenance_command` (`cli.rs:549`):

```
b4hub entitlements defaults show
b4hub entitlements defaults set   --key <key> --value <n|unlimited>
b4hub entitlements defaults clear --key <key>
b4hub entitlements assign --org <slug> [--user <username>] --key <key> --value <n|unlimited>
                          [--expires-in-days <n>=1..] [--note <text>]
b4hub entitlements remove --org <slug> [--user <username>] --key <key>
b4hub entitlements show   --org <slug> --user <username>
b4hub usage show    --org <slug> --user <username>
b4hub usage top     [--limit <n>=20]
b4hub usage recount [--org <slug>]
```

- Without `--user`, `assign` and `remove` target the organisation. `--key` is validated against `b4hub_core::entitlements::KEYS` by a clap value parser; `--value` parses to `Allowance`. Output is plain lines, one fact per line, as `describe_maintenance` does. `show` prints one line per key as `<key> <value|unlimited> <source>`, the source being `user`, `org`, `default` or `fallback`, followed by the subject's stored assignments with any expiry and note. `recount` prints one line per drift and a count. Byte values print as the integer; no rounding.
- `pub async fn run_entitlements(action: EntitlementsAction, db: &Db) -> Result<String, CliError>` and `pub async fn run_usage(action: UsageAction, db: &Db) -> Result<String, CliError>` return the text the command prints, so tests assert on it without capturing stdout.

- [ ] **Step 1: Write the failing tests**

```rust
// cli.rs unit tests
#[test]
fn entitlement_arguments_are_validated() {
    assert!(Cli::try_parse_from(["b4hub", "entitlements", "assign", "--org", "o", "--key", "nope.x", "--value", "1"]).is_err());
    assert!(Cli::try_parse_from(["b4hub", "entitlements", "assign", "--org", "o", "--key", "storage.retainedBytes", "--value", "-1"]).is_err());
    assert!(Cli::try_parse_from(["b4hub", "entitlements", "assign", "--org", "o", "--key", "storage.retainedBytes", "--value", "unlimited"]).is_ok());
    assert!(Cli::try_parse_from(["b4hub", "entitlements", "assign", "--org", "o", "--key", "storage.retainedBytes", "--value", "1", "--expires-in-days", "0"]).is_err());
    assert!(Cli::try_parse_from(["b4hub", "usage", "top"]).is_ok());
}
```

```rust
// tests/entitlements_cli.rs
#[sqlx::test(migrations = false)]
async fn assign_show_remove_round_trip(pool: PgPool) {
    // defaults set storage.retainedBytes 300; assign --user ada 100;
    // show prints "storage.retainedBytes 100 user" and "history.servedDays unlimited fallback";
    // remove; show prints "storage.retainedBytes 300 default".
}

#[sqlx::test(migrations = false)]
async fn unknown_org_or_user_is_an_error_naming_it(pool: PgPool) {}

#[sqlx::test(migrations = false)]
async fn usage_show_top_and_recount_report(pool: PgPool) {
    // show prints storedBytes equal to usage::usage; top lists ada first of two users;
    // recount prints "0 corrected" on a clean database and names the user after a forced drift.
}
```

- [ ] **Step 2: Run to verify they fail**

Run: `cd Hub && cargo test -p b4hub --locked entitlement; cargo test -p b4hub --locked --test entitlements_cli`
Expected: FAIL to compile.

- [ ] **Step 3: Implement** the two subcommand trees and `run_entitlements` / `run_usage`, wired into `run` (`cli.rs:521`).

- [ ] **Step 4: Run to verify they pass**

Run: `cd Hub && cargo test --workspace --locked && cargo clippy --workspace --all-targets --locked -- -D warnings`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Hub/crates/b4hub
git commit -m "Add hub commands for entitlement assignments, defaults and usage"
```

---

### Task 7: The Mac holds its pushes at the ceiling

**Files:**
- Modify: `Sources/WorkspaceSync/Wire.swift` (`MeResponse` near line 283, `HubError` near line 528)
- Modify: `Sources/Coordinator/HubSync/HubSync.swift` (`nudge` and `backgroundPush` near line 692, the `catch` in `drain` near line 768)
- Test: `Tests/WorkspaceSyncTests` (the file that decodes `MeResponse`), `Tests/CoordinatorTests/HubSyncTests.swift`

**Interfaces:**
- Consumes: the hub's `storage_ceiling` answer (403, `details.retryAfterMs`) and the two `GET /v1/me` objects.
- Produces:
  - `HubError.storageCeiling = "storage_ceiling"` (a `public static let`, beside `unknownCredential`).
  - `MeResponse.entitlements: [String: Int?]?` and `MeResponse.usage: MeResponse.Usage?` (`storedBytes: Int`, `recountedAt: String?`), both decoded with `decodeIfPresent` so an older hub still decodes.
  - In `HubSync`: `private var pushHeldUntil: Date?`. On `storage_ceiling` in `drain`'s `catch`, set it to now plus `retryAfterMs` (3,600,000 when absent) and record this exact `lastError`:
    `"The hub is not accepting more history from this account. Work on this Mac is unaffected, and history not yet at the hub stays on this Mac."`
    `nudge()` and `backgroundPush(reason:)` return early while `pushHeldUntil` is in the future. An explicit `pushNow()` still tries. A successful push clears `pushHeldUntil` and the error, as `record(error: nil, ...)` already does.
  - Pulls and the relay link are untouched.

- [ ] **Step 1: Write the failing tests** using `FakeHubAPI` as `HubSyncTests.swift` already does (see the setup near line 117)

```swift
func testStorageCeilingKeepsTheQueueAndHoldsBackgroundPushes() async throws {
  // fake.pushError = HubError(kind: "request_error", code: "storage_ceiling", message: "x",
  //                           status: 403, retryAfterMs: 3_600_000)
  // write one local change; backgroundPush(reason: "write")
  // XCTAssertEqual(fake.pushCalls, 1)
  // XCTAssertEqual(try database.unsyncedChanges(limit: 10).count, <the same count as before the push>)
  // status().lastError == the exact notice string above
  // a second and third backgroundPush and a nudge leave fake.pushCalls == 1
}

func testAStorageCeilingHoldEndsAfterTheHintAndClearsOnSuccess() async throws {
  // with retryAfterMs: 50; after the wait, fake.pushError = nil; backgroundPush
  // fake.pushCalls == 2; unsyncedChanges is empty; status().lastError == nil
}

func testAnExplicitPushStillTriesDuringAHold() async throws {
  // after a refusal, pushNow() throws the same HubError and fake.pushCalls == 2
}

func testPullsContinueDuringAHold() async throws {
  // a change arriving from the fake's feed during a hold is applied locally
}

func testMeDecodesWithAndWithoutEntitlementsAndUsage() throws {
  // older body: entitlements == nil, usage == nil
  // new body: entitlements["storage.retainedBytes"] == .some(.some(26843545600)),
  //           entitlements["history.servedDays"] == .some(nil), usage?.storedBytes == 1234
}
```

If `FakeHubAPI` has no way to fail a push or count calls, add `pushError` and `pushCalls` to it in the same commit.

- [ ] **Step 2: Run to verify they fail**

Run: `swift test --filter HubSyncTests && swift test --filter WorkspaceSyncTests`
Expected: FAIL, `storageCeiling` and `entitlements` not found.

- [ ] **Step 3: Implement** the `Wire.swift` fields and the `HubSync` hold.

- [ ] **Step 4: Trace log-out.** Read `Sources/Coordinator/Accounts/AccountCommands.swift:461-471` and what it calls: does the unsynced queue survive signing out and back in to the same account? Write the answer, with file and line, into the decision record in Task 8. Change nothing here whichever way it falls; the notice string already says unsent history stays on this Mac.

- [ ] **Step 5: Run to verify they pass**

Run: `swift test --filter HubSyncTests && swift test --filter WorkspaceSyncTests`
Expected: PASS. Then the repository's Swift format lint as CI runs it.

- [ ] **Step 6: Commit**

```bash
git add Sources Tests
git commit -m "Hold the Mac's pushes while the hub reports its storage ceiling"
```

---

### Task 8: Documentation, companion check and the decision record

**Files:**
- Modify: `Hub/API.md`, `docs/schema.md`, `Infra/README.md`, `docs/milestones.md`
- Create: `docs/decisions/D-NNN-hub-entitlements-and-metering.md`

**Interfaces:**
- Consumes: everything above. Produces no code.

- [ ] **Step 1: `Hub/API.md`.** Add `storage_ceiling` to the HTTP error table and to `POST /v1/changes` (403; whole request refused; Mac devices only; `storedBytes`, `ceilingBytes`, `retryAfterMs`; nothing recorded; retry after the hint). Add `entitlements` and `usage` to `GET /v1/me`, with `null` meaning unlimited. State that all three are additive and need no protocol change.

- [ ] **Step 2: `docs/schema.md`.** Document `entitlement_assignments`, `user_usage`, the `default_entitlements` setting, `b4hub_row_bytes`, and the rule that a migration changing synced rows recomputes usage for them.

- [ ] **Step 3: `Infra/README.md`.** Add an operator runbook, numbered after the existing ones: read usage (`usage top`, `usage show`), set defaults on test then production from measured numbers, assign and remove for one account, what a `storage_ceiling` log line means and how to clear it, and `usage recount`. All through `Infra/scripts/admin-shell.sh <env> hub`. State that setting defaults is an operator action recorded in `docs/verification/`, not part of a deploy, and that until defaults are set every account is unlimited.

- [ ] **Step 4: Companion check.** With a database migrated through `0027`:

Run: `psql -X -v ON_ERROR_STOP=1 -f Preview/hub/schema.sql` against it as the owner, then `cargo test --manifest-path Preview/hub/Cargo.toml --locked` following `Preview/hub/README.md`.
Expected: the schema installs and the companion's tests pass. If `Preview/hub/README.md` says "migrations through 0026", change it to say 0026 or later.

- [ ] **Step 5: Decision record.** `Scripts/docs-index.sh --next` for the number. One file in the log's style (read a recent one first): entitlements are assigned, most specific wins, each key has its own fallback; usage is counted on write and recounted daily; the ceiling refuses Mac pushes whole with 403 `storage_ceiling`; D-089 stands; the result of Task 7 Step 4. Update the M8 entry in `docs/milestones.md`.

- [ ] **Step 6: Verify**

Run: `Scripts/docs-index.sh --check` and the repository's documentation checks as CI's lint job runs them.
Expected: PASS.

- [ ] **Step 7: Commit**

```bash
git add Hub/API.md docs Infra/README.md Preview/hub/README.md
git commit -m "Document hub entitlements, usage and the storage ceiling"
```

---

## After the tasks: live gate (not automatable, the owner's approvals apply)

Recorded in `docs/verification/` when run, on the test hub first:

1. After deploy, `usage recount` reports no drift, and `usage show` for a known account equals a fresh recount.
2. Read `usage top` and choose real defaults from it. Do not set the 1 GiB and 25 GiB placeholders unmeasured.
3. Assign a test account a ceiling below its usage: a Mac push is refused with the notice, a phone edit still lands, and removing the assignment drains the Mac's queue.
4. Repeat 1 and 2 on production in a window the owner approves. No defaults are set on production until the owner says so.
