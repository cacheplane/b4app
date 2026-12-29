# LangSmith deployments from macOS implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deploy one private project with multiple LangSmith agents from the Mac app or CLI and recover the original attempt after interruption.

**Architecture:** An account-scoped coordinator service validates the reviewed package, persists a deployment attempt and invokes a trusted LangSmith adapter. Later, the Hub synchronizes a read-only summary to iOS. Existing Mac-owned conversation execution stays unchanged.

**Tech Stack:** Swift 6.2, SwiftUI, Keychain, local PostgreSQL, the B4.run packager and a qualified LangSmith client. Rust Hub and SQLite mirror work begins at G2.

---

Read [the roadmap](../../roadmaps/2026-12-26-B4run-projects.md),
[technical strategy](../specs/2026-12-26-cloud-agents-design.md),
[repository instructions](../../../AGENTS.md) and the companion framework plan
`b4run/docs/superpowers/plans/2026-12-26-agent-releases.md`. The [first offline check](../../verification/2026-12-26-langsmith-package-review.md)
covers the A0 package decoder, A1 evidence transitions, A3 stage review and
A5 Mac and CLI inspection. Run `agent-workspace deployment inspect --stage <directory> --report <file> --json`.
The command uses the coordinator library locally. Settings → B4 Projects uses the coordinator's
local-only `deployment.inspect` command. The [Hello trial](../../verification/2026-12-27-langsmith-hello.md)
confirmed the hosted key `hello` for `/hello#agent` with a temporary
API client. The inspector now validates the exact keys for both package
versions.

The [Mac deployment pilot](../../langsmith-deployment.md) adds account migration
0019, typed commands, the US control API client and a shared receipt for
Settings and Terminal. See the [acceptance record](../../verification/2026-12-27-langsmith-deployment.md).
A3 now accepts either a trusted project with its local v2 CLI or a previously
packed stage and report. A compatible v2 project can host multiple agents in one deployment.
The coordinator checks each route and records an assistant per graph.
Only the qualified Hello and Release Notes agents receive test prompts.
See [the project decision](../../decisions/D-390-project-deployment-checks.md)
for the distinction between Ready and Verified. The
[three-agent trial](../../verification/2026-12-28-langsmith-project.md)
covered separate per-route recovery after losing the final owner reply.
The coordinator builds its archive in memory after checking the files again.
A4 marks interrupted work unconfirmed and waits for explicit reconciliation.
A5 stores keys through the CLI's hidden prompts. The
[Release Notes check](../../verification/2026-12-27-release-notes-deployment.md)
covers the product coordinator. Signed Mac acceptance, repeat deployment
and Hub projection remain open.

Pin one branch per PR. Start with a failing fixture, record the
failure, implement the smallest change, run the named tests and commit the
scoped change with its evidence. Keep live provider calls out of CI.

| Gate | Assignments | Join condition |
| --- | --- | --- |
| G0 | A0 with F0. A1 can use fixtures while F1–F3 proceed. | One approved live trial shared by A1 and F4. F5 records evidence or blocker. |
| G1 | A2 local storage and A3 pack review after A0. A4 integrates both and A1. A5 delivers GUI and CLI. | A6 demonstrates manual deployment and recovery using a qualified profile. No Hub rollout or phone required. |
| G2 | A7 after G1 | Read-only status on a paired iPhone. |
| G3 | A8 backup in parallel with A7, restore before release | Explicit source backup and restore with writer fencing. |
| G4 | A9 against the A8 commit contract, rollout after G3 | Isolated LangSmith previews and bounded work. |
| G5 | A10 after G4 | Verified repeat deployments, cleanup, recovery and pilot evidence. |

## G0 · Prove the provider path

### A0 · Freeze the deployment contract

- [ ] Record `git rev-parse HEAD`, `swift --version` and `node --version` in
  `docs/compatibility.md` with the selected framework and provider client
  versions. Compare app `f8c07ce2` and its published 0.15.16 fixture to B4.run
  `3dfad5d0c` and its CLI source 0.15.17. Keep the fixture unchanged.
