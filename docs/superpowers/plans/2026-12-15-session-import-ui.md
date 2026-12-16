# Session Import UI Implementation Plan

**Execution record** — See [Mac session review and private previews](../../verification/2026-12-15-session-import-ui.md) for commands, measured results and remaining release checks. The live probes run inside ThreadImportLiveTests. SessionBrowserTests groups the model tests, and ImportJourneyTests exercises hosted controls. This checklist retains the proposed test and commit breakdown for reference.

> **For agentic workers** — Use the required skill @superpowers:subagent-driven-development (recommended) or @superpowers:executing-plans to implement this plan task by task. Track steps with checkboxes (`- [ ]`).

**Goal** — Enable a signed-in Mac user to recognize, review, import and continue one existing local Codex or Claude Code session.

**Architecture** — Keep discovery metadata-only. Add an independently negotiated, disposable selected-session reader behind the coordinator, then compose discovery, preview and existing guarded import in a sheet-scoped SwiftUI model. WorkspaceClient remains the sole UI boundary.

**Tech stack** — Swift 6, Foundation, Observation, SwiftUI for macOS, Swift Testing, local socket transport, provider fixtures, PostgreSQL-backed coordinator harnesses and opt-in native runtimes.

---

[Design and acceptance criteria](../specs/2026-12-15-session-import-ui-design.md) · [Previous import plan](2026-12-15-stable-session-import.md) · [Discovery baseline](../../verification/2026-12-15-live-session-discovery.md)

## Delivery order and verification rules

Base this work on the discovery foundation in PR #321 (`dd683795` here). Before implementation integrate the merged equivalent and check intervening changes, particularly background tasks, protocol method switches, the command catalog and socket shutdown. Preserve their behavior. The existing live result only establishes discovery and import. **Read-only excerpts before first resume are unproven.**

| Reviewable change | Tasks | Exit condition |
| --- | --- | --- |
| A. Selected-session preview | 1–6 | Both readers are bounded and independently tested. Only the local account gate can return excerpts. Capability is advertised only when wired. |
| B. Mac browser and inline review | 7–12 | All fixture paths work through the existing command and window navigation paths. An older guarded coordinator remains usable without previews. |
| C. Qualification | 13–14 | Both live previews and continuation, paired-device evidence, layout and release checks recorded. |

A and B can be developed against the typed contract after Task 2. Gate shipping the complete feature on C. If a runtime blocks a safe read, keep its explicit fallback and record the blocker. Do not label both providers preview-capable based on one passing.

Paths below are relative to the checkout. A directory named in a file list prefixes each following basename in that list. Package tests use Swift Testing. The Mac UI smoke target uses XCTest and XCUIApplication. Work test-first in each checkbox group. For each task run its listed focused command after adding the failing case, verify the intended failure, then rerun after implementation. Require passing assertions and at least one expected test. Before each commit run `swift format lint --strict --recursive Sources Tests Apps Package.swift`, `git diff --check`, stage only the listed changes with `git add --` followed by their explicit paths and inspect `git diff --cached --check`. Commit subjects below are suggestions. Keep unverified or failing test probes out of production behavior.

### Task 1 — Establish what the runtimes can read safely

**Files** — Add `Tests/CodexAdapterTests/CodexPreviewProbeTests.swift` and `Tests/ClaudeAdapterTests/ClaudePreviewProbeTests.swift`. Refer to `Tests/CoordinatorTests/ThreadImportLiveTests.swift`, `Sources/CodexAdapter/CodexProtocol.swift`, `Sources/ClaudeAdapter/ClaudeEvents.swift` and `docs/compatibility.md`.

- [x] Run `./Scripts/fetch-postgres.sh`, `swift build` and `swift test --filter 'SessionDiscoveryTests|ThreadImportTests'` on a supported Mac. Capture baseline failures separately. Verify `git status --short`. Keep ordinary tests free of live flags.
- [x] Add gated probes for fresh, disposable sessions under unique temporary folders. Require both the matching provider live flag and `B4APP_LIVE_PREVIEW=1`. Use a harmless random marker and a known short answer, delete only test-owned resources. Never dump replies, auth status, raw transcript or indexes. Record versions, boolean assertions, shapes and byte counts only. Keep probes test-only using the fixed test session, before any writer test or resume.
- [x] For Codex assert account identity, returned ID, cwd and inactive state via `thread/read` with turns excluded. Request `thread/turns/list` full descending for that ID on the fresh server. Prove ordering with two distinct finished turns, and confirm exact fields for final vs commentary messages. Verify a writer can subsequently acquire the session. If this requires loading or resume, stop this reader at unavailable, retain the negative finding and investigate a supported read-only API before enabling it.
- [x] For Claude Code confirm the real root and one main transcript, typed text shapes, role, cwd, session ID, message UUID and parent chain, and final newline. Check a tool round trip does not turn tool output into a user request. Validate final-answer selection and the rule for when branch ancestry is unknowable.
- [ ] Run each probe with `B4APP_LIVE_PREVIEW=1 B4APP_LIVE_CODEX=1 swift test --filter CodexPreviewProbeTests` and `B4APP_LIVE_PREVIEW=1 B4APP_LIVE_CLAUDE=1 swift test --filter ClaudePreviewProbeTests` using authenticated disposable test profiles. These calls can incur real usage. Without credentials mark this gate blocked, continue with fixtures and withhold the unsupported path. Reproduce only the minimal observed structure with synthetic text.
- [ ] Commit with `git commit -m "test: qualify read-only session preview sources"`.

