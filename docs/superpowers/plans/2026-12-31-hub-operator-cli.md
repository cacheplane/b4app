# Hub Operator Command Line Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give `b4hub` account lookup, device and session control, suspend and resume, operator delete, an operator record, JSON output and two guards, so an operator needs no database shell.

**Architecture:** Migration 0029 adds suspension columns, a recompute marker and the `operator_actions` table. The database crate gains a session state that tells "suspended" from "ended"; the service answers 403 `account_suspended` and closes suspended links with a retryable close. The command line gains a `Report` (text or JSON), a global operator name, and `accounts`, `devices` and `operator` command groups that reuse existing database functions and the link re-check signal.

**Tech Stack:** Rust (`Hub/` workspace: `b4hub-core`, `b4hub-db`, `b4hub`), PostgreSQL 17, sqlx, axum, clap, serde_json.

**Spec:** `docs/superpowers/specs/2026-12-31-hub-operator-cli-design.md`

## Global Constraints

- Hub only. No file under `Sources/`, `Apps/`, `Tests/` or `Infra/` other than `Infra/README.md` changes. Protocol stays at 2.
- Never touch AWS or a hosted database. Tests use the local test database only.
- Run from `Hub/`: `source <(./scripts/test-db.sh) && cargo test -p <crate> --test <file> --locked`. One cargo test run per checkout at a time. Before committing: `cargo fmt --all -- --check` and `cargo clippy --workspace --all-targets --locked -- -D warnings`.
- `src/` tests follow the existing files: `#[sqlx::test]`, `mod common`, `common::{admin_url, migrated}`.
- Migrations 0001 to 0028 are frozen. 0029 is new and is pinned in `Hub/crates/b4hub-db/tests/migrations_frozen.rs` by the task that last edits it (Task 1 creates and pins it; no later task edits it).
- No secret, token, token hash, passkey material or Apple refresh token in any output, log line or test fixture name. `operator_actions` never holds an email address.
- The serving role `b4hub_app` gets no privilege on `operator_actions` and may read but not write the new columns' tables as it does today (it already reads `users` and `orgs`).
- Error code and message, verbatim: 403 `account_suspended`, "this account is suspended".
- Global flags, verbatim: `--json`, `--operator <name>`; environment variable `B4HUB_OPERATOR`. Operator names are trimmed, non-empty, at most 64 characters.
- JSON output uses camelCase keys and is one document on stdout. Errors go to stderr.
- Entitlement keys: `history.servedDays`, `history.servedBytes` (constants `HISTORY_SERVED_DAYS`, `HISTORY_SERVED_BYTES` in `b4hub_core::entitlements`).
- Commit after each task with a plain subject line and the trailer `Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>`. Never push.
- Docs rules (Task 10): one decision per file `docs/decisions/D-429-hub-operator-cli.md`; a gate record `docs/verification/2026-12-31-hub-operator-cli.md`; never edit `docs/decisions.md` or `docs/verification.md`; `Scripts/docs-index.sh --check` must pass; do not reformat `docs/roadmaps/*.md`.

## Review Focus