- [ ] At PR opening allocate a decision with `Scripts/docs-index.sh --next`
  for the §15 LangSmith recipe, owner confirmation and credential scope.
  Preserve the current Mac relay and Hub hosting decisions.
- [ ] Pin the F0 tree and qualification vectors under
  `Tests/Fixtures/deployments/manifest.json`. Add receipt traces in
  `Tests/Fixtures/deployments/attempts.json`. Include status, observation
  time, source and stage digests, operation ID and remote identity when known.
- [ ] Define value types in `Sources/WorkspaceProtocol/Deployment.swift`.
  Add `Tests/WorkspaceProtocolTests/DeploymentContractTests.swift` for
  invalid versions, unknown states, secret fields, absent verification
  evidence, reversed file ordering and the following framework vector.

```json
{
  "files": [
    ["package.json", "{}\n", 0],
    ["src/app/(docs)/[topic]/index.ts", "export {}\n", 1]
  ],
  "treeSha256": "8fd4cf73b0ba12e68bcffd745327f4cf8c4bbdcf36e386b1daef4e0192b16ca7"
}
```

### A1 · Trusted LangSmith adapter and trial

- [ ] Add `Tests/CoordinatorTests/LangSmithDeploymentTests.swift` with
  controlled transport and clock. Require failure on successful upload
  without an exact revision, latest-only matches, missing assistant, a bad
  marker, cross-workspace identity, authentication failure and lost reply.
- [x] Create `Sources/Coordinator/LangSmithDeployment.swift` for submit,
  inspect, verify and cleanup. Pin a trusted provider tool or client and
  approved regional origins. Inspect the actual archive. No shell strings,
  redirects carrying credentials, project-supplied executables or dotenv
  lookup in the privileged submitter. Surface unsupported paths explicitly.
- [ ] Expose the adapter through an opt-in test in
  `Tests/CoordinatorTests/LangSmithLiveTests.swift`. Default to a skip
  without explicit authorization, workspace, region, synthetic data, cost
  cap, credentials in a trusted store and teardown ownership. Never run
  this test as ordinary CI. Record the attempt before making a request.
- [x] Run the F4 trial together once. Correlate the private deployment and
  serving revision, discover the exact assistant, invoke the starter and
  verify its marker, tool call and response. Reject anonymous and unrelated
  principals on the actual API. Inventory and clean up only trial resources.
  F5 must record the observed outcome and cost in `docs/verification/`.
  A blocker stays with the LangSmith integration.

## G1 · Productize manual deployment

### A2 · Account-scoped local ledger

- [ ] Add `Tests/WorkspaceStorageTests/DeploymentStoreTests.swift` for
  duplicate operation IDs, changed payload, two submissions to one target,
  account switching, restart and restore. Run the focused Swift command below.
- [x] Add the next free migration after 0018 in `Sources/WorkspaceStorage/SQL/`.
  Create local-only profile, reviewed plan and attempt tables. Store reference
  IDs, prior inventory and outcomes. Enforce unique operation IDs per account
  and at most one unresolved submission per destination. Keep secrets, opaque
  credentials and deployment rows out of the synced tables.
- [x] Implement `Sources/WorkspaceStorage/DeploymentStore.swift` with
  conditional transitions and atomic intent recording. Update
  `ArchiveCodec.swift` and `Export.swift` for the fixed archive inventory.
  Extend `Tests/WorkspaceStorageTests/AgentProtocolArchiveSchemaIntegrationTests.swift`.
  An archive may preserve historical receipts but never active grants, pending
  transfers or automatic retries. Verify compatibility with prior backups.

### A3 · Trust, packaging and credentials

- [x] Add local-only `deployment.pack` to the account coordinator, Settings
  and `agent-workspace deploy pack`. Test lost consent, aliases, folder
  replacement, invalid output, process limits and account closure.

- [ ] Create `Tests/CoordinatorTests/DeploymentPlanTests.swift` with traps
  in config and the project CLI. Discovery executes neither. Test copied
  project IDs, root changes, secret-bearing files and a swapped staged file.
- [ ] Add `Sources/Coordinator/DeploymentPlan.swift`. Select a trusted
  project, freeze a reviewed tree and invoke F3's qualified `b4 pack` in
  a disposable copy. Validate report and actual stage independently. Test
  a missing dependency, unsupported policy, Navlog's target restriction and
  a packaging failure. All must prevent submission.
