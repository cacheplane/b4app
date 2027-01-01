# Project Entitlements Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the project server's two fixed per-owner limits with hub entitlements, backed by trigger-maintained usage totals the operator can read.

**Architecture:** Two new entitlement keys in `b4hub-core`. Two new tables in the project schema (`b4projects.objects`, `b4projects.usage`) kept by triggers, with a per-organization recount. The project server's admission and usage endpoint read the stored row and the effective limits; the Mac accepts "no limit"; `b4hub accounts show` reports project usage.

**Tech Stack:** Rust (axum, sqlx, Postgres 17), PL/pgSQL, Python (`Preview/hosted`), Swift.

**Spec:** `docs/superpowers/specs/2026-12-31-project-entitlements-design.md`

## Global Constraints

- Branch `blove/hub-project-services`, stacked on PR 532 (`feat/project-library-general-previews`). Never push. Never touch AWS, a hosted database, or any network service.
- Keys and fallbacks, verbatim: `projects.count` → `Limit(32)`; `projects.retainedBytes` → `Limit(134217728)`.
- Refusal stays `409` with code `project_quota` and PR 532's message text.
- Previews, the offer, grants and consent are not changed in any way.
- No new hub migration. Hub migrations are frozen and pinned.
- No upgrade script. Do not edit `Preview/hub/upgrade-usage.sql` or `upgrade-writer.sql`. The test `pilot_upgrade_and_fresh_install_share_cleanup_policy` must still pass: everything in `schema.sql` from `CREATE FUNCTION b4projects.attach_source()` to the end stays byte-identical, so new SQL goes before that line.
- `Preview/hub/schema.sql` is pinned by SHA-256 in `Preview/hosted/window.py`; update the digest in the same commit as any edit.
- `b4hub_app` gets `SELECT` only on the new tables and no `EXECUTE` on `recount_usage()`.
- Secrets never appear in arguments, results or logs.
- Checks, run from the worktree root, one `cargo test` at a time per checkout:
  - Hub: `cd Hub && source <(./scripts/test-db.sh) && cargo test --workspace --locked; ./scripts/test-db.sh --stop`; `cargo fmt --all -- --check`; `cargo clippy --workspace --all-targets --locked -- -D warnings`.
  - Project server: with the same test database environment, `cargo test --locked --manifest-path Preview/hub/Cargo.toml`; fmt and clippy with the same manifest.
  - Preview: the Python and Node commands under "Repeatable local evidence" in `Preview/hosted/INTEGRATION.md`.
  - Swift: `./Scripts/test-swift.sh`; `swift format lint --strict --recursive Sources Tests Apps Package.swift`.
  - Docs: `Scripts/docs-index.sh --check`.
- Commit trailer: `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`.

## Review Focus

- A statement with no tenant set (operator `psql`, a cascade from an account deletion) must still leave totals correct, and must not fail on row-level security when the schema owner is not a superuser.
- An account already over a lowered limit can pause, hand off, and re-save a tree whose objects the project already holds.
- A limit above `i64::MAX`, or `Unlimited`, never refuses and never overflows.
- The same digest twice in one request, and the same digest in two projects, are counted once and twice respectively.
- Two commits to different projects of one owner cannot together exceed a limit.

---

### Task 1: Entitlement keys and a public lookup

**Files:**
- Modify: `Hub/crates/b4hub-core/src/entitlements.rs`
- Modify: `Hub/crates/b4hub-db/src/entitlements.rs`
- Test: existing tests in those crates and any that pin the key list (search for `KEYS`, `history.servedDays`, `storage.retainedBytes` across `Hub/` and `Sources/`, `Tests/`).

**Interfaces:**
- Produces: `b4hub_core::entitlements::PROJECTS_COUNT: &str = "projects.count"`, `PROJECTS_RETAINED_BYTES: &str = "projects.retainedBytes"`; `KEYS: [KeySpec; 5]` with the two new entries last; `pub async fn b4hub_db::entitlements::effective_in(tx: &mut Transaction<'_, Postgres>, org_id: Uuid, user_id: Uuid, key: &'static str) -> Result<Allowance>` (visibility change only).

