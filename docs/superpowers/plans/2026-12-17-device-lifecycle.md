# Device Lifecycle Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Verify a specific phone redeemed a specific Mac code and safely retire one selected registration from either app.

**Architecture:** PostgreSQL owns redemption and registration revision. The hub owns authorization. Swift exposes typed, fresh account commands to shared Settings through the coordinator or mirror. Keep sync rows, identity management and logout independent.

**Tech Stack:** Rust, axum, sqlx, PostgreSQL, Swift concurrency, SwiftUI, Swift Testing and iOS Simulator.

See [audit and guarantees](../specs/2026-12-17-device-lifecycle-design.md).

---

### 1. Authoritative pairing

- [ ] In `Hub/crates/b4hub/tests/enroll.rs` mint twice, check a preview, redeem one with a known candidate and require only that issuer and receipt to see the phone. Check unrelated enrollment, wrong issuer, expiry, withdrawal and a stale mint. From Hub use `source <(./scripts/test-db.sh)` and `cargo test --locked -p b4hub --test enroll`. Expect a missing receipt before implementation.
- [ ] Add `Hub/crates/b4hub-db/migrations/0026_device_lifecycle.sql`, update `tests/migrate.rs` and pin its SHA-256 in `tests/migrations_frozen.rs` in that crate. Add nullable unique pairing UUID and redeemed device ID to enrollment_codes and an opaque revision to devices. Rotate revision on issuance, including legacy writers. Keep operator enrollment unchanged.
- [ ] In `b4hub-db/src/devices.rs` lock the active issuer row before minting. Record redemption only after create_session succeeds in the same transaction. In `b4hub/src/routes/pairing.rs` and `serve.rs` add pairingId to mint and POST /v1/pairing-codes/status with {pairingId}, returning {deviceName} or null name. Require the same issuing Mac, org and user. Use UUIDs only for tracking.
- [ ] Rerun enroll and migration tests. In `Tests/CoordinatorTests/PairingTests.swift` replace name/ID-diff assumptions with explicit receipts. Assert unrelated phones and a legacy response cannot produce success. In `Sources/WorkspaceSync/{Wire,HubAPI,FakeHubAPI,HTTPHubAPI}.swift` add optional pairingId and typed status. In `Sources/Coordinator/HubSync/Pairing.swift` watch the ID only. Preserve replacement, timeout, final poll, reset and redaction tests. Run `swift test --filter PairingTests`.

### 2. One guarded revocation

- [ ] Extend hub enroll and accounts tests with current, same-name, stale, cross-owner, missing step-up, grant replay, token refusal, push cleanup and a revoked ID offered again. Exercise both transaction orderings. First expect no remote route.
- [ ] In `b4hub-db/src/accounts.rs` recheck revoked_at on the outer candidate update. In devices.rs return revision and mark isCurrent at the HTTP boundary. Serialize target update with reuse. Check org, owner, target other than caller and exact revision. Return identical 404 not_found for stale, self, missing or foreign targets. Map it through the existing account notFound error on both clients. Share token deletion, push cleanup, grant invalidation and pending code withdrawal with self-revocation. Keep history intact.
- [ ] In `b4hub/src/routes/devices.rs` register POST /v1/devices/revoke with {deviceId, revision}, WritesAllowed and existing StepUp, returning 204 on success. Reuse link closure, presence and cross-instance signaling for the target. Extend b4hub/tests/{relay,instances}.rs to exercise remote removal with live links. Require the target link to close, the caller to survive, and presence to converge across instances. Re-run focused Rust tests, then `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets --locked -- -D warnings` and `cargo test --workspace --locked`. Stop the private cluster via `./scripts/test-db.sh --stop`.

### 3. Mac and phone account paths

- [ ] Cover legacy list decoding, signed-out refusal, candidate restoration and credential handling in `Tests/{WorkspaceSyncTests,CoordinatorTests,WorkspaceMirrorTests}`. Run focused tests before and after wiring.
- [ ] Add account.devices and account.revokeDevice to `Sources/WorkspaceProtocol/{Account,Commands}.swift` and `Sources/Coordinator/Router.swift`. Keep the change off relay and replay caches. Use optional current and revision fields. Adapt hub rows in WorkspaceSync and use its authenticated HTTP call with B4-Step-Up. No credentials in results.
- [ ] Implement via `Sources/Coordinator/Accounts/AccountCommands.swift` with inScope and stepUpGrant, and `Sources/WorkspaceMirror/MirrorAccount.swift` with authed and grant. Restore candidate memory from the active stored link when missing. Connect `Sources/WorkspaceUI/SignIn/{AccountHost,AccountState}.swift` to each implementation. Run `swift test --filter 'Account|Pairing|PairLink|HTTPHub'`.

### 4. Shared Settings

- [ ] Add regression cases in `Tests/WorkspaceUITests/AccountSettingsTests.swift` for distinct same-name rows, filtered tombstones, disabled self, read-only old server, cancellation, stale data and account switch. Verify missing behavior before UI changes.
- [ ] Add Devices to `Sources/WorkspaceUI/SignIn/AccountSettingsView.swift` with a separate view file. Exclude revoked rows. Load fresh, show current and last seen, short ID, refresh, errors and confirmation. Extend StepUpChange and recovery. In `Sources/WorkspaceUI/WorkspaceModel.swift` and account reset paths, invalidate outstanding lists and confirmations. Disable duplicates, ignore late answers, and clear unusable lists on error. On notFound explain the list changed. On success confirm removal. For both outcomes refresh immediately and keep the outcome separate from any reload failure. Clear the old list and require a fresh selection before repeating. Cover both outcomes with a failing reload and ensure removed rows disappear on success. Test the model again and compile both native schemes.

### 5. End-to-end and release

- [ ] Extend `Tests/CoordinatorTests/ThreadImportSyncTests.swift` and `Scripts/ImportPhone.swift`. Run `python3 Scripts/test-import-sync.py` on Apple silicon. Use a disposable account. Assert same-account preview, logout, remembered phone re-pair with stable ID and new revision, stale removal refusal, successful removal, target denial and fresh ID after pairing again. Exercise sync and history across lifecycle changes. Never print bearer or code. Keep operator-only checks distinct from authenticated step-up tests.
- [ ] Review the staged diff against each guarantee. Run full Swift suites split as CI, Swift strict format, both platform builds, docs-index and whitespace checks. Record actual evidence and limitations in docs/verification, compatibility, milestones and Hub/API.md. Allocate a decision via `Scripts/docs-index.sh --next`. Commit focused changes, push, create PR, inspect every check, fix failures, and squash only the verified head. No hosted rollout.