- [x] Use `Sources/WorkspaceSecrets/Secrets.swift` for scoped references.
  Keep credential entry in the existing hidden prompt or protected system
  flow. No raw secrets in CLI options, child build state, logs or UI. Bind
  confirmation to immutable review facts. Revalidate before transfer and
  require renewed review after any material change.

### A4 · Coordinator and durable commands

- [ ] Start with `Tests/CoordinatorTests/DeploymentServiceTests.swift`.
  Inject a crash at each boundary below. Verify both persisted state and
  call counts. Include sign-out and scope replacement during observation.
- [x] Create `Sources/Coordinator/DeploymentService.swift` beside
  `LocalServerService.swift` and wire through `Accounts/AccountScope.swift`.
  Drain on close. Resume observation only for the same authorized account.
  Never start or stop the project's local runtime as a deploy side effect.
- [x] Add typed plan, submit, status and reconcile methods and mutation
  classification to `Sources/WorkspaceProtocol/Commands.swift`. In
  `Sources/Coordinator/Router.swift` enforce account admission and bypass
  the early response cache for these calls. Use A2's ledger. Return an
  accepted receipt promptly and poll instead of holding the socket for the
  full build. Keep these methods outside the phone relay map.

| Fault | Expected outcome |
| --- | --- |
| Invalid review or stale scope | No remote call, visible refusal. |
| Submit accepted remotely, response lost | Look up the original attempt. One matched resource or Unconfirmed. |
| Identical retry after restart | Same receipt. Changed payload conflicts. |
| Unrelated deployment becomes latest | Verification blocked until the exact revision is identified. |
| App window closes while polling | Coordinator retains ownership and the CLI can read progress. |
| Old poll finishes after a newer observation | No state regression. |
| Model call fails after successful build | Failed verification and resource inventory, no verified badge. |
| New account signs in | Previous receipts, credentials and observations remain private. |

### A5 · Mac and CLI parity

- [ ] Add `Tests/AgentWorkspaceCLITests/DeploymentCommandsTests.swift`
  and `Tests/WorkspaceUITests/DeploymentReviewTests.swift`. Use the same
  A0 traces for pending, rejected, failed, unconfirmed and verified states.
- [x] Register `Sources/AgentWorkspaceCLI/DeploymentCommands.swift` in
  `Main.swift`. Follow `ServerCommands.swift` for typed mutation IDs.
  Expose `agent-workspace deploy plan|submit|status|reconcile` with
  `--json` and stable errors. Receipt acceptance and verification are
  distinct. Show pending approval if the owner has not confirmed.
- [ ] Update `Sources/WorkspaceUI/WorkspaceModel.swift` and
  `B4ProjectsView.swift`. Add `DeploymentReviewView.swift` for included
  files, destination, test identity, missing bindings, cost, confirmation
  and latest result. Use WorkspaceClient exclusively. Add a validated
  Open in LangSmith action. No new chat connection from a graph URL.
- [ ] Implement a fresh OS-backed owner confirmation for both entry points,
  bound to A3's review and consumed once. Test cancellation, changed package,
  duplicate clicks and an unattended socket request. Verify keyboard use,
  VoiceOver, focus retention and redacted diagnostics.

### A6 · Signed Mac acceptance

- [x] Verify Release Notes in the private workspace through the coordinator
  using the packaged project. Drop the successful owner response and recover
  one saved run after service restart. Confirm full teardown independently.

- [ ] In an authorized private workspace deploy F2's read-only Release Notes
  from B4 Projects. Verify tool execution, draft, exact deployment and
  revision. Read that receipt through the CLI. Repeat from the CLI to a
  fresh destination and inspect from the app. Track and bound both costs.
- [ ] Break a build, interrupt observation and restart the coordinator.
  Require zero unexpected uploads and one known outcome per attempt or
  an explicit unresolved state requiring reconciliation. Confirm no Hub
  registration change, new phone install or local server start is required.
- [ ] Verify a signed Mac build, uninstall/upgrade behavior, cleanup and
  local-only use. Record concrete versions and results. Measure time to
  first proven invocation, deployment failures and recovery steps.