### Task 2 — Define a backward-compatible local contract

**Files** — Add `Sources/WorkspaceProtocol/SessionPreview.swift` and `Tests/WorkspaceProtocolTests/SessionPreviewTests.swift`. Edit `Sources/WorkspaceProtocol/Commands.swift`, `Sources/WorkspaceProtocol/Envelopes.swift`, `Sources/WorkspaceClient/WorkspaceClient.swift`, `Sources/Coordinator/Router.swift`, `Sources/WorkspaceMirror/MirrorTransport.swift`, `Tests/WorkspaceClientTests/ClientTests.swift`, `Tests/WorkspaceMirrorTests/MirrorTransportTests.swift`.

- [ ] Write round trips for a pair, user only, unavailable and truncated text. Reject half-populated, empty, mismatched, oversize and unknown variants on decode. Old hello decodes nil. New hello includes optional `sessionPreviewVersion`. Check `Method.threadPreview.isMutation == false`, no relay mapping, and a phone request fails locally. Send an unknown capability version to a client and prove it emits no preview command.
- [x] Add `thread.preview` and an independent `SessionPreviewing` adapter protocol. Use this contract skeleton with public initializers, explicit wire tags, validated decoding, Equatable and safe debug descriptions. Keep raw records, generic metadata dictionaries and secrets out.

```swift
public enum ThreadPreview: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let connectionId: String
    public let nativeSessionId: String
    public let workingDirectory: String
    public let expectedAccountId: String
    public let expectedProfileRevision: Int
    public let expectedNativeScope: String
  }
  public struct Excerpt: Codable, Sendable, Equatable {
    public let text: String
    public let truncated: Bool
  }
  public enum Result: Codable, Sendable, Equatable {
    case available(user: Excerpt, assistant: Excerpt?)
    case unavailable
  }
  public static let method = Method.threadPreview
}

public protocol SessionPreviewing: Sendable {
  func previewSession(_ ref: NativeSessionRef) async throws -> ThreadPreview.Result
}
```

- [x] Encode a flat object with `status` equal to `available` or `unavailable`, using `user` and optional `assistant` only for available. Add `SessionPreviewBudget` for limits in the design. Do not change ThreadDiscover or ThreadImport DTOs or bump guarded import v1.
- [x] Add the new case to every exhaustive switch. In Router require account, exclude from completed operations **before lookup and insert**, reject operation IDs and return unsupported until Task 6. Keep the hello capability unset on the server. Mirror rejects like discovery. Apply a same-client hello check in WorkspaceClient before encoding, leaving existing guarded-import checks intact.
- [ ] Run `swift test --filter 'SessionPreviewTests|ConversationCommandTests|ClientTests|MirrorTransportTests'`. Commit with `git commit -m "feat: define the local session preview contract"`.

### Task 3 — Put privacy and byte limits before rendering

**Files** — Add `Sources/WorkspaceProtocol/PreviewText.swift`, `Tests/WorkspaceProtocolTests/PreviewTextTests.swift`. Edit `Sources/WorkspacePlatform/StreamingProcess.swift`, `Sources/CodexAdapter/CodexAppServer.swift`, `Sources/CodexAdapter/JSONRPC.swift`, `Tests/WorkspacePlatformTests/StreamingProcessTests.swift`, `Tests/CodexAdapterTests/CodexAppServerTests.swift`.

- [ ] Test nil or blank, decomposed characters, flags and combined emoji, huge combining sequences, embedded controls and bidi overrides. Include synthetic credential markers spanning the truncation point, private key headers, authentication headers, provider token formats and credential assignments. Assert refusal of a suspicious pair, no leakage via errors, debug descriptions or fallback names. Validate the **encoded** result after JSON escaping.
- [x] Implement a shared plain-text policy. Reject unsafe credential patterns on the entire eligible source before shortening. Normalize line breaks and whitespace, strip unsafe controls, keep text inert. Use this clipping loop after screening. For a nonempty source that cannot fit even one grapheme, omit it. Drop the pair on unsafe user text. Never substitute an earlier turn.

```swift
func clipped(_ clean: String) -> (String, Bool)? {
  var output = ""
  var count = 0
  var bytes = 0
  for character in clean {
    let width = String(character).utf8.count
    if count == 240 || bytes + width > 1024 {
      return output.isEmpty ? nil : (output, true)
    }
    output.append(character)
    count += 1
    bytes += width
  }
  return output.isEmpty ? nil : (output, false)
}
```