- [ ] **Step 1:** Add failing tests: `spec("projects.count").unwrap().fallback == Allowance::Limit(32)`, `spec("projects.retainedBytes").unwrap().fallback == Allowance::Limit(134_217_728)`, and a `b4hub-db` test that `effective` returns five entries in `KEYS` order with those fallbacks for a user with no assignments, and that a user assignment of `projects.count` overrides it.
- [ ] **Step 2:** Run them; expect failure.
- [ ] **Step 3:** Add the constants and entries; make `effective_in` `pub`.
- [ ] **Step 4:** Update every test, fixture or doc string that pins three keys or all-unlimited fallbacks (hub CLI output tests, `/v1/me` tests, Swift fixtures if any decode the list strictly).
- [ ] **Step 5:** Run the full Hub checks; expect all pass.
- [ ] **Step 6:** Commit `feat(hub): project entitlement keys`.

### Task 2: Stored project usage in the schema

**Files:**
- Modify: `Preview/hub/schema.sql` (new SQL before `CREATE FUNCTION b4projects.attach_source()`; grants may sit with the new objects)
- Modify: `Preview/hosted/window.py` (digest)
- Modify: `Preview/hub/src/main.rs` (startup check)
- Test: `Preview/hub/tests/registry.rs`; any Python test that pins the digest or lists schema objects