## P0 · Local source sync and private preview pilot

These tasks advance A8 and A9 without waiting for the phone. The [design](../specs/2026-12-26-cloud-agents-design.md)
defines the authorization boundaries. The [trial](../../verification/2026-12-28-project-sync-preview.md)
records the integrated result.

- [x] **Mac** — journal stable source snapshots, missing uploads and replayable pauses in `Sources/Coordinator/HubSync/`. Expose backup and private preview consent in Settings and the CLI.
- [x] **Hub** — implement the [revision API](../../../Preview/hub/API.md), immutable storage, transactional queue and one-writer session fence. Keep the schema outside hosted migrations.
- [x] **Build** — prepare an operator-pinned dependency image, restore only approved objects and reproduce the B4 stage in a restricted offline container.
- [x] **Deploy** — serialize by project, bound submissions and reconcile receipts. Check private discovery and remove only known previews.
- [x] **Join** — prove one source edit with a new private preview and clean up. Test burst saves and replacement locally without more provider calls.

### Private beta recovery increment

- [x] Give a signed-in Mac access to the owner's backup list, paginated save history and a single immutable revision. Keep preview jobs and writer authority separate.
- [x] Allow restored bytes only over authenticated, bounded reads and a distinct loopback object credential. Require fresh Mac approval and recheck access before publishing to a new folder.
- [x] Surface backup browsing, history and restore through Settings and the CLI. Keep source bytes out of account sync, phone messages and command output.
- [x] Count outstanding private servers across grants, expose the remaining submission count and permit mounted control-key rotation.
- [ ] Qualify signed prompts on two physical Macs, exercise the operator-free experience and complete the hosted recovery gates below.

## Follow-on work

### A7 · G2 read-only Hub summary

- [ ] Add `Hub/crates/b4hub-db/tests/deployment_summary.rs` covering
  wrong tenant, same-org stranger, revoked registration, stale sequence,
  deletion and an older client. Specify the optional capability in `Hub/API.md`.
- [ ] Add the next free migration after 0026 in `Hub/crates/b4hub-db/migrations/`.
  Use a dedicated schema, explicit grants and forced tenant policies.
  Update `src/migrate.rs`, `src/accounts.rs` and the migration, frozen-ledger,
  environment-history and account tests in that crate. Recheck session and
  device revision under `tenant.rs` protocol transactions. Preserve existing
  snapshots and the dense organization feed.
- [ ] Add `Hub/crates/b4hub/src/routes/deployments.rs` and register it in
  `routes.rs` and `serve.rs`. Accept only owner-Mac summaries and expose
  read-only account snapshots with an independent cursor. Wire
  `Sources/WorkspaceSync/{HubAPI,HTTPHubAPI,FakeHubAPI}.swift`,
  `Sources/Coordinator/HubSync/DeploymentSummary.swift` and
  `Sources/WorkspaceMirror/DeploymentSummary.swift`. Render a timestamped
  status view via `Sources/WorkspaceUI/DeploymentStatusView.swift`.
- [ ] Verify opt-in, stale and revoked state on a paired iPhone,
  accessibility, account switching, a dropped refresh and unchanged Mac
  relay behavior. No source, tokens, commands or new approvals in the feed.
  Before any production migration qualify the new ledger against the current
  floor, backups and isolated restore in `Infra/scripts/compare-recovery.sh`.

### A8 · G3 remaining backup and restore gates

- [ ] Write `Tests/CoordinatorTests/ProjectJournalTests.swift` for atomic
  saves, wake, overflow, empty root, copied ID, denied access and crash.
  Implement `Sources/Coordinator/ProjectWatcher.swift` and
  `Sources/WorkspaceStorage/ProjectJournal.swift` with a durable cursor,
  private staging and a bounded latest pending tree.
- [ ] Add separate enrollment, writer, upload, commit and restore contracts
  in `Hub/API.md`. Implement metadata in `Hub/crates/b4hub-db/src/projects.rs`
  and account-scoped routes in `Hub/crates/b4hub/src/routes/projects.rs`.
  Keep object signing outside the Hub. Test short-lived, exact-key transfers,
  checksums, lease expiry, stale writers, duplicate commits and GC races.