- [ ] Test blocked endless stdout, an oversized unterminated frame, many small frames and noisy stderr. Add an opt-in preview limit at the streaming process stdout producer, before AsyncStream enqueue, with synchronized accounting and a one-shot overflow signal. Count handshake and notifications toward 2 MiB. Stop forwarding bytes on overflow, finish the stream, terminate the isolated child and resolve outstanding requests once. Bound and discard its stderr, including the early buffer. Preserve other callers’ defaults.
- [x] Plumb that mode through the disposable server. Fail closed on invalid UTF-8, malformed framing and unexpected requests. Do not append raw lines to `RpcDecoder.invalidLines` or return native error data in this mode. Check no regression for ordinary streaming and existing large history reads.
- [ ] Run `swift test --filter 'PreviewTextTests|StreamingProcessTests|CodexAppServerTests'`. Commit with `git commit -m "feat: bound and sanitize selected conversation excerpts"`.

### Task 4 — Implement the Codex reader

**Files** — Add `Sources/CodexAdapter/CodexSessionPreview.swift` and `Tests/CodexAdapterTests/CodexSessionPreviewTests.swift`. Edit `Sources/CodexAdapter/CodexAdapter.swift`, `Sources/CodexAdapter/CodexProtocol.swift` and `Tests/CodexAdapterTests/Fixtures/fake-codex.py`.

- [ ] Extend the fake with a mode that rejects every unexpected method, including resume, start, fork, send, or a second page. Count method names only. Test tool calls, final and commentary messages, missing assistant, mismatched thread, active state, account flip, oversized frame, child exit and cancellation.
- [x] Reuse the fresh executable/version inspection and isolated server lifecycle from `discoverSessions`. Include inspection and cleanup cancellation in one deadline. Validate account on both sides of the read, thread ID, original canonical directory using `checkImportDirectory`, and provider state before and after. Do not touch the live adapter’s loaded threads. If a supported runtime cannot provide these checks, return unavailable without resume.
- [ ] Add a separate request builder. Keep the importer’s ascending full-history pagination unchanged.

```swift
static func previewTurns(_ id: String) -> JSONValue {
  ["threadId": .string(id), "itemsView": "full",
   "sortDirection": "desc", "limit": 8]
}
```

- [x] Enforce eight or fewer unique full turns via `CodexProtocol.isFullTurn`, recognized completion state and validated order. Inspect only the newest attributable turn. Use the last real `userMessage` text blocks and subsequent final `agentMessage` in native item order. Omit commentary, tools, collaboration, hidden context and reasoning. Ambiguous ordering or interrupted/failed latest work gives unavailable, active gives the busy reason. Test an older valid pair cannot fill a missing latest answer. Run the shared policy before returning.
- [ ] Run `swift test --filter 'CodexSessionPreviewTests|CodexSessionDiscoveryTests|CodexAppServerTests'`. Commit with `git commit -m "feat: read a bounded final exchange from the native server"`.

### Task 5 — Implement the Claude Code reader

**Files** — Add `Sources/ClaudeAdapter/ClaudeSessionPreview.swift`, `Sources/ClaudeAdapter/ClaudeTranscriptAccess.swift`, `Tests/ClaudeAdapterTests/ClaudeSessionPreviewTests.swift`. Edit `Sources/ClaudeAdapter/ClaudeAdapter.swift`, `Sources/ClaudeAdapter/ClaudeSessionDiscovery.swift` and `Tests/ClaudeAdapterTests/Fixtures/fake-claude.py`.

- [ ] Build synthetic regular files using the discovery tests’ temporary projects tree. Cover a long prefix, a cut UTF-8 record, trailing partial JSON, overlong records, text arrays and string users, tool-only tail, duplicate UUIDs, forks, summaries, meta and sidechain rows. Add same ID in different projects, live PID, symlink, FIFO, changed inode, truncated file, permissions failures, account changes and cancellation.
- [x] Extract the descriptor-safe primitives without altering discovery semantics. Check projects root with `ClaudeAuth` before and after. Verify unique direct filename by directory descriptors and bounded lookup in each project, no recent-list shortcut. Respect 10,000 entries and 1,024 registrations. Reject unsafe IDs, unreadable or ambiguous locations, nonregular or multiply linked files, changed descriptor or name, live writer and conflicting scope or directory. Reuse `ClaudeWriterRegistration`. Close all descriptors on all exits.
- [x] Read a maximum 64 KiB header and 256 KiB tail using positional reads off the service actor. Avoid reading overlap twice. Include the boundary newline in the budget or discard the leading fragment. Verify identity in the header and relevant records, check file metadata again at the end. Never call `importedSource`, project child transcripts or start a conversation.
- [x] Parse bounded newline-delimited records with a 64 KiB line cap. Follow the observed main-branch parent chain in reverse, detect cycles and ambiguous tips. Locate the last human request and its final assistant text. Tool-result-only user records can bridge ancestry but never contribute text. Reject unproven ancestry, mismatched roles and session or cwd ambiguity. Allow a verified user without a reply. Do not search back past an invalid latest request. Apply shared text policy.
- [ ] Run `swift test --filter 'ClaudeSessionPreviewTests|ClaudeSessionDiscoveryTests|ClaudeSubAgentHistoryTests'`. Commit with `git commit -m "feat: read a verified conversation tail from the projects directory"`.

