## 2026-12-17: Session import release audit

The [test plan](../superpowers/plans/2026-12-17-session-import-release-audit.md) was reviewed before execution. The review added an explicit PostgreSQL prerequisite, signing and submission boundaries, separate list and preview measurements, a PID and epoch check before app launch, and separate evidence for keyboard, composition and speech.

### Scope and baseline

Started from [959b1397](https://github.com/cacheplane/b4app/commit/959b13972b914b6ed9e9438aedc5dbc748222f6d). All ten jobs in the [post-merge run](https://github.com/cacheplane/b4app/actions/runs/50213368766) passed. Test host used macOS 26.5, Xcode 26.6, bundled PostgreSQL 17.11.0, Codex CLI 0.178.0 and Claude Code 2.1.282. All tests used disposable projects, accounts and runtime directories. The live providers used existing CLI sign-ins with API key overrides removed.

### Audit results

| Boundary | Reproduction and outcome |
| --- | --- |
| Index pagination | A page that reached 100, overflowed and then repeated two retained IDs lost the active writer and conflicting folder evidence. The reader now finishes the received page, retains at most 100 IDs and requests no extra page. |
| Folder identity | Two different UTF-8 spellings of the same rendered path compared equal for duplicate detection and operation replay. Both checks now require the same bytes, consistent with the reviewed path. |
| Metadata and excerpts | A synthetic credential assignment passed through the coordinator in a native title. Leading zero-width joiners hid JSON and joiner-only text from the preview checks. The coordinator screens discovery titles before encoding. Excerpts screen without joiners while keeping composed emoji for display. This filter cannot identify every sensitive fact in prose. |
| Guarded response | A returned thread with a missing or different path, a tombstone or an empty ID could consume the operation and start opening. These responses now keep the original operation in Check Status. There is no automatic retry or navigation. |
| Scale and account changes | A 1,200-session library across 24 projects returned the exact newest 100 with a partial-result flag. A login change between delayed scope checks discarded the preview. |
| Ownership and failure recovery | Reviewed the commit boundary, account and profile checks, interrupted submissions, stale selection, cancellation, duplicate adoption, writer release, rollback, cache recovery, archive and tombstone behavior. The focused suites exercise these paths using fixtures. |

The new regression tests reproduced the first four failures before the fixes. The changes preserve the existing import, discovery and preview protocols. No storage or hub schema changed.

### Local verification

- Ran the focused Swift filter from the plan with parallelization width 8. All 206 tests in 16 suites passed on the final run, including 200 distinct results across two providers with 100 same-leaf project names, matching by provider and session, fuzzy search, and independent source ordering.
- In the hosted Mac flow, measured from Show Sessions until a selected row was in the accessibility tree, then from provider selection to the matching preview. Recents used a wide light window and Projects a compact dark window. These single samples include scheduling and fixture startup, so they are unsuitable as latency targets.

| Fixture run | Recents list | Recents preview | Projects list | Projects preview |
| --- | ---: | ---: | ---: | ---: |
| First focused run | 1.75 s | 0.94 s | 1.12 s | 0.72 s |
| Concurrent package build and Simulator boot | 8.22 s | 5.36 s | 2.22 s | 1.77 s |
| Browser and hosted journeys alone | 0.86 s | 0.63 s | 0.46 s | 0.59 s |
| Final focused suite | 0.79 s | 0.85 s | 0.68 s | 0.74 s |

The isolated browser run passed all 27 tests. An added failure-injection test simulates an unavailable source during refresh. It checks that stale rows disappear and explicit Retry restores the query, mode, provider and selection without sending an import. Strict Swift formatting, whitespace checks and 38 Python tests passed.

### Live providers and signed package

Ran both cases in `ThreadImportLiveTests` with all four switches in the plan. Both passed in 65.75 seconds total. Each refused a held writer with `native_session_busy` and zero committed threads. After release, discovery, preview, guarded adoption, restart, continuation, repeated reconciliation and recovery passed.

The Developer ID beta Release 0.1.0 passed both provisioning checks and `codesign --verify --deep --strict`. ZIP SHA-256 `c1d9788ac03b6ac55bb303636da5743aa0c9cb073d2ccf2b6853679ec6b8edf4`. Kept local by request with `B4APP_SKIP_NOTARIZE=1`. Gatekeeper reported an unnotarized Developer ID. No upload, stapling or distribution.

Used the beta's bundled coordinator and PostgreSQL with a seeded isolated workspace. An installed beta was already running, so the signed run used the local socket and did not control the installed app. Started a fresh native session for each provider with a distinct random word. Rechecked the coordinator PID, epoch, preview capability and import guard. Discovery returned one candidate per expected ID and original directory. Exact two-message previews took 2.14 s for Codex and 1.07 and 1.24 s for Claude Code. The workspace stayed empty through preview.

After adoption and restart both owners matched, each with two messages and no local turn. Asking for the word without including it again returned exact recall. After a second restart the first discovery read returned `endpoint_unavailable` during concurrent build and simulator activity. Its cause was not established. A read-only retry confirmed the same owners, directories, provider IDs, workspace IDs and turn IDs, four messages and one completed turn per session. No write was repeated. A second empty workspace recovered both latest pairs directly from the native histories without adoption. The isolated processes exited and the new Codex thread was archived. Claude Code retains its test history.

### Packaged Mac interface

The local ad hoc Release 0.1.0 passed strict signature verification. ZIP SHA-256 `e2532a830aba21405cdc73626d708cb5a61fbb9bffc6f99e38d50e860930d22b`. Both builds used the product sources in `16d96e64`. The visible test used two additional disposable native sessions and the same PID and account isolation. Socket previews took 1.12 s for Codex and 0.46 s for Claude Code.

- Opened the palette with ⇧⌘P and chose Import Session. Checked the consent screen and Recents with All selected. The combined library showed 111+ results. Searched for each unique test folder and verified the prompt and reply in the accessibility tree.
- Reviewed Codex in Recents. ⌘Return could not bypass hidden consequences. After ⌘D, plain Return left review open and ⌘Return imported. Reviewed Claude Code in Projects with ⌘2. Escape preserved the chosen result and search. Re-entered review, revealed the details and confirmed with the keyboard.
- Both rows read “Quiet, Read” and the two original messages were accessible. Restarted the app and coordinator together. Both process IDs and the coordinator epoch changed. Confirmed matching owners, original folders, two messages and zero new turns. Sent a blind recall question once through each Mac composer. Both returned their exact distinct words.
- Restarted both processes again. Checked the same workspace, native and turn IDs, one completed turn and four messages on both sides of reconciliation. Both visible transcripts still contained the correct answer. Turned off previews and verified that the provider filter survived a round trip through Projects and Recents. An imported result offered Open Thread. Opening it left exactly two threads. A new workspace recovered both latest exchanges with no adoption. Stopped test processes and archived the new Codex thread.
- The hosted tests exercised marked text and blocked premature submission. This run used the accessibility tree and keyboard, without changing the desktop input source or enabling system-wide speech. Actual Japanese IME and VoiceOver speech have [earlier packaged evidence](2026-12-16-packaged-session-import.md) and were not repeated on these binaries.

### Paired devices

Ran `python3 Scripts/test-import-sync.py` and `python3 Scripts/test-import-sync.py --app "dist/Agent Workspace (Beta).app"` on the same source. Each used a separate loopback Rust hub, disposable PostgreSQL cluster, synthetic Claude history, and real mirror and sync code on a temporary iPhone 17 Simulator running iOS 26.5. The signed coordinator authenticated with a throwaway enrollment, verified the matching process before use and signed out. The ordinary run used an in-memory secret store.

The first run exposed a test race. The phone verified all 1,204 rows and deleted the thread before the Mac read its updated activity. The phone now waits for the Mac to finish those assertions before deleting. Both modes then passed. Each verified an empty phone after preview, 1,202 ordered items including oversize handling, quiet activity with messages and no local turn, no badge, a phone rename and archive visible on the Mac, stable item IDs through the append to 1,204 and removal on both sides. The default run also checked database change counts and native fixture cleanup. The runner removed the test simulators. No physical device was connected. This gate does not exercise the phone UI or pair real provider history with a hosted service.
