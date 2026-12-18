# Session import release audit implementation plan

> Use superpowers:executing-plans to run the steps in order. Check the evidence in the dated verification record before repeating any live mutation.

Reviewed before execution. See the [results and remaining release checks](../../verification/2026-12-17-session-import-release-audit.md). The PR and merge are tracked on GitHub.

**Goal** Verify that a person can recognize the correct Codex or Claude Code session, adopt it once, resume it after restart and see the same history on a paired phone.

**Architecture** Keep discovery and previews local and read-only. Recheck the selected identity at import, commit through the coordinator, and use the existing hub and mirror to propagate only committed workspace state. The UI uses WorkspaceClient throughout.

**Tools** Swift Testing, SwiftUI on macOS, bundled PostgreSQL, Rust hub, iOS Simulator, both signed-in provider CLIs, GitHub Actions.

Read the [design](../specs/2026-12-15-session-import-ui-design.md), D-300, D-302, D-305, D-314, D-319 and the [prior live run](../../verification/2026-12-17-import-follow-up.md). Use the Mac release path as the subject. Future command-palette features and new import surfaces are separate product work.

## 1. Establish the baseline and boundaries

- [x] Verify the main SHA, post-merge CI, Xcode, OS, provider versions, disk, simulator availability and Developer ID profiles. Record which commits the package and CI exercise. Use a dedicated worktree, disposable folders, account, short socket directory, temporary database and loopback hub. Do not log codes, credentials, real session IDs, prompts or local project names.
- [x] Run `./Scripts/fetch-postgres.sh` before any database-backed tests. Verify `.build/postgres/bin/pg_ctl` exists.
- [x] Check `B4APP_FLAVOR=beta B4APP_CHECK_PROFILES_ONLY=1 B4APP_SIGN_IDENTITY='Developer ID Application:' ./Scripts/package.sh`. Use a unique signing identity. If Apple submission is unapproved, set `B4APP_SKIP_NOTARIZE=1`. Verify signed binaries locally. If approved, check the stapled ticket and Gatekeeper. Never distribute the package.
- [x] Record each outcome separately as passed, failed, blocked or untested. Do not treat fixture evidence as live, simulator as hardware, or CI success as notarization.

## 2. Audit and red-green regression checks

For each row, trace input to the resulting state, inspect existing tests, and add a failing example for each gap before fixing it. Run `swift test --filter 'SuiteName/testName'` using the test being changed. Rerun the suite and inspect the diff. Keep changes within the owning layer.

| Area and files | Exercise | Required observations |
| --- | --- | --- |
| Discovery in `Sources/{ClaudeAdapter,CodexAdapter}/*SessionDiscovery.swift`, `Sources/Coordinator/SessionDiscovery.swift` | More candidates than the limit, ties, duplicate IDs, invalid directories, mixed ownership, cancellation, login change and stale profiles | Bounded results, deterministic useful recency, truthful partial status, no mutation, hidden or unavailable unsafe entries |
| Preview in both adapters, `Sources/Coordinator/SessionPreview.swift`, `Sources/WorkspaceProtocol/PreviewText.swift` | Slow and changed account probes, hidden and superseded selection, truncated history, text and non-text blocks, sensitive patterns and writer contention | No inference, persistent preview, leaked metadata or stale response. Bounded, correctly paired excerpts or safe fallback |
| Sheet in `Sources/WorkspaceUI/SessionImport/`, `Tests/WorkspaceUITests/{SessionBrowserTests,ImportJourneyTests}.swift` | Recents and Projects, All and filters, search, rename, Back, hidden previews, keyboard confirmation, composition, navigation, disconnection and retry | Stable selection and drafts, deliberate confirmation, one operation, no automatic retry or stale sheet update |
| Coordinator and storage in `Sources/Coordinator/SessionService.swift`, `Sources/WorkspaceStorage/ThreadImport.swift` | Wrong folder, changed login, concurrent writers and same-session attempts, mid-commit failure, lost reply, archive and tombstone | No partial rows, duplicate ownership or accidental turn. Recover by status or same operation. No overwrite of another account |
| History and attention in `Sources/WorkspaceUI/TranscriptView.swift`, `Sources/WorkspaceStorage/WorkspaceDatabase.swift`, `Sources/WorkspaceMirror/MirrorStore.swift` | Native content blocks, history without a local turn, empty thread, cache loss, repeated reconcile, oversize and reordered data | Real message text, correct accessible status, stable IDs and ordering, no invented turns, badges or notifications |