### Task 6 — Gate the selected read in the coordinator

**Files** — Add `Sources/Coordinator/SessionPreview.swift` and `Tests/CoordinatorTests/SessionPreviewTests.swift`. Edit `Sources/Coordinator/{Router,SessionService,SessionDiscovery,SocketServer}.swift`, `Tests/CoordinatorTests/{SessionDiscoveryTests,AccountManagerTests,ThreadImportSyncTests}.swift`.

- [ ] Mirror the existing account-switch and discovery isolation tests. Verify rejected callers, invalid IDs, stale revisions, changed target or scope, ineligible kind, missing or changed path, ownership acquired during the read, deleted owner, busy writer, cancellation, timeout and teardown. Use a delayed fake reader and barriers. Assert exactly one dispose under every race.
- [x] In the router compare `expectedAccountId` with `scope.account.id` before dispatch. Require the same account gate still open on return. Validate the connection and all three mandatory guards in the service, sharing `importConnection` and `importScope`. Require a nonempty ID matching `[A-Za-z0-9_-]+` up to 256 bytes, an existing canonical absolute directory up to 4,096 bytes free of controls, and no workspace owner. Only the runtime can verify native association. Do filesystem work off the session actor.
- [x] Reserve the read slot synchronously before the first suspension, counting pending scans and previews. Reject a second preview, same-connection overlap, or third overall read with a fixed `preview_busy` or `discovery_busy` reason. Support different connections concurrently. Use a fresh adapter, cast to `SessionPreviewing`, run against a checked `NativeSessionRef`, never subscribe to events. Stop and drain the reader like `SessionScan.stop()`, including on scope shutdown. Protect slot release with a unique token.
- [x] Race the three-second budget against the worker. Propagate cancellation and dispose even on a blocked read. Hold the slot through cleanup. Re-read connection and owner **after** native work and cleanup before returning. Never let cancellation or timeout swallow a known identity or ownership rejection. Reject nonmatching cwd or a changed source. Map provider errors to fixed categories, discard raw details. Return unavailable for an unprovable pair or budget overflow and enforce the encoded result ceiling.
- [ ] Assert no changes to threads, turns, display items, environments, binding, sync log, workspace event sequence or relay, even on errors. Use a repeated envelope operation ID to verify the router cannot cache or replay a preview. Set `sessionPreviewVersion: 1` in the local hello only when dispatch and both readers are wired. Test pending adoption wins ownership and a pre-adoption preview never writes a snapshot.
- [ ] Run `swift test --filter 'SessionPreviewTests|SessionDiscoveryTests|ThreadImportTests|AccountManagerTests'` and `swift build`. Commit with `git commit -m "feat: isolate selected session reads behind the account gate"`.

### Task 7 — Build deterministic Recents, Projects and Quick Open

**Files** — Add `Sources/WorkspaceUI/SessionImport/{ImportCatalog,ImportSearch}.swift`, `Tests/WorkspaceUITests/{ImportCatalogTests,ImportSearchTests}.swift`. Reuse `Sources/WorkspaceUI/Palette/FuzzyMatch.swift`. All new UI types and tests in this plan are macOS-only.

- [ ] Start with fixtures for two providers and multiple connections. Include same IDs across profiles, duplicate rows within one source, equal instants with different offsets, nil timestamps, local midnight, DST, missing and identical folder basenames, shared folders, unavailable sources and all seven candidate states.
- [x] Model the source key and an immutable row. Keep scan generation and scope out of the stable row identity, but include them in fetch/review guards. Index only sanitized metadata. Keep full canonical path identity by UTF-8 bytes if exact path spelling matters. Display only safe connection label and provider. Use an injected calendar, time zone and now. Test input permutation gives the same sections, counts and stable tie breaks.

```swift
struct ImportKey: Hashable, Sendable {
  let connectionID: String
  let nativeID: String
}

enum ProviderFilter: Equatable {
  case all, codex, claude
  func includes(_ kind: ConnectionKind) -> Bool {
    switch self {
    case .all: return kind == .codex || kind == .claude
    case .codex: return kind == .codex
    case .claude: return kind == .claude
    }
  }
}
```

- [x] Implement one projection from per-connection pages. Validate returned connection ID and revision before installing a page. Replace by source, never append a retry. Group by canonical folder, compute minimal unique parent suffixes, show a no-folder group and retain an empty selected project. Keep provider totals independent of search. Include a partial marker for incomplete counts.
- [x] Implement exact hidden-ID matching and anchored literal `codex resume <id>` / `claude --resume <id>` parsing on already discovered rows. Cap input before matching, reject multiline, flags, shell syntax and unrecognized commands, clear pasted command text after resolving. Never infer a provider for ambiguous raw IDs. Use `FuzzyMatch.terms` and `score` over prepared title, provider, label and path text. Prefer exact identity, then project grouping and direct before fuzzy matches. Never search excerpts. Verify no provider requests on query edits.
- [ ] Run `swift test --filter 'ImportCatalogTests|ImportSearchTests|PaletteTests'`. Commit with `git commit -m "feat: project local sessions into recents and searchable folders"`.