**Interfaces:**
- Produces:
  - `b4projects.objects (org_id uuid, owner_id uuid, project_id uuid, sha256 text, size bigint CHECK (size >= 0), PRIMARY KEY (org_id, owner_id, project_id, sha256), FOREIGN KEY (org_id, owner_id, project_id) REFERENCES b4projects.projects ON DELETE CASCADE)`
  - `b4projects.usage (org_id uuid, owner_id uuid, project_count bigint NOT NULL DEFAULT 0, retained_bytes bigint NOT NULL DEFAULT 0, PRIMARY KEY (org_id, owner_id))`
  - `b4projects.recount_usage() RETURNS bigint` (owners whose totals changed, for the session's tenant; raises when `b4hub.org_id` is unset or empty)
  - Both tables: enabled and forced row-level security with the existing `tenant_isolation` policy text; `GRANT SELECT` to `b4hub_app`.
- Consumes: nothing from Task 1.

**Rules the SQL must satisfy:**
- After insert on `revisions`: for each distinct `sha256` in `NEW.files`, insert into `objects` with its `size`, `ON CONFLICT DO NOTHING`.
- After insert / delete on `objects`: `usage.retained_bytes` plus / minus `size`. After insert / delete on `projects`: `usage.project_count` plus / minus one. Upsert the usage row on increments.
- Trigger functions are `SECURITY DEFINER`, `SET search_path=pg_catalog`, execute revoked from `PUBLIC`.
- Triggers always count, with or without a tenant, and with a non-superuser schema owner under forced row-level security. Do this by setting `b4hub.org_id` to the row's `org_id` with `set_config(..., true)` for the function's own writes and restoring the previous value before returning. Unlike the hub's `b4hub_meter_row`, there is no "uncounted without a tenant" rule here, because nothing schedules a recount.
- `recount_usage()` works only on the session tenant's rows, never alters row-level security, and for each owner takes `pg_advisory_xact_lock(hashtextextended('b4projects:usage:' || org_id || ':' || owner_id, 0))` (the key commits use) before rewriting that owner's `objects` and `usage` rows. It must not double count through the triggers it shares tables with.

- [ ] **Step 1:** In `registry.rs`, add a helper `async fn stored(f: &Test, owner: Uuid) -> (i64, i64)` reading `b4projects.usage` through the admin pool, and a helper `async fn counted(f: &Test, owner: Uuid) -> (i64, i64)` running PR 532's on-demand query (copy the `heads/manifests/objects` CTE from `registry/usage.rs` without the candidate arms). Write failing tests:
  - `stored_usage_matches_the_revisions_it_summarises`: after a commit, a second commit changing one file, a commit back to the first tree, the same payload committed to a second project, and a first pause of a third project, `stored == counted` at each step.
  - `stored_usage_falls_when_projects_or_accounts_go`: delete one project row through the admin pool, then delete the device (cascade); `stored == counted` and ends at `(0, 0)`.
  - `recount_repairs_one_organization_and_refuses_without_a_tenant`: corrupt the usage row; calling `recount_usage()` with no tenant errors; with the tenant set it returns `1`, totals equal `counted`, and a second call returns `0`. A second organization's deliberately corrupted row is untouched by the first organization's recount.
  - `usage_triggers_work_for_an_owner_that_cannot_bypass_row_security`: create a `NOSUPERUSER NOBYPASSRLS` role, reassign ownership of the `b4projects` schema, its tables and functions to it, then repeat a commit, a tenant-less admin insert of a revision, and a recount as that role; totals equal `counted`.
- [ ] **Step 2:** Run `cargo test --locked --manifest-path Preview/hub/Cargo.toml stored_usage recount usage_triggers`; expect failure (relation does not exist).
- [ ] **Step 3:** Write the tables, policies, grants, trigger functions, triggers and `recount_usage()` in `schema.sql`.
- [ ] **Step 4:** Extend the startup query in `main.rs` with `AND to_regclass('b4projects.usage') IS NOT NULL AND to_regclass('b4projects.objects') IS NOT NULL`; keep the error message wording, adjusted only if it names what to apply.
- [ ] **Step 5:** Compute the new SHA-256 of `schema.sql` and replace the digest in `window.py`.
- [ ] **Step 6:** Run the project server tests and the Preview Python and Node suites; expect all pass, including `pilot_upgrade_and_fresh_install_share_cleanup_policy`.
- [ ] **Step 7:** Commit `feat(projects): store per-owner project usage`.

### Task 3: Admission and the usage endpoint read entitlements and stored usage

**Files:**
- Modify: `Preview/hub/src/registry/usage.rs`
- Modify: `Preview/hub/src/registry.rs` only if a call site must pass whether the project exists
- Modify: `Preview/hub/Cargo.toml` only if `b4hub-core` is not already a dependency
- Test: `Preview/hub/tests/registry.rs`

**Interfaces:**
- Consumes: `effective_in`, `PROJECTS_COUNT`, `PROJECTS_RETAINED_BYTES`, `Allowance` (Task 1); `b4projects.usage`, `b4projects.objects` (Task 2).
- Produces: `GET /v1/projects/usage` reply with the same seven fields, where `projectLimit` and `storageLimitBytes` are a number or `null` (unlimited).

**Admission rule (`Scope::admit`, same two call sites, same advisory lock when committing):**
1. Read `(project_count, retained_bytes)` for the owner; absent row is `(0, 0)`.
2. `new_project` is 1 when no `b4projects.projects` row exists for this project, else 0.
3. `added_bytes` is the sum of `size` over the distinct digests in the request's files that have no `b4projects.objects` row for this project.
4. Refuse with `409 project_quota` when `new_project == 1` and `project_count + 1` exceeds the count limit, or when `added_bytes > 0` and `retained_bytes + added_bytes` exceeds the bytes limit. Ending exactly on a limit is allowed. `Unlimited` never refuses; a `Limit` above `i64::MAX` never refuses.

Delete the constants `PROJECTS` and `BYTES` and the `retained` query from the server.

- [ ] **Step 1:** Add failing tests:
  - `assigned_entitlements_raise_lower_and_remove_project_limits`: assign `projects.count` 1 to the user (use the hub's own entitlement write function through the admin pool) → second project's commit is 409 `project_quota`, usage reports `projectLimit` 1; assign 3 → it succeeds; assign unlimited for both keys → usage reports `null` for both and a commit succeeds; an org-level assignment applies to a second user in that org.
  - `an_account_over_a_lowered_limit_can_still_pause_and_resave`: with two projects, assign `projects.count` 1 and `projects.retainedBytes` 1; pause is 200; re-committing the current tree is 200; a commit that adds a new file is 409; a commit to a new project is 409.
  - `a_request_repeating_one_object_counts_it_once`: set the bytes limit to exactly the size of one file plus the fixed files; a payload listing that digest under two paths is admitted.
- [ ] **Step 2:** Run them; expect failure.
- [ ] **Step 3:** Rewrite `admit` and `read` per the rule above.
- [ ] **Step 4:** Run the whole project server suite. The three PR 532 quota tests (`account_quotas_deduplicate_objects_and_fence_racing_new_projects`, `retained_limit_counts_distinct_historical_objects_without_blocking_pause`, `concurrent_first_pauses_respect_the_same_owner_limit`) must pass unchanged in what they assert; change them only where they depended on the removed query's internals, and say so in the report.
- [ ] **Step 5:** fmt and clippy for the manifest; commit `feat(projects): limits come from entitlements`.

### Task 4: The Mac accepts "no limit"

**Files:**
- Modify: `Sources/WorkspaceProtocol/ProjectLibrary.swift` (`ProjectUsageSummary.projectLimit: Int?`, `storageLimitBytes: Int?`; initializer parameters keep their order)
- Modify: `Sources/WorkspaceSync/HTTPHubAPI.swift` (accept `nil`; a present limit must still be positive)
- Modify: `Sources/WorkspaceUI/ProjectLibraryView.swift`, `Sources/AgentWorkspaceCLI/ProjectSyncCommands.swift`
- Test: `Tests/WorkspaceSyncTests/HTTPHubAPITests.swift`, `Tests/WorkspaceUITests/ProjectSyncViewTests.swift`, and any command-line output test for `ProjectUsage`

**Copy, verbatim:**
- Library line: both limits → unchanged (`"2 of 8 projects · 650 bytes of 4 KB stored"` in today's formatting); no count limit → `"\(count) projects"`; no bytes limit → `"\(bytes) stored"`; joined by ` · ` as today.
- Command line: `Projects  12` and `Storage   4096 bytes` when the limit is absent; unchanged otherwise.

- [ ] **Step 1:** Add failing tests: decoding `"projectLimit":null,"storageLimitBytes":null` succeeds; a missing key decodes as no limit; `"projectLimit":0` is still rejected; the view and command-line strings above for each of the four combinations.
- [ ] **Step 2:** Run the affected Swift tests; expect failure.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run `./Scripts/test-swift.sh` and the format lint; expect pass.
- [ ] **Step 5:** Commit `feat(mac): project usage without a limit`.

### Task 5: `b4hub accounts show` reports project usage

**Files:**
- Modify: `Hub/crates/b4hub-db/src/usage.rs` (or `accounts.rs`, following where `stored_bytes` is read for `accounts show`)
- Modify: `Hub/crates/b4hub/src/cli/accounts.rs`
- Test: the existing `accounts show` tests in `Hub/crates/b4hub/tests` and `b4hub-db` tests

**Interfaces:**
- Produces: `pub struct ProjectUsage { pub count: i64, pub retained_bytes: i64 }` and a read returning `Result<Option<ProjectUsage>>`: `None` when `to_regclass('b4projects.usage')` is null, zeros when the table exists and the owner has no row. Read it the same way `accounts show` reads `user_usage` (same connection and tenant handling).
- Output: text gains a line in the usage block, `projects <count> · retainedBytes <bytes>`, or `projects not installed`. JSON gains `"projects": {"count": n, "retainedBytes": n}` or `"projects": null` beside `"usage"`. The two limits already appear in the entitlements list, so they are not repeated.

- [ ] **Step 1:** Add failing tests: no project schema → text says `projects not installed`, JSON `null`; with a hand-made `b4projects.usage` table (create schema and table in the test, forced row-level security and the tenant policy as in `schema.sql`) and a row `(3, 4096)` → `projects 3 · retainedBytes 4096` and the JSON object; table present, no row → zeros.
- [ ] **Step 2:** Run; expect failure.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Full Hub checks; commit `feat(hub): accounts show reports project usage`.

### Task 6: Records and documentation

**Files:**
- Create: `docs/decisions/D-<next>-project-entitlements.md` (number from `Scripts/docs-index.sh --next`; follow the newest existing record's layout)
- Modify: `Hub/API.md` (entitlement key table; `/v1/me` example if it lists keys), `Preview/hub/API.md` (usage reply: nullable limits; `project_quota` rule), `Preview/hub/README.md` and `Preview/hosted/INTEGRATION.md` (new tables, recount procedure one organization at a time, old installs must be recreated), `docs/milestones.md`, the Hub operator runbook section that documents `accounts show` and `entitlements`.
- Do not add to `docs/decisions.md` or `docs/verification.md`; do not reformat `docs/roadmaps/*.md`.

Decision text must record: project limits are entitlements `projects.count` and `projects.retainedBytes` with fallbacks 32 and 128 MiB; project bytes are metered apart from chat storage (`user_usage.stored_bytes`); previews are not entitled; existing installs are recreated by the owner's ruling of 2026-12-31; an over-limit account is refused only for growth; the recount is manual and per organization. State plainly that nothing was exercised on the test hub or production.

- [ ] **Step 1:** Write the record and edits.
- [ ] **Step 2:** Run `Scripts/docs-index.sh --check`; expect clean.
- [ ] **Step 3:** Commit `docs: project entitlements`.