1. A suspended account's link is open on another instance: the link signal closes it, and the close is one the apps retry, never `4001`. (Task 2)
2. Operator delete when Apple revocation fails: nothing is deleted, the command fails, no `delete` row is recorded. (Task 9)
3. `accounts find` text containing `%`, `_` or `\`: matched literally. (Task 6)
4. An org is suspended and a user inside it is resumed: the account stays suspended and `accounts show` names the org as the cause. (Tasks 2, 8)
5. `--json` when a command partly fails (`usage recount`, `window recompute`): stdout is still one valid JSON document, the exit status is 1. (Task 3)

---

### Task 1: Migration 0029 and the operator record

**Files:**
- Create: `Hub/crates/b4hub-db/migrations/0029_operator.sql`
- Create: `Hub/crates/b4hub-db/src/operator.rs`; register in `Hub/crates/b4hub-db/src/lib.rs`
- Modify: `Hub/crates/b4hub-db/tests/migrations_frozen.rs` (pin 0029)
- Test: `Hub/crates/b4hub-db/tests/operator.rs`; extend `Hub/crates/b4hub-db/tests/rls.rs` or `migrate.rs` only if an existing catalogue test requires the new table to be listed
- Modify: `docs/schema.md` (the new columns and table)

**Interfaces:**
- Produces (SQL):
  - `orgs.suspended_at timestamptz`, `orgs.suspended_reason text`, `users.suspended_at timestamptz`, `users.suspended_reason text`, all nullable.
  - `orgs.window_recomputed_at timestamptz`: added nullable with no default (existing orgs stay NULL), then `ALTER COLUMN ... SET DEFAULT now()` so new orgs start measured.
  - `operator_actions (id uuid PRIMARY KEY, at timestamptz NOT NULL DEFAULT now(), operator text NOT NULL, action text NOT NULL, org_id uuid, org_slug text, user_id uuid, username text, detail jsonb NOT NULL DEFAULT '{}')`, no foreign keys, no row-level security, index on `(at DESC, id)`, and `REVOKE ALL ... FROM b4hub_app` if the migration framework grants by default (check how 0027 treats `hub_settings` writes and follow it so `b4hub_app` has no privilege).
- Produces (Rust, `b4hub_db::operator`):
  - `pub struct Subject { pub org_id: Option<Uuid>, pub org_slug: Option<String>, pub user_id: Option<Uuid>, pub username: Option<String> }`
  - `pub async fn record(db: &Db, operator: &str, action: &str, subject: &Subject, detail: &serde_json::Value) -> Result<()>`
  - `pub struct Recorded { pub at: String /* RFC 3339 UTC */, pub operator: String, pub action: String, pub org_slug: Option<String>, pub username: Option<String>, pub org_id: Option<Uuid>, pub user_id: Option<Uuid>, pub detail: serde_json::Value }`
  - `pub async fn list(db: &Db, org_id: Option<Uuid>, user_id: Option<Uuid>, limit: usize) -> Result<Vec<Recorded>>` newest first.

- [ ] **Step 1: Write failing tests** in `tests/operator.rs`:
  - `a_recorded_action_is_listed_newest_first`: record `a` then `b`; `list(None, None, 10)` returns `b`, `a` with operator, action, slug, username and detail intact.
  - `the_list_filters_by_org_and_user_and_honours_the_limit`.
  - `a_record_outlives_its_account`: seed, record, delete the org rows directly (or `accounts::delete_user` if simple), the record is still listed.
  - `the_serving_role_cannot_touch_the_record`: with the `b4hub_app` connection, `SELECT` and `INSERT` on `operator_actions` both fail with a permission error.
  - `new_orgs_start_measured_and_existing_ones_do_not`: an org inserted after migration has `window_recomputed_at` set; assert the column default exists. (Existing-row NULL is asserted by a migrate test that applies 0001–0028, inserts an org, applies 0029, and reads NULL, if `tests/migrate.rs` has a helper for partial application; otherwise assert via `information_schema` that the column is nullable with default `now()`.)
- [ ] **Step 2: Run** `cargo test -p b4hub-db --test operator --locked`; expect compile failure (no module).
- [ ] **Step 3: Write 0029 and `operator.rs`.**
- [ ] **Step 4: Pin 0029** in `migrations_frozen.rs` (SHA-256 of the file, following the existing entries) and run `cargo test -p b4hub-db --test migrations_frozen --test operator --test rls --test migrate --locked`; expect pass.
- [ ] **Step 5: Update `docs/schema.md`**, run fmt and clippy, commit: `Add migration 0029: suspension columns, recompute marker and the operator record`.

---

### Task 2: Suspension in the database crate and the service

**Files:**
- Modify: `Hub/crates/b4hub-db/src/devices.rs` (session state), `accounts.rs` or `orgs.rs` (suspend, resume, read), `relay.rs` (admission)
- Modify: `Hub/crates/b4hub/src/error.rs`, `auth.rs`, `routes/enroll.rs`, `relay/` (admission and close), `signals.rs` only if needed
- Modify: `Hub/API.md` (the error; what a suspended account sees)
- Test: `Hub/crates/b4hub-db/tests/accounts.rs` (or a new `suspension.rs`), `Hub/crates/b4hub/tests/auth.rs`, `Hub/crates/b4hub/tests/relay.rs`

**Interfaces:**
- Consumes: columns from Task 1.
- Produces (`b4hub_db`):
  - `pub enum Session { Active(AuthedDevice), Suspended(AuthedDevice) }` in `devices`.
  - `pub async fn session(db: &Db, token: &str) -> Result<Option<Session>>` and `pub async fn session_of(db: &Db, session: &SessionKey) -> Result<Option<Session>>`.
  - Existing `authenticate`, `authenticate_session`, `authenticate_session_in` keep their signatures and now return `None` for a suspended account (fail closed for any caller not updated).
  - `pub struct Suspension { pub at: String /* RFC 3339 UTC */, pub reason: String, pub by_org: bool }`
  - `pub async fn suspend_user(db: &Db, org_id: Uuid, user_id: Uuid, reason: &str) -> Result<bool>` (false when already suspended; the first reason and time are kept), `pub async fn resume_user(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<bool>`.
  - `pub async fn suspend_org(db: &Db, org_id: Uuid, reason: &str) -> Result<bool>`, `pub async fn resume_org(db: &Db, org_id: Uuid) -> Result<bool>`.
  - `pub async fn suspension(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<Option<Suspension>>`: the user's own when set, otherwise the org's with `by_org: true`.
  - `pub async fn users_of(db: &Db, org_id: Uuid) -> Result<Vec<(Uuid, String)>>` (id, username; in `orgs`), for signalling a whole org.
- Produces (`b4hub`):
  - `ApiError::account_suspended()` → 403, code `account_suspended`, message "this account is suspended".
  - The `AuthedDevice` extractor and the merge lookup in `routes/enroll.rs` use `devices::session` and answer `account_suspended` for `Session::Suspended`.
  - Relay: an upgrade by a suspended account is refused with 403 `account_suspended`; a link whose account became suspended is closed by `signals::check_session` with a close the apps retry. Add `Close::suspended()` whose code is not 4000, 4001 or 4002 and whose disposition matches the existing retryable closes (read `relay/registry.rs` `Close` and `Sources/WorkspaceSync/RelayLink.swift` lines 17–40 and 345–360 for which codes stop and which retry; do not edit Swift).

- [ ] **Step 1: Write failing database tests:**
  - `a_suspended_user_has_no_active_session_but_keeps_its_token`: `session` returns `Suspended`, `authenticate` returns `None`, the `device_tokens` row is still there; after `resume_user`, `session` returns `Active` with the same device.
  - `a_suspended_org_suspends_every_user_in_it`, and `resuming_a_user_in_a_suspended_org_leaves_it_suspended` (`suspension` returns `by_org: true`).
  - `suspending_twice_keeps_the_first_reason`; `resume` of a not-suspended account returns false.
  - `suspension_does_not_cross_orgs`: another org's user stays `Active`.
- [ ] **Step 2: Write failing service tests:**
  - `auth.rs`: `a_suspended_account_is_refused_403_account_suspended` on `GET /v1/me` and on `POST /v1/changes`; `a_resumed_account_works_with_the_same_token`.
  - `relay.rs`: `a_suspended_account_cannot_open_a_link` (upgrade answers 403); `suspending_closes_the_open_link_with_a_retryable_close` (open a link, `suspend_user`, call `signals::recheck_user`, assert the close code is the new one and not 4001); `a_resumed_account_can_link_again`.
- [ ] **Step 3: Run** the three test files; expect failures.
- [ ] **Step 4: Implement** the database functions, the error, the extractor, enrolment, relay admission and the close.
- [ ] **Step 5: Run** `cargo test -p b4hub-db --locked` then `cargo test -p b4hub --locked`; expect pass. Update `Hub/API.md`. fmt, clippy, commit: `Suspend accounts: 403 account_suspended, links closed and retried`.

---

### Task 3: One report type and `--json` for the existing commands

**Files:**
- Create: `Hub/crates/b4hub/src/cli/report.rs`
- Modify: `Hub/crates/b4hub/src/cli.rs`, `cli/entitlements.rs`, `cli/window.rs`
- Test: `Hub/crates/b4hub/tests/entitlements_cli.rs`, `window_cli.rs`, new `Hub/crates/b4hub/tests/cli_json.rs`

**Interfaces:**
- Produces:
  - `pub struct Report { pub text: String, pub json: serde_json::Value }` with `pub fn render(&self, json: bool) -> String` (pretty JSON, or the text).
  - `Cli` gains `#[arg(long, global = true)] pub json: bool`.
  - `run_entitlements`, `run_usage`, `run_window` return `Result<Report, CliError>`. `CliError::RecountIncomplete` and `RecomputeIncomplete` carry `report: Report`.
  - `maintenance status` and `protocol status`/`raise` also print through a `Report`.
  - JSON shapes: a list command is `{"<plural>": [...]}`; a single subject is one object; a change is `{"changed": <bool>, ...}`. Allowances are a number or the string `"unlimited"`. Bytes are numbers. Times are RFC 3339 UTC strings or `null`.
- Existing text output must not change by a byte: the existing assertions in `entitlements_cli.rs` and `window_cli.rs` keep passing with `.text`.

- [ ] **Step 1: Write failing tests** in `cli_json.rs`:
  - `usage_top_prints_json`: two seeded users with stored bytes; parse the JSON; `users[0].storedBytes` is the larger, with `org`, `username`.
  - `entitlements_show_prints_each_key_with_its_source`: `entitlements[].key`, `.value` (`"unlimited"` or number), `.source` (`default`, `org`, `user` or `none`, matching what the text says).
  - `window_show_prints_json` for one served and one withheld thread.
  - `a_partly_failed_recount_still_prints_valid_json`: force one org to fail the way the existing `RecountIncomplete` test does; the error's `report.json` parses and names the failed org; same for recompute.
  - `json_is_a_global_flag`: `Cli::try_parse_from(["b4hub","usage","top","--json"])` and `["b4hub","--json","usage","top"]` both set `json`.
- [ ] **Step 2: Run** `cargo test -p b4hub --test cli_json --locked`; expect compile failure.
- [ ] **Step 3: Implement** `Report` and convert the commands. In `main`/`run`, print `report.render(cli.json)`; for the two incomplete errors print the report the same way before returning the error.
- [ ] **Step 4: Run** `cargo test -p b4hub --test cli_json --test entitlements_cli --test window_cli --test maintenance --test protocol_floor --locked`; expect pass.
- [ ] **Step 5:** fmt, clippy, commit: `Print JSON from the operator commands with --json`.

---

### Task 4: The operator name, the record on entitlement changes, and `operator log`

**Files:**
- Create: `Hub/crates/b4hub/src/cli/operator.rs`
- Modify: `Hub/crates/b4hub/src/cli.rs`, `cli/entitlements.rs`
- Test: `Hub/crates/b4hub/tests/operator_cli.rs`, `entitlements_cli.rs`

**Interfaces:**
- Consumes: `b4hub_db::operator::{record, list, Subject}` (Task 1), `Report` (Task 3).
- Produces:
  - `Cli` gains `#[arg(long, global = true)] pub operator: Option<String>`.
  - `pub struct Operator(String)`; `pub fn operator(flag: Option<&str>, settings: &Settings) -> Result<Operator, CliError>`: the flag, else `B4HUB_OPERATOR`; trimmed; `CliError::OperatorRequired` (exit status 2, message `name the operator with --operator <name> or B4HUB_OPERATOR`) when missing, empty or longer than 64 characters.
  - `pub(crate) async fn record_action(db: &Db, operator: &Operator, action: &str, subject: &Subject, detail: serde_json::Value) -> Result<(), CliError>`; a failed write becomes `CliError::NotRecorded { action }` (exit status 1, message `the change was made but could not be recorded: <action>`).
  - `run_entitlements(action, db, operator: Option<&Operator>)`: `assign`, `remove`, `defaults set`, `defaults clear` require it (resolved before any change) and record actions named `entitlements.assign`, `entitlements.remove`, `entitlements.defaults.set`, `entitlements.defaults.clear` with detail `{key, value?, expiresInDays?, note?}`. Read commands ignore it.
  - `Command::Operator { action: OperatorAction }`, `OperatorAction::Log { org: Option<String>, user: Option<String>, limit: usize /* default 50 */ }`; `pub async fn run_operator(action, db) -> Result<Report, CliError>`. Text: one line per action, `"<at>  <operator>  <action>  <org>[/<username>]  <detail as compact JSON>"`; JSON: `{"actions": [...]}`. `--user` without `--org` is a usage error.

- [ ] **Step 1: Write failing tests** in `operator_cli.rs`:
  - `a_change_without_an_operator_is_refused_and_changes_nothing`: `entitlements assign ...` with no operator → `OperatorRequired`, no assignment row, no record.
  - `the_flag_wins_over_the_environment`; `a_blank_or_overlong_operator_is_refused`.
  - `an_assignment_is_recorded_with_its_key_and_value`; `removing_and_default_changes_are_recorded`.
  - `reads_need_no_operator` (`entitlements show`, `usage top`).
  - `the_log_lists_newest_first_and_filters` (text lines and JSON).
  - Update `entitlements_cli.rs` helpers to pass an operator where they change something.
- [ ] **Step 2: Run** `cargo test -p b4hub --test operator_cli --locked`; expect failure.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `cargo test -p b4hub --test operator_cli --test entitlements_cli --test cli_json --locked`; expect pass.
- [ ] **Step 5:** fmt, clippy, commit: `Record operator changes and add operator log`.

---

### Task 5: The two guards

**Files:**
- Modify: `Hub/crates/b4hub-db/src/window.rs` (set the marker), `orgs.rs` (read it), `Hub/crates/b4hub/src/cli/entitlements.rs`
- Test: `Hub/crates/b4hub-db/tests/window.rs`, `Hub/crates/b4hub/tests/entitlements_cli.rs`

**Interfaces:**
- Produces:
  - `window::recompute` sets `orgs.window_recomputed_at = now()` for its org in the transaction that commits its result.
  - `pub async fn unmeasured(db: &Db) -> Result<Vec<String>>` in `orgs`: slugs of orgs whose `window_recomputed_at` is NULL, oldest first. `pub async fn is_measured(db: &Db, org_id: Uuid) -> Result<bool>`.
  - `entitlements assign --key history.servedDays|history.servedBytes` with a finite value on an unmeasured org fails with `CliError::NotMeasured` (exit status 1): `org <slug> has not been measured: run \`b4hub window recompute --org <slug>\` first`. `unlimited` is always allowed.
  - `entitlements defaults set` of a finite value for those keys while any org is unmeasured fails: `<n> orgs have not been measured: run \`b4hub window recompute\` first`.
  - `entitlements defaults clear <key>` for a key with no default returns text `no default was set for <key>`, JSON `{"changed": false, "key": ...}`, records nothing.

- [ ] **Step 1: Write failing tests:**
  - `window.rs`: `recompute_marks_its_org_measured` (set the column NULL, recompute, non-NULL; another org untouched).
  - `entitlements_cli.rs`: `a_history_limit_is_refused_until_the_org_is_measured` (NULL marker → `NotMeasured`, no assignment, no record; after `window recompute --org o` the same line succeeds); `an_unlimited_history_value_needs_no_measurement`; `a_storage_limit_needs_no_measurement`; `a_history_default_is_refused_while_any_org_is_unmeasured` (message carries the count); `clearing_a_default_that_was_not_set_says_so`.
- [ ] **Step 2: Run** both test files; expect failures.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `cargo test -p b4hub-db --test window --locked` and `cargo test -p b4hub --test entitlements_cli --test window_cli --locked`; expect pass.
- [ ] **Step 5:** fmt, clippy, commit: `Refuse a history limit before transcripts are measured; say when no default was set`.

---

### Task 6: `accounts list`, `find` and `show`

**Files:**
- Create: `Hub/crates/b4hub-db/src/directory.rs` (register in `lib.rs`), `Hub/crates/b4hub/src/cli/accounts.rs`
- Modify: `Hub/crates/b4hub/src/cli.rs`
- Test: `Hub/crates/b4hub-db/tests/directory.rs`, `Hub/crates/b4hub/tests/accounts_cli.rs`

**Interfaces:**
- Consumes: `suspension` (Task 2), `Report` (Task 3), `entitlements::effective`, `usage::usage`, `devices::list`, `accounts::list_identities`.
- Produces (`b4hub_db::directory`):
  - `pub struct Account { pub org_id: Uuid, pub org_slug: String, pub org_name: String, pub user_id: Uuid, pub username: String, pub display_name: String, pub email: String, pub created_at: String, pub suspended: bool, pub matched: Option<String> }`
  - `pub async fn list(db: &Db, org_id: Option<Uuid>, limit: usize) -> Result<Vec<Account>>` newest first.
  - `pub async fn find(db: &Db, text: &str, limit: usize) -> Result<Vec<Account>>`: case-insensitive literal substring (escape `%`, `_`, `\` for `ILIKE ... ESCAPE '\'`) of `users.email`, `username`, `display_name`, `user_identities.apple_email`, `orgs.slug`, `orgs.name`, `devices.name`; or `text` parsed as a UUID equal to a user, org or device id. `matched` names what matched, for example `email`, `apple email`, `device name`. Tenant tables are read one org at a time in a tenant transaction, as `usage::largest` does; `orgs` and `user_identities` follow their own access rules (check each table's policy before choosing the transaction).
- Produces (command line): `Command::Accounts { action: AccountsAction }` with `List { org: Option<String>, limit: usize /* 50 */ }`, `Find { text: String }`, `Show(AccountArgs)`; `pub async fn run_accounts(action, db, operator: Option<&Operator>) -> Result<Report, CliError>` (later tasks add variants).
  - `list`/`find` text: one line per account, `"<org slug>/<username>  <email>  <created date>[  suspended][  matched: <what>]"`; none found → `no accounts`. JSON `{"accounts": [...]}`.
  - `show` text sections in this order: account (org, username, display name, email, created, user id, org id), `suspended:` line (`no`, or `since <at> (<reason>)` with ` by org` when the org is the cause), `sign-in:` one line per identity (kind, Apple email when present, created, last used; never the credential), `devices:` one line per device (id, name, platform, last seen, `revoked` when it is), `usage:` stored bytes, `entitlements:` each key with value and source. JSON carries the same fields in one object.
  - Unknown org or user: the existing error the other commands return for that case.

- [ ] **Step 1: Write failing database tests** (`directory.rs`): `find_matches_email_username_and_display_name_case_insensitively`; `find_matches_an_apple_email_and_a_device_name`; `find_matches_ids_exactly`; `find_treats_wildcards_literally` (a user `a%b@example.com` is found by `%b` and not by `a_b`); `find_spans_orgs_and_reports_what_matched`; `list_is_newest_first_and_honours_org_and_limit`; `a_suspended_account_is_flagged`.
- [ ] **Step 2: Write failing command tests** (`accounts_cli.rs`): `list_prints_one_line_per_account`; `find_with_no_match_says_so`; `show_prints_every_section` (asserts each section heading and one value in it); `show_names_the_org_as_the_cause_of_a_suspension`; `show_never_prints_a_credential` (the output contains neither the passkey JSON's public key bytes nor `apple_refresh_token`); `show_prints_json` with `devices`, `signIn`, `entitlements`, `usage`, `suspended`.
- [ ] **Step 3: Run** both; expect failures. **Step 4: Implement.**
- [ ] **Step 5: Run** `cargo test -p b4hub-db --test directory --locked` and `cargo test -p b4hub --test accounts_cli --locked`; pass. fmt, clippy, commit: `Add accounts list, find and show`.

---

### Task 7: `devices list`, `devices revoke` and `accounts sign-out`

**Files:**
- Create: `Hub/crates/b4hub/src/cli/devices.rs`
- Modify: `Hub/crates/b4hub-db/src/devices.rs`, `Hub/crates/b4hub/src/cli.rs`, `cli/accounts.rs`
- Test: `Hub/crates/b4hub-db/tests/accounts.rs` or the devices test file that exists, `Hub/crates/b4hub/tests/devices_cli.rs`

**Interfaces:**
- Consumes: `record_action`, `Operator` (Task 4); `b4hub_db::signals::recheck(db, org, user, instance)`; `devices::list`, `devices::revoke_self`.
- Produces:
  - `pub async fn owner_of(db: &Db, org_id: Uuid, device_id: Uuid) -> Result<Option<(Uuid /* user */, String /* name */, bool /* revoked */)>>` in `devices`.
  - `pub async fn end_all_sessions(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<u64>`: deletes every `device_tokens` row of the user's devices; devices stay; returns the number of sessions ended.
  - `pub(crate) async fn recheck_links(db: &Db, org_id: Uuid, user_id: Uuid)` in the command line: calls `signals::recheck` with `Uuid::nil()` as the instance (no real instance has that id, so every instance acts); a failure is a `tracing::warn!` and does not fail the command (links find out at their minute check).
  - `Command::Devices { action }`: `List(AccountArgs)`; `Revoke { org: String, device: Uuid }`. `revoke` requires an operator; unknown device in that org → error `no device <id> in org <slug>`; already revoked → text `device <id> was already revoked`, `{"changed": false}`, nothing recorded; otherwise revokes with `revoke_self`'s effect, records `devices.revoke` with detail `{deviceId, deviceName}`, rechecks links, text `revoked <name> (<id>)`.
  - `AccountsAction::SignOut(AccountArgs)`: requires an operator; text `signed <org>/<username> out of <n> sessions`; records `accounts.sign-out` with `{sessions: n}`; rechecks links. With zero sessions it still records.

- [ ] **Step 1: Write failing tests:** database: `ending_all_sessions_removes_every_token_and_keeps_devices`, `it_does_not_touch_another_users_sessions`. Command: `devices_list_prints_each_device`; `revoking_a_device_ends_its_session_and_is_recorded` (`devices::authenticate` with its token is `None`; one `devices.revoke` record); `revoking_twice_changes_nothing_and_records_once`; `a_device_of_another_org_is_not_found`; `sign_out_ends_every_session_and_is_recorded`; `revoke_and_sign_out_need_an_operator`; `a_revoke_sends_the_link_signal` (hold a `b4hub_db::signals::Listener`, run the command, the next non-echo signal is `Recheck { org, user, instance: Uuid::nil() }`).
- [ ] **Step 2: Run; expect failures. Step 3: Implement.**
- [ ] **Step 4: Run** `cargo test -p b4hub-db --locked` (the touched files) and `cargo test -p b4hub --test devices_cli --test accounts_cli --locked`; pass.
- [ ] **Step 5:** fmt, clippy, commit: `Add devices list and revoke, and accounts sign-out`.

---

### Task 8: `accounts suspend` and `resume`

**Files:**
- Modify: `Hub/crates/b4hub/src/cli/accounts.rs`, `cli.rs`
- Test: `Hub/crates/b4hub/tests/accounts_cli.rs`

**Interfaces:**
- Consumes: Task 2's `suspend_user`, `resume_user`, `suspend_org`, `resume_org`, `suspension`, `users_of`; `recheck_links` (Task 7); `record_action`.
- Produces: `AccountsAction::Suspend { org: String, user: Option<String>, reason: String /* non-empty */ }`, `Resume { org: String, user: Option<String> }`. Both require an operator.
  - Suspend text: `suspended <org>/<username>` or `suspended org <org> (<n> users)`; already suspended → `<subject> was already suspended`, `{"changed": false}`, nothing recorded. Records `accounts.suspend` with `{reason}` (subject has no user for an org).
  - Resume text: `resumed <subject>`; not suspended → `<subject> was not suspended`, nothing recorded. Resuming a user whose org is suspended resumes the user's own suspension if any and prints a second line `org <org> is still suspended`. Records `accounts.resume`.
  - After a change, `recheck_links` for the user, or for every user of the org.

- [ ] **Step 1: Write failing tests:** `suspending_a_user_refuses_its_token_and_is_recorded` (`devices::session` is `Suspended`; record has the reason); `suspending_an_org_suspends_and_signals_every_user`; `suspending_twice_records_once`; `resuming_restores_the_same_token`; `resuming_a_user_in_a_suspended_org_says_the_org_is_still_suspended` and `accounts show` then prints `by org`; `suspend_needs_a_reason_and_an_operator`; `suspend_prints_json`.
- [ ] **Step 2: Run; expect failures. Step 3: Implement. Step 4: Run** `cargo test -p b4hub --test accounts_cli --locked`; pass.
- [ ] **Step 5:** fmt, clippy, commit: `Add accounts suspend and resume`.

---

### Task 9: `accounts delete`

**Files:**
- Create: `Hub/crates/b4hub/src/deletion.rs` (register in `lib.rs`)
- Modify: `Hub/crates/b4hub/src/routes/me.rs` (call the shared function; behaviour unchanged), `cli/accounts.rs`, `cli.rs`
- Test: `Hub/crates/b4hub/tests/accounts.rs` (existing delete tests keep passing), `Hub/crates/b4hub/tests/accounts_cli.rs`

**Interfaces:**
- Consumes: `accounts::apple_tokens_to_revoke`, `accounts::delete_user`, `Deletion`, `SealedAppleTokens`, `open_refresh_token`, the Apple revoker trait `AppState` holds (`state.apple_revoker`), `Config`'s secret key; `recheck_links`; `record_action`.
- Produces:
  - `pub async fn delete_account(db: &Db, secret_key: &<the key type>, revoker: &dyn <the revoker trait>, principal: Principal) -> Result<(), DeleteError>` holding the revoke-then-delete rounds now in `delete_me` (same `DELETE_ROUNDS`), with `DeleteError::{Unseal, Apple, Db, Unfinished}`. `delete_me` keeps its step-up check, its relay close, its signal and its log line, and maps every `DeleteError` to the response it returns today.
  - `AccountsAction::Delete { org: String, user: String, confirm: String }`: requires an operator; `confirm != user` → usage error `--confirm must repeat the username`, nothing changes. Builds the Apple revoker and secret key from `Settings` the way `serve` does (read `serve.rs`/`config.rs`; missing Apple settings → the existing `ConfigError`, before anything changes). On success: text `deleted <org>/<username>`, records `accounts.delete` with `{userId}` and subject slug and username captured before the delete, rechecks links. On any `DeleteError`: nothing recorded, exit status 1, message `could not delete <org>/<username>: <cause>` with no token in it.
  - For tests, the command's inner function takes the revoker as a parameter so a fake can be passed (follow how `tests/accounts.rs` fakes Apple).

- [ ] **Step 1: Write failing tests:** `delete_removes_the_account_and_is_recorded` (user gone, `devices::authenticate` `None`, one `accounts.delete` record whose slug and username survive); `delete_revokes_at_apple_first` (the fake revoker saw the account's token); `delete_fails_and_changes_nothing_when_apple_refuses` (account, tokens and identities still there; no record; error names no token); `delete_needs_the_username_repeated`; `delete_needs_an_operator`; `delete_of_an_unknown_user_is_the_usual_error`; `the_record_holds_no_email`.
- [ ] **Step 2: Run** `cargo test -p b4hub --test accounts_cli --locked`; expect failures.
- [ ] **Step 3: Extract `delete_account`**, switch `delete_me` to it, run `cargo test -p b4hub --test accounts --test apple --locked`; expect the existing tests to pass unchanged.
- [ ] **Step 4: Implement the command;** run `cargo test -p b4hub --test accounts_cli --locked`; pass.
- [ ] **Step 5:** fmt, clippy, commit: `Add accounts delete for the operator`.

---

### Task 10: Docs

**Files:**
- Modify: `Infra/README.md` (new runbook 15 "Accounts: find, suspend, sign out, delete"; runbook 14: operator name on changes, the measurement guard replaces the runbook-only warning, `--json`), `Hub/API.md` (confirm Task 2's section is complete), `docs/schema.md` (confirm), `docs/milestones.md`
- Create: `docs/decisions/D-429-hub-operator-cli.md`, `docs/verification/2026-12-31-hub-operator-cli.md`

**Requirements:**
- Runbook 15 follows the style of runbook 14: every command runs in the admin task's `hub` container; `export B4HUB_OPERATOR=<your name>` first; one worked sequence each for find → show, suspend → resume, sign-out, device revoke, delete (with what it does at Apple and that it cannot be undone), and reading `operator log`. State what a suspended person sees (the hub answers 403 `account_suspended`; the apps have no dedicated screen for it yet) and that suspension keeps all data.
- The decision record states: the command line is the operator surface; suspension refuses rather than signs out; the operator record has no foreign keys and no email; changes are recorded after they succeed; the console and an operator API are deferred. Follow the format of `docs/decisions/D-426-hub-recent-window.md`. Confirm the number with `Scripts/docs-index.sh --next` and use what it prints if it is no longer 428, renaming the file and every citation.
- The verification record lists what ran (hub tests, fmt, clippy; fill counts from a run of `cargo test --workspace --locked`) and, as **not run**: the live gate on the test hub and production, how the Mac and iPhone apps present a suspended account, operator delete against Apple's real revocation endpoint, and `accounts find` timing on a hub with many orgs.
- `Scripts/docs-index.sh --check` passes.

- [ ] **Step 1:** Write the docs. **Step 2:** Run `./Scripts/docs-index.sh --check` from the repo root. **Step 3:** Commit: `Document the operator command line`.