### Task 8 — Own sheet lifetime and independent discovery

**Files** — Add `Sources/WorkspaceUI/SessionImport/{ImportBrowserModel,ImportClient}.swift`, `Tests/WorkspaceUITests/{ImportBrowserTests,ImportClientTests,ImportTestSupport}.swift`. Read `Apps/macOS/B4App/B4AppMac.swift` and `Sources/WorkspaceUI/SignIn/AccountState.swift` for the existing side transport and bounded hello pattern.

- [ ] Build test clients using scripted WorkspaceTransport responses, controllable continuations and clock injection. Model slow first source, faster second, disconnection, repeated refresh, no eligible source, skipped rows, stale account, profile switch, old hello, and a never-arriving hello. Verify no work before Show Sessions, no scan of deselected sources and no blocking of primary-client commands.
- [x] Use `@MainActor @Observable` for the sheet model. Inject current account ID, generations, selected connection snapshots, an async client factory, clock and a successful-open callback. Store only safe view data. Capture a unique sheet nonce. Keep the source choice step and browsing state separate. Fresh browser defaults are Recents, All, empty search, no review, no edited names. Keep preview visibility in sheet memory only.
- [x] Construct short-lived WorkspaceClient instances from `WorkspaceModel.sideTransportProvider`. Reuse the five-second hello pattern that **closes** the client on timeout, since cancelling a continuation wait alone does not release it. Compare `AccountStatus` on that client to the captured account before reading and on receipt of discovery. Compare the current model account, generation, source target, scope, revision and eligibility after each await. Also compare coordinator epoch against the workspace hello. Close each client on success, cancellation, error and timeout. Use a serial fallback on the existing client only for explicitly injected test configurations.
- [x] Schedule at most two discovery requests in parallel on different connections using separate side clients. Use the existing 15 s request timeout for the 10 s server scan. Keep a bounded queue for further profiles. Publish individual results as they finish. Never clear successful peers on failure. On source refresh remove its old results from actionable selection, retain a restoration key and scroll position, and ignore older generations. After any interaction stop auto-selecting late arrivals. Provide per-source retry and retry a saturated slot once after a short backoff.
- [ ] Test view switching, provider retention, project drill-in, search anchor restoration and selected source disappearance. Store the active filter independently from the pre-search anchor. Account or link changes invalidate all browse generations immediately and discard local content. On a lost pending import retain only the minimum same-account reconciliation data described in Task 10.
- [ ] Run `swift test --filter 'ImportBrowserTests|ImportClientTests|LinkReconnectTests'`. Commit with `git commit -m "feat: load independent session sources for one import sheet"`.

### Task 9 — Fetch selected previews and bind review to one row

**Files** — Add `Sources/WorkspaceUI/SessionImport/{ImportPreview,ImportReview}.swift`, `Tests/WorkspaceUITests/{ImportPreviewTests,ImportReviewTests}.swift`. Edit `Sources/WorkspaceUI/SessionImport/{ImportClient,ImportBrowserModel}.swift`.

- [ ] Prove A → B → A rejects the first response, rapid arrow navigation performs one read, hidden or unsupported previews perform zero reads and no errors expose content. Include sign-out, sheet closure, disconnect, review while loading, two active discovery clients, owner changes and late responses after hiding.
- [x] Increment an excerpt generation and clear text **before** debounce. Use a single consumer, one active request and one replaceable trailing key. Defer until a source read slot is free. Cancel the superseded wait and close its disposable client. Bound the UI read to four seconds including connection setup. Retry surface saturation at most once inside the budget. Never poll or block Review. Check version 1 on that client and send the six required fields. No operation ID. Ignore text after review, including on successful late delivery.
- [x] Model a review value containing the row key, directory, guards, source generation, visible environment and folder facts, default name and a frozen safe excerpt. Discard the preview buffer when taking ownership of the frozen excerpt. Clear both on hide. Keep per-key names separately. Prevent stale source, owner, account, selected-key or observed environment changes from retaining confirmation. Require a new review after leaving a row. Maintain selection across view changes for an identical source.
- [ ] Test sanitized title fallback, blank, trimmed, multiline and overlength names, duplicate timestamps and earlier title retention. Test that copy includes soft failure, previous-login caveat, additional directories, signed-in devices, deletion of original and archive alternative. Ensure unsafe titles are neither searchable nor reintroduced through the default name.
- [ ] Run `swift test --filter 'ImportPreviewTests|ImportReviewTests|ImportBrowserTests'`. Commit with `git commit -m "feat: scope conversation previews and inline review to the selection"`.

### Task 10 — Make confirmation idempotent and recovery honest