- [ ] Verify a sibling restore from an empty cache by the F0 digest. Deny
  an old device after handoff. Rehearse database and object-version recovery
  and deletion under retention holds. Backup must never trigger publication.

### A9 · G4 remaining private preview gates

- [ ] Add `Tests/CoordinatorTests/DeploymentPreviewTests.swift` and
  `Sources/Coordinator/DeploymentPreview.swift`. Use a fake clock to
  coalesce saves, hold an active preview safely, cap cost and supersede
  stale builds. Permit one active and one latest pending revision.
- [ ] Persist separate, expiring preview consent for the bounded scope in
  the strategy. Test denial after a binding change, revoked permission or
  exhausted budget. Use create-only replacement until A10. Verify before
  switching, preserve active holds and reconcile failed cleanup by resource
  ID. Never retire the published target or another profile's deployment.
- [ ] Verify separate test-only LangSmith bindings, independent Saved,
  Preview and Published indicators and a failing preview that leaves the
  published target intact. Require explicit confirmation for publication.

### A10 · G5 repeat deployments and pilot

- [ ] Extend A1 and A4 tests for failed update, rollback, drift, budget
  exhaustion, revoked credentials and orphaned resources. Exercise actual
  supported provider recovery before offering an update action. If the
  provider cannot prove the required behavior, retain create-only mode.
- [ ] Add operational steps in `docs/release.md` for export, disconnect,
  cleanup, residual retention and verifying charges. Test signed upgrades,
  current and prior clients, privacy and deletion. Evaluate unaided first
  deployments and repeat use against the framework roadmap's pilot measures.

Leave independent execution while the Mac sleeps and B4-managed AWS runners
for separate, lower-priority design work. Neither gets an implementation
assignment or a fallback trigger here.

## Private beta acceptance

Use the [local rehearsal](../../../Preview/README.md#rehearse-without-a-provider)
and [recovery procedure](../../../Preview/RECOVERY.md). Validate Mac connections
with scripted inventory reads while the other three tracks run together.

1. Independently confirm workspace choice, approval, account changes, loss
   of access and local disconnect. Keep key material out of project sync.
2. Save from one Mac. Restore and claim on a second Mac after release.
   Fence the original writer, restart and resume without previews.
3. On a preview-enabled save, verify replacement and roll back to a verified
   generation. Repeat the same request. Inspect reservations and retire all
   servers before the transfer.
4. Remove the synthetic source objects and metadata. Restore the archive,
   verify old and current files and compare all worker receipts. Require a
   new writer claim. Tear down the database and both buckets.

## Verification commands

Run from the app root, one heavy suite at a time. Confirm new filters
collect the intended cases. Use fixtures in CI.

```sh
Scripts/docs-index.sh --check
./Scripts/fetch-postgres.sh
swift format lint --strict --recursive Sources Tests Apps Package.swift
./Scripts/test-swift.sh --filter 'Deployment|ProtocolOperationTests|ProtocolPermissionTests|RelayExecutorTests|MirrorTransportTests'
./Scripts/test-swift.sh
npm ci --prefix Tests/B4Runtime --ignore-scripts --no-audit --no-fund
npm test --prefix Tests/B4Runtime
swift build --build-tests --disable-automatic-resolution --jobs 2
node Tests/B4Runtime/check-coordinator.mjs
./Scripts/generate-project.sh
./Scripts/test-macos-smoke.sh
```

For G2 and later, add the affected Hub, recovery and phone checks.

```sh
(
  set -e
  cd Hub
  cargo fmt --all -- --check
  cargo clippy --workspace --all-targets --locked -- -D warnings
  trap './scripts/test-db.sh --stop' EXIT
  source <(./scripts/test-db.sh)
  cargo test --workspace --locked
)
bats Infra/scripts/tests
./Scripts/test-ios-layout.sh
```

Update `docs/milestones.md` as implemented, fixture-tested, live-tested or
blocked with the reason. Use `docs/verification/YYYY-MM-DD-<slug>.md` for
sanitized evidence and outstanding costs. A successful fixture never closes
a live deployment gate.