- [x] Add repeatable large-library and slow-provider coverage where missing. Keep live inference opt-in. Check the previous timeout boundary and verify no stale preview can publish after cancellation.
- [x] Run the focused fixtures with `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --filter 'SessionDiscoveryTests|SessionPreviewTests|PreviewTextTests|ThreadImportTests|SessionBrowserTests|ImportJourneyTests|DenseTranscriptViewTests|AttentionModelTests|MirrorStoreTests|MirrorActivityTests|ActivityQueryTests'`. Separate timing-sensitive suites as in `.github/workflows/ci.yml` under load. Inspect every failure.
- [x] Commit tested source and regression coverage. Rebuild any artifact affected by later product changes.

## 3. Real providers and package

- [x] Run `B4APP_LIVE_CODEX=1 B4APP_LIVE_CLAUDE=1 B4APP_LIVE_DISCOVERY=1 B4APP_LIVE_PREVIEW=1 swift test --filter ThreadImportLiveTests` with API-key overrides removed. Verify both cases executed. Inspect the busy refusal while the external writer is held, release, import, restart, blind recall, reconcile and cache recovery.
- [x] Build via `Scripts/package.sh` using step 1. Verify `codesign --verify --deep --strict` and SHA-256 of the ZIP. Drop `B4APP_CHECK_PROFILES_ONLY` for the build and set the complete unique Developer ID identity and beta flavour. Use a fresh private directory, unset inherited `B4APP_POSTGRES_SOCKET_DIR`, and use identical `B4APP_RUNTIME_DIR` and `B4APP_DATA_DIR` for the bundled coordinator and app. Before opening the bundle each time, connect to its socket and check the PID, epoch and negotiated capabilities. Terminate and wait for the isolated app before stopping its coordinator. A failed first connection can otherwise install a LaunchAgent. Never operate an existing user app by name. Use an isolated local package for GUI checks if a beta window cannot be isolated.
- [x] In separate empty projects start one external session per provider with a different random word, ask for “ready”, then exit. Match the native ID, folder and latest pair before adoption. Check the empty list, both sheet modes and filters, review and keyboard confirmation. Verify the original prompt and reply and “Read” in the accessibility tree. Record preview timings and retries separately.
- [x] Record Show Sessions to first selectable result separately from selected preview timing in the hosted journey. Cover repeated folder names, failed sources, short windows, appearance and no-preview fallback. Follow the [packaged keyboard and speech procedure](../../verification/2026-12-16-packaged-session-import.md) with fixtures where available. Check VoiceOver announcements and composition separately. If the desktop or input setup prevents either check, record the block and prior evidence explicitly. Accessibility tree text does not prove speech.
- [x] Restart both processes and verify new coordinator epoch, same owners, original transcript, zero new turns. Ask for the word without repeating it. Require exact recall, one completed turn and four ordered messages. Restart again, reconcile, and rediscover the latest pair using a second empty workspace. Do not repeat a send after an unknown result. Stop only test processes. Archive only newly created Codex test threads after writer release and leave Claude history intact.

## 4. Paired-device and recovery checks

- [x] Inspect and strengthen `Scripts/ImportPhone.swift`, `Scripts/test-import-sync.py` and `Tests/CoordinatorTests/ThreadImportSyncTests.swift` for independent observations on both ends. Run `./Scripts/fetch-postgres.sh && python3 Scripts/test-import-sync.py` against a throwaway Rust hub and iOS 26 Simulator. Verify no preview sync, 1,202 ordered rows including oversize handling, correct activity and no attention, phone archive/rename, stable prefix on append to 1,204, and deletion of only synthetic data.
- [x] Exercise the packaged coordinator with the loopback hub and paired simulator where feasible. Separate packaging, real provider and fixture evidence. Report the absence of a physical phone. Never enroll or erase a personal device. Confirm teardown on success and failure.

## 5. Review and ship

- [x] Record findings, actual scope, reproduction commands, build and timing evidence, blockers and remaining risks in `docs/verification/2026-12-17-session-import-release-audit.md`. Update `docs/compatibility.md`, `docs/milestones.md` and decisions for material changes. Run `swift format lint --strict --recursive Sources Tests Apps Package.swift`, `Scripts/docs-index.sh --check` and `git diff --check`.
- [ ] Review the full diff against main. Keep test data, binaries and local paths out of the PR. Push the audit branch, open a PR against main and verify each applicable check on the latest SHA. Investigate failures and rerun. Merge only the verified green head. Confirm the merge commit on main and check the post-merge run. State any independent release blocker explicitly.