**Files** — Add `Sources/WorkspaceUI/SessionImport/ImportSubmission.swift`, `Tests/WorkspaceUITests/ImportSubmissionTests.swift`. Edit `Sources/WorkspaceUI/SessionImport/{ImportBrowserModel,ImportClient}.swift`. Extend `Tests/CoordinatorTests/ThreadImportTests.swift` only if existing replay and tombstone cases are insufficient.

- [ ] Test double submission, name edit after confirmation, unguarded hello, account change during hello, different operation parameters, busy, malformed history, timeout before/after commit, lost reply, duplicate, tombstone and a read failure after success. Assert one submitted intent, exact parameters, no silent retry and no discarded draft.
- [x] Build a frozen intent before the first suspension, with one lowercase UUID. Validate current review facts and guard capability on the client performing the mutation. Preserve the client’s existing guarded-import check. Use the following guarded call in the submitter.

```swift
func submit(
  _ selection: ThreadPreview.Params, title: String?, operationID: String,
  client: WorkspaceClient
) async throws -> ThreadImport.Result {
  let hello = try await client.ready()
  guard hello.guardedSessionImportVersion == 1 else {
    throw WorkspaceError(.incompatibleVersion, "Update the coordinator to import sessions.")
  }
  let params = ThreadImport.Params(
    connectionId: selection.connectionId, nativeSessionId: selection.nativeSessionId,
    workingDirectory: selection.workingDirectory, title: title,
    expectedAccountId: selection.expectedAccountId,
    expectedProfileRevision: selection.expectedProfileRevision,
    expectedNativeScope: selection.expectedNativeScope)
  return try await client.request(
    ThreadImport.self, params,
    options: RequestOptions(operationId: operationID, timeout: .seconds(120)))
}
```

- [x] Invoke only after bounded ready and validation. Model transitions as browsing → reviewing → submitting → committed → opening. Failure branches are rejected, unknown outcome and committed-but-unopened. While submitting disable all state-changing actions and interactive dismissal. Allow normal app/account teardown. Block stale completions from navigating or restoring excerpts.
- [x] Map typed reasons `native_session_busy`, `already_imported`, `previously_deleted`, `native_session_archived` and `incomplete_history` to fixed design remedies. Never render raw provider errors or blindly open an error-supplied ID. For a disconnected submission, preserve only the unresolved intent in memory and enable Check Status after a fresh hello and revalidation of the same account and connection. Explicit dismissal, logout, scope replacement or application exit purges it. Recheck current ownership by workspace ID, native ID and connection, including archived records and deletion. Definitive busy offers Try Again with revalidation. Lost reply offers Check Status. If inconclusive, allow explicit identical intent replay with the same UUID and guards after revalidation. Changing scope discards replay. A new edited intent awaits definitive resolution.
- [ ] Run `swift test --filter 'ImportSubmissionTests|ThreadImportTests|ClientTests'`. Commit with `git commit -m "feat: confirm one reviewed session and reconcile uncertain imports"`.

### Task 11 — Integrate the Mac command, sheet and panes

**Files** — Add `Sources/WorkspaceUI/SessionImport/{ImportSheet,ImportSourcesView,ImportResultsView,ImportInspector,ImportFooter}.swift`, `Sources/WorkspaceUI/WorkspaceModel+SessionImport.swift` and `Tests/WorkspaceUITests/ImportPresentationTests.swift`. Edit `Apps/macOS/B4App/B4AppMac.swift`, `Sources/WorkspaceUI/{WorkspaceRootView,WorkspaceModel}.swift`, `Sources/WorkspaceUI/Palette/CommandCatalog.swift` and `Tests/WorkspaceUITests/PaletteTests.swift`. Check `Sources/WorkspaceUI/Palette/PaletteModel.swift` for target filtering and dismissal.

- [ ] Write failing command tests for signed-out state, disconnected workspace, palette invocation, disabled reentry, returning focus on Cancel and no iOS or slash command. Define `CommandID.importSession` with `workspace.importSession`, “Import Session”, system symbol `square.and.arrow.down`, aliases for resume and terminal, and no new shortcut. Add to Mac workspace commands, availability and execution. Append to the File command group after New Thread. Match the current menu’s ellipsis convention.
- [x] Store an optional identifiable sheet owner on WorkspaceModel under the Mac guard. Present from the Mac branch of WorkspaceRootView with existing theme/environment injection. Route File and palette through the same action and dismiss the palette before sheet presentation. Ensure one presenter in the active window even though the Mac shares its model across WindowGroup scenes. On dismissal, logout or `forgetWorkspace()` purge the sheet owner, including unresolved requests. On transient connection loss close every side client, discard rows, review and previews and invalidate late completions. For an in-flight submission preserve only the unresolved UUID, original submitted parameters and required account/connection checks in the owner across view remounts. Do not treat a transport-driven disappearance as user dismissal. Keep the reconciliation screen inert until a fresh same-account connection passes guard checks. Never restore the excerpts. Test modal conflict and re-entry.
- [x] Implement connection choice and the pre-read preview switch. Show disabled sources with remedies. Prevent empty submission. Provide Settings and Cancel. Keep Show Sessions distinct from filtering already-read providers. Include progress and retry per source, partial-result disclosure and an empty state for no sessions, filtered results or missing permissions.
- [x] Implement the layout from the design diagrams using native controls and the app’s theme. Separate views for rows and folders, an inspector with safe plain text via `Text(verbatim:)`, and a fixed footer. Use stable list identities, existing provider art, clear path/time disambiguation, original and edited title, visible selected state, labels and status symbols. No automatic link previews or plug-in content. At narrow widths keep the folder rail horizontally accessible and selected folder in view.
- [x] Wire keyboard focus, command-F and IME routing. Keep typing out of search while editing a name. Make Escape unwind a single layer. Rename with the pencil or text field. Render the four consequences and account reminder from the spec. Reset the “consequences visible” check when source or layout changes. For a short inspector track the last warning’s visibility in its scroll viewport, enable confirmation when reached and offer a keyboard-accessible scroll-to-details action. Never depend on color or pointer hover alone.
- [x] Keep the footer in place through Preview, Review, Pending, Busy and Unknown. Disable implicit default activation of the confirmation button. Prevent click-through when replacing Review with Import Session, including double-clicks, and make ⌘Return obey the same state and visibility guards. Block repeated key events, permit explicit accessibility button activation. Test changing selection while reviewing, busy retry, metadata fallback and disabled actions using keyboard and VoiceOver.
- [ ] Run `swift test --filter 'ImportPresentationTests|PaletteTests|MacTopBarTests'`, `./Scripts/generate-project.sh` and `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'`. Expect one menu item, the same palette action and a successful Mac build. Commit with `git commit -m "feat: add the Mac session browser with inline confirmation"`.

### Task 12 — Open the adopted conversation without losing work

**Files** — Edit `Sources/WorkspaceUI/WorkspaceModel+SessionImport.swift`, `Sources/WorkspaceUI/WorkspaceModel.swift` and `Sources/WorkspaceUI/SessionImport/ImportSheet.swift`. Add `Tests/WorkspaceUITests/ImportNavigationTests.swift`. Leave `Sources/WorkspaceUI/WorkspaceModel+Tabs.swift` unchanged. It serves the phone. Reuse `ModelHarness` in `Tests/WorkspaceUITests/WorkspaceModelTests.swift`.

- [ ] Reproduce response-first, event-first, stale event, account switch mid-save, changed foreground selection, previously archived owner, tombstone, new-thread draft, dirty composer and successful commit followed by detail failure. Assert no duplicate navigation, synthetic local turn, auto-send, archive mutation or draft deletion.
- [x] Resolve the current thread in the active workspace before opening. Do not overwrite a newer thread with an older mutation result. Reuse `store(_:)` or refresh current snapshot when needed. Call `openThread(id:from:)` once with explicit intent. Reuse the active Mac window’s detail view. Preserve a new-thread draft separately. Inside the open path capture account generation, link identity and a navigation generation before the draft save. Immediately after `await saveDraft` and before writing `selectedThreadId`, recheck all three plus the initiating presentation for an import. Invalidate the navigation generation on any competing navigation or dismissal. Recheck after loading detail and before acknowledgment, read markers or focus. Exercise the mid-save race with a blocked draft request and an account or selection swap. On success verify the expected detail, dismiss the sheet and increment the normal composer focus request after dismissal. Respect archived read-only behavior.
- [x] If the workspace already changed, skip automatic navigation. For a committed but unreadable result expose Open Thread on the same ID. Never send another adoption. Verify reopening the browser shows owned state under All and Recents.
- [ ] Run `swift test --filter 'ImportNavigationTests|ArchivedDraftRaceTests|NewThreadDraftTests|ThreadTabsModelTests|AccountModelTests'`. Commit with `git commit -m "feat: continue in the adopted conversation and preserve drafts"`.

### Task 13 — Test the real UI and both runtime boundaries

**Files** — Add `Tests/macOSSmoke/UITests/ImportSmokeTests.swift`. Edit `Tests/macOSSmoke/project.yml`, `Tests/macOSSmoke/{Harness/SmokeApp,Host/SmokeHost,UITests/SmokeFixture}.swift`, `Tests/CoordinatorTests/{ThreadImportLiveTests,ThreadImportSyncTests}.swift`, `Scripts/ImportPhone.swift` and `.github/workflows/ci.yml` where the existing test selectors require it.

- [ ] Subclass `XCTestCase` in the UI test bundle, use `XCUIApplication` and the existing fixture teardown, and add an opt-in import scenario to `SmokeFixture`. Bundle `../ClaudeAdapterTests/Fixtures/fake-claude.py` as a resource next to `fake-codex.py` in the smoke project. Resolve it using the test bundle and pass the extra executable path only in this scenario. Teach SmokeHost to accept that fourth argument, retaining the existing three-argument path and root and executable checks. Use the temporary root for `FAKE_CODEX_CWD` and `FAKE_CLAUDE_PROJECTS`, seed both connections with a shared working folder and a second folder with the same name, and prevent lookup of installed providers. Seed only synthetic data.
- [x] In SmokeApp reuse the existing validated private fixture transport closure for `model.sideTransportProvider` and the main connection. Add Import Session to its Mac command group through the same catalog entry. Exercise the actual presentation command, Show Sessions, keyboard search, filtering, Back, busy retry, edited name, preview toggle, unavailable preview and committed thread. Use accessible identifiers, fixture text and condition waits, never production account data or fixed sleeps. Test large and compact windows. Check dark mode, VoiceOver reading order, reduced motion and truncation manually with these fixtures. Verify the confirmation stays disabled until consequences are exposed.
- [ ] Run `./Scripts/test-macos-smoke.sh` on Apple silicon. Require nonzero passing smoke cases. In a packaged Mac build also verify the File menu, palette, focus restoration, additional window prevention, accessibility and no profile data on sign-out. Record simulated vs real support separately.
- [x] Extend the existing live exercise just after fresh discovery and **before** `verifyContention`. Require `B4APP_LIVE_PREVIEW=1` together with discovery and provider flags. Send the exact guarded selection and assert the fresh user prompt and “ready” reply using booleans that cannot print private message bodies. Compare account-scoped workspace rows and sync changes before and after the read. Then require the independent writer test, adoption, ownership after coordinator restart, unchanged native session ID and recall without repeating the marker. Retain the original no-preview live path. Run each provider separately so failures are attributable.

```sh
B4APP_LIVE_DISCOVERY=1 B4APP_LIVE_PREVIEW=1 B4APP_LIVE_CODEX=1 swift test --disable-automatic-resolution --filter ThreadImportLiveTests
B4APP_LIVE_DISCOVERY=1 B4APP_LIVE_PREVIEW=1 B4APP_LIVE_CLAUDE=1 swift test --disable-automatic-resolution --filter ThreadImportLiveTests
```

- [x] Extend the existing synthetic long-history paired test before adoption. Make its latest exchange identifiable, preview and verify no display or thread delta, then push and pull a known synchronization barrier and require the phone’s observation of that barrier before asserting absence of the session. After import verify full ordered history, append stability, replay without duplicate rows and existing deletion semantics. Never delete a user session. Run `python3 Scripts/test-import-sync.py` on Apple silicon with the required iOS 26 Simulator, Rust and PostgreSQL. A skipped `ThreadImportSyncTests` in ordinary Swift tests does not count.
- [x] Add fixture preview suites to the low-parallelism adapter batch alongside discovery in CI. Use the same expression in the bulk exclusion so each runs exactly once. Keep live probes and paired tests opt-in. Do not broaden CI’s real account access. Use injected clocks for race tests. Verify existing discovery, full-history import and CLI retry fixtures still pass.
- [ ] Commit with `git commit -m "test: verify inline adoption, continuity and paired-device boundaries"`.

### Task 14 — Release evidence and rollback

**Files** — Update `README.md`, `docs/milestones.md` and `docs/compatibility.md`. At implementation PR time create one new file in `docs/decisions/` using the next allocated number and a dated gate file under `docs/verification/`. Follow the naming rules in `AGENTS.md`. Preserve old decisions and the owner’s roadmap.

- [ ] Run the following gates from a clean Mac checkout. If local parallelism reproduces deadline contention, use the partitioned commands in `.github/workflows/ci.yml` with the updated selector and record both outcomes.

```sh
./Scripts/fetch-postgres.sh
swift build
SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test
swift format lint --strict --recursive Sources Tests Apps Package.swift
./Scripts/generate-project.sh
xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'
xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'
./Scripts/test-ios-layout.sh
```

- [ ] Require clean library, coordinator and CLI builds, all applicable Swift fixtures, both app builds and iOS layout. Verify the iOS app has no import control, the mirror returns unsupported locally and no new hub methods or schema changes exist. Record separate evidence for native previews, GUI flows, live continuation and real paired sync with synthetic history. Include exact versions, commands, first usable list and preview times, timeout outcomes and outstanding blocks. Never paste personal excerpts.
- [x] Document the File path, selected-only reads, preview visibility, partial indexes, provider fallbacks, external writer requirement, account limitation, synced history, environment access, deletion and archive behavior. Preserve CLI examples. Run `Scripts/docs-index.sh --next` at PR opening, record the decision amending D-305 and the dated verification. Run `Scripts/docs-index.sh --check` and `git diff --check`.
- [ ] Test rollback in stages. Omit the optional preview capability and verify metadata-only review with guarded import v1. Omit guarded import and verify the Mac refuses submission without falling back to unguarded parameters. Removing the UI entry point must leave existing adopted threads, sync, recovery and CLI imports usable. There is no data migration to reverse.
- [ ] Commit with `git commit -m "docs: record session import behavior and release evidence"`. Request review against the design’s acceptance list. Stop release on cross-account data exposure, mutation during preview, writer bypass, duplicate adoption, failure to continue the same session or an unverified provider preview.
