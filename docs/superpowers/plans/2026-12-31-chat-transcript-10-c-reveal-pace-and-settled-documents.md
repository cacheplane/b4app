# Reveal Pace, Unseen Windows and Settled Documents Implementation Plan (Order step 10, C 10 and 11)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A streaming reply is revealed at the same speed however late its ticks come, no timer runs for a window nobody can see, and going back to a thread does not parse its replies again.

**Architecture:** Three small rules, each apart from what draws it. `RevealPace` turns elapsed time into characters. `StreamViewer` says from every transcript on a store whether its reveal is paced. `SettledDocuments` is one bounded cache per model, behind each store's own cache of what is on screen.

**Tech Stack:** Swift 6, SwiftUI, AppKit's window occlusion, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`, section C items 10 and 11, and "Where the sections disagree, this holds". `UI/` is `Sources/WorkspaceUI/`, `UT/` is `Tests/WorkspaceUITests/`.

**Depends on:** Order step 1 (it rewrites two tests edited here and adds `TranscriptWorkTests` and `RenderWork`). Steps 3, 4, 6 and 8 edit the same files, so branch `blove/reveal-pace-and-settled-documents` from a freshly fetched `origin/main` after step 9. One branch, one pull request, three separable commits.

## Global Constraints

- D-252's numbers stay: a beat is 1/60 s, a beat shows `max(minimumStep, ceil(backlog / 12))` characters, and a completed reply drains within 9 beats.
- `RevealPace` holds the time owed in whole nanoseconds, carries the remainder, and has no cap on how much a late tick catches up.
- No whole beat, no parse. Several beats, one `reveal` and one parse.
- Paced when **any** viewer is seen without Reduce Motion; otherwise `.immediate`.
- Mac: `isSeen` is the window's occlusion state, never `appearsActive`. iOS: only `scenePhase == .background` is unseen.
- The cache's bound is 2 MB (2,000,000 bytes) of the texts' UTF-8. It is a guess; say so wherever it is recorded.
- What is on screen is never evicted: each store keeps its own `settled`.
- `MessageStreamTests` passes with no change to its present tests but `onTick`'s argument.
- No speed is claimed, and no test judges by wall-clock time. Ordinary tests use fixtures only.
- Tests: `./Scripts/test-swift.sh --filter '...'`, one run at a time. Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Stage files by name. Trailer: `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.

## Anchors

Read at `3dd6359d`; earlier steps move lines, so find each place by its statement.

| What | Where |
|---|---|
| `MessageStream.tick()`, `settle()` | `UI/Streaming/MessageStream.swift:102`, `147` |
| `RevealTicker`, `DisplayTicker`, `ManualTicker` | `UI/Streaming/RevealTicker.swift:5`, `15`, `52` |
| Transcript count, `document(for:)`, `reset()` | `UI/Streaming/MessageStreamStore.swift:53-77`, `140`, `113` |
| `StreamFollower` and its registration; `onChange(of: reduceMotion)` | `UI/TranscriptView.swift:371`, `238-245`; `303` |
| `WindowVisibility` | `UI/Theme/CalloutEdge.swift:571`, its one use at `530` |
| `ThreadPage.still` | `UI/Tabs/ThreadPager.swift:254` (inside `#if os(iOS)`) |
| `forget(threadId:)`, `forgetWorkspace()` | `UI/WorkspaceModel.swift:2112`, `2931` |

Where the code or an earlier plan adds to the spec:

- 1/60 s is not a whole number of nanoseconds. The beat is `16_666_666` ns: even, so two half-beats are exactly one.
- `TranscriptScrollTests.paced(_:)` calls `setReduceMotion(false)` on the store, which goes away. The test's view sets `\._accessibilityReduceMotion` instead.
- `TranscriptWorkTests` (step 1) also drives a `ManualTicker` in a hosted window, so it needs `simulatesVisibleWindow: true` too.
- `CardPlan` is already counted as `parses` by step 1. Nothing to do here.

## Review Focus

1. The Mac sleeps in the middle of a reply and wakes: the next tick shows everything waiting, in one reveal, and does not hang counting beats. Task 1.
2. Text arrives after a pause in the same reply: the pause is not counted, so the new words are still paced. Task 1.
3. A thread is open in two windows and one is covered: the visible one stays paced; covering the last shows the whole reply. Task 2.
4. A transcript that has left reports a late change of visibility: it must not come back as a viewer and keep the timer on. Task 2.
5. The account signs out, or a thread that is not open is deleted: none of its text stays in the cache. Task 3.

---

### Task 1: Reveal by elapsed time

**Files:**
- Create: `Sources/WorkspaceUI/Streaming/RevealPace.swift`
- Modify: `Sources/WorkspaceUI/Streaming/RevealTicker.swift`, `Sources/WorkspaceUI/Streaming/MessageStream.swift`
- Test: `Tests/WorkspaceUITests/MessageStreamTests.swift`

**Interfaces:**
- Consumes: step 8's `reveal` mark in `MessageStream.reveal(upTo:)` and step 3's `MessageStream.unshownCharacters`. Leave both as they are.
- Produces:

```swift
/// The one rule for how much of a backlog a stretch of time shows.
struct RevealPace {
  /// D-252's tick as a length of time: 1/60 s in whole nanoseconds, even so that half of it is whole too.
  static let beat = Duration.nanoseconds(16_666_666)
  /// The characters to show now: one step for each whole beat owed, until the backlog is empty.
  mutating func advance(by elapsed: Duration, backlog: Int, minimumStep: Int) -> Int
  /// Forgets the time owed.
  mutating func clear()
}

// RevealTicker
var onTick: (@MainActor (Duration) -> Void)? { get set }

// DisplayTicker
typealias Now = @MainActor () -> ContinuousClock.Instant
init(frame: @escaping Frame = /* as now */, now: @escaping Now = { ContinuousClock.now })

// ManualTicker: each of `count` ticks carries `beats` beats.
func fire(_ count: Int = 1, beats: Int = 1)
```

- [ ] **Step 1: Write the failing tests** in `MessageStreamTests`, the first beside `pacedRevealMovesByATwelfthOfTheBacklogPerTick`

```swift
/// A slow frame does not slow the text: a tick that comes three beats late shows what three ticks do.
@Test func aLateTickCatchesUpInOneReveal() {
  let ticker = ManualTicker()
  let stream = MessageStream(pacing: .paced, ticker: ticker)
  var reveals = 0
  stream.onReveal = { reveals += 1 }
  stream.append(String(repeating: "a", count: 120))
  ticker.fire(beats: 3)
  #expect(stream.shown.count == 29)  // 10 + 10 + 9
  #expect(reveals == 1)
}

@Test func twoHalfBeatsAreOne() {
  let ticker = ManualTicker()
  let stream = MessageStream(pacing: .paced, ticker: ticker)
  var reveals = 0
  stream.onReveal = { reveals += 1 }
  stream.append(String(repeating: "a", count: 120))
  ticker.onTick?(RevealPace.beat / 2)
  #expect(reveals == 0 && ticker.running)  // nothing to show yet: nothing is parsed
  ticker.onTick?(RevealPace.beat / 2)
  #expect(stream.shown.count == 10 && reveals == 1)
}

@Test(arguments: [[9], [4, 5], [1, 8], [2, 2, 2, 2, 1]])
func completionDrainsWithinNineBeatsHoweverGrouped(_ groups: [Int]) {
  let ticker = ManualTicker()
  let stream = MessageStream(pacing: .paced, ticker: ticker)
  stream.append(String(repeating: "a", count: 900) + " **bo")
  stream.complete(finalText: stream.received)
  for beats in groups { ticker.fire(beats: beats) }
  #expect(stream.shown == stream.received && stream.phase == .complete && !ticker.running)
}

/// The time left over when the text ran out is not credited to text that comes later.
@Test func aDrainedStreamOwesNothing() {
  let ticker = ManualTicker()
  let stream = MessageStream(pacing: .paced, ticker: ticker)
  stream.append("a")
  ticker.onTick?(RevealPace.beat * 3 / 2)
  #expect(stream.shown == "a" && !ticker.running)
  stream.append("bcd")
  ticker.onTick?(RevealPace.beat / 2)
  #expect(stream.shown == "a")
}

/// A Mac that slept through the reply shows it whole on waking.
@Test func aVeryLateTickShowsEverythingOnce() {
  let ticker = ManualTicker()
  let stream = MessageStream(pacing: .paced, ticker: ticker)
  var reveals = 0
  stream.onReveal = { reveals += 1 }
  stream.append(String(repeating: "a", count: 10_000))
  ticker.onTick?(.seconds(8 * 3600))
  #expect(stream.shown.count == 10_000 && reveals == 1 && !ticker.running)
}

/// The ticker measures from the start that began its loop: neither a second `start()` nor idle time counts.
@Test func aDisplayTickerReportsTheTimeSinceTheLastTick() async {
  let frames = ManualFrames()
  var time = ContinuousClock.now
  var elapsed: [Duration] = []
  let ticker = DisplayTicker(frame: { try await frames.wait() }, now: { time })
  ticker.onTick = { elapsed.append($0) }
  func frame(after wait: Duration) async {
    await frames.requested()
    time += wait
    frames.release()
    await frames.requested()
  }
  ticker.start()
  await frame(after: .milliseconds(40))
  ticker.start()
  await frame(after: .milliseconds(10))
  ticker.stop()
  time += .seconds(5)
  ticker.start()
  await frame(after: .milliseconds(16))
  ticker.stop()
  #expect(elapsed == [.milliseconds(40), .milliseconds(10), .milliseconds(16)])
}
```

In `aStoppedDisplayTickerDoesNotTickAgain` and `restartingADisplayTickerRunsOneLoop` the closure becomes `{ _ in ticks += 1 }`. Change nothing else that exists there.

- [ ] **Step 2: See them fail.** The other tests need the new types, so first set them and the two closure edits aside, and in the first test write `ticker.fire()` for `ticker.fire(beats: 3)`. Run `./Scripts/test-swift.sh --filter 'aLateTickCatchesUpInOneReveal'`. Expected: FAIL, 10 is not 29, since one tick is one step however late it is. Put everything back and run `./Scripts/test-swift.sh --filter 'MessageStreamTests'`. Expected: FAIL to compile, `cannot find 'RevealPace' in scope`.
- [ ] **Step 3: Implement `RevealPace`.** Integer nanoseconds only. Each beat's step is worked out from what the beats before it left, so the sum equals as many separate ticks.
- [ ] **Step 4: Implement the tickers.** `DisplayTicker.start()` notes `now()` only when it begins a loop. The loop reads `now()` once, stores it, and then calls `onTick`: the time a tick's own work takes belongs to the next tick, and a `start()` made inside `onTick` keeps its own reading.
- [ ] **Step 5: Implement `MessageStream.tick(_ elapsed: Duration)`.** It asks `RevealPace` for the step, returns before `reveal(upTo:)` when that is 0 with the ticker still running, and otherwise reveals once. `settle()` clears the pace wherever nothing is left to show.
- [ ] **Step 6: Run** `./Scripts/test-swift.sh --filter 'MessageStreamTests|MessageStreamStoreTests|MirrorModelTests|InUseCountTests|TranscriptSignpostsTests'`. Expected: PASS.
- [ ] **Step 7: Commit** `fix(transcript): pace a reply by the time that passed, not by ticks`

### Task 2: Pace only for a window that is seen

**Files:**
- Create: `Sources/WorkspaceUI/Theme/WindowVisibility.swift`, `Sources/WorkspaceUI/Streaming/StreamViewer.swift`
- Modify: `Sources/WorkspaceUI/Theme/CalloutEdge.swift`, `Sources/WorkspaceUI/Streaming/MessageStreamStore.swift`, `Sources/WorkspaceUI/TranscriptView.swift`
- Test: `MessageStreamStoreTests.swift`, `DenseTranscriptViewTests.swift`, `SnapshotTests.swift`, `MarkdownViewTests.swift`, `StreamingTickTimingTests.swift`, `TranscriptWorkTests.swift`, all in `Tests/WorkspaceUITests/`

**Interfaces:**
- Consumes: step 4's `Hosted.init(_:live:ticker:initialRows:)`; step 1's rewritten `StreamingTickTimingTests` and `TranscriptWorkTests`.
- Produces:

```swift
/// One transcript that draws a store.
struct StreamViewer: Equatable {
  var isSeen: Bool
  var reduceMotion: Bool
  static func pacing(for viewers: some Sequence<StreamViewer>, preferred: RevealPacing) -> RevealPacing
  /// iOS: seen until the scene is in the background; `.inactive` is still seen.
  static func isSeen(in phase: ScenePhase) -> Bool
}

// MessageStreamStore; `setReduceMotion(_:)` and the count go.
func transcriptAppeared(_ id: UUID, as viewer: StreamViewer)
/// Does nothing for an id that is not registered.
func transcriptChanged(_ id: UUID, to viewer: StreamViewer)
func transcriptDisappeared(_ id: UUID)

#if os(macOS)
  struct WindowVisibility: NSViewRepresentable { @Binding var visible: Bool }  // moved, unchanged
#endif
```

- [ ] **Step 1: Let a test cover its window.** In `SnapshotTests.swift` give `BackgroundWindow` `var simulatesCoveredWindow = false`, and let `occlusionState` return `[]` while it is true, before the present rule. In `TranscriptScrollTests`:
  - `Hosted` passes `simulatesVisibleWindow: true` to its `SnapshotWindow`, and gains `func cover(_ covered: Bool)`, which sets the flag and posts `NSWindow.didChangeOcclusionStateNotification` with that window as its object.
  - `Host` gains `let isPaced: Bool`, true when it was given a ticker. `HostView` puts `.transformEnvironment(\._accessibilityReduceMotion) { if host.isPaced { $0 = false } }` on its stack, since GitHub's Macs have Reduce Motion on; the immediate tests keep the machine's setting.
  - `paced(_:)` no longer calls `setReduceMotion(false)`; it only waits for `.paced`.
- [ ] **Step 2: Write the failing test** in `TranscriptScrollTests`, under "a paced reveal"

```swift
/// Nobody reads a covered window: its reply is shown whole and its timer stops. Seen again, only what
/// comes after is paced.
@Test func aCoveredWindowIsNotPaced() async throws {
  let ticker = ManualTicker()
  let view = try Hosted(twelveAndARunningTurn(), ticker: ticker)
  defer { view.close() }
  try await paced(view)
  let first = lines(40)
  view.host.streams.append(first, to: "n13")
  #expect(ticker.running)
  view.cover(true)
  try await view.until("the whole reply") { view.host.streams.stream(for: "n13")?.shown == first }
  #expect(!ticker.running)
  view.cover(false)
  try await paced(view)
  view.host.streams.append("\n\nAnd more.", to: "n13")
  #expect(view.host.streams.stream(for: "n13")?.shown == first && ticker.running)
}
```

- [ ] **Step 3: Run** `./Scripts/test-swift.sh --filter 'TranscriptScrollTests'`. Expected: only the new test FAILS, after its 60 s wait for "the whole reply".
- [ ] **Step 4: Write the failing store tests.** `theRevealFollowsReduceMotionAndTheScreen` keeps its name, order and expectations on the new calls, with an id for each transcript. Beside it:

```swift
@Test func aStoreIsPacedWhileAnyoneSeesIt() {
  let ticker = ManualTicker()
  let store = MessageStreamStore(pacing: .paced, makeTicker: { ticker })
  let (one, two) = (UUID(), UUID())
  let seen = StreamViewer(isSeen: true, reduceMotion: false)
  let unseen = StreamViewer(isSeen: false, reduceMotion: false)
  store.transcriptAppeared(one, as: seen)
  store.transcriptAppeared(two, as: unseen)
  store.append(String(repeating: "a", count: 500), to: "m1")
  #expect(store.pacing == .paced && store.stream(for: "m1")?.shown.isEmpty == true)
  store.transcriptChanged(one, to: unseen)
  #expect(store.stream(for: "m1")?.shown.count == 500 && !ticker.running)
  store.transcriptChanged(two, to: seen)
  store.append("more", to: "m1")
  #expect(store.stream(for: "m1")?.shown.count == 500 && ticker.running)
}

/// One window that is seen asks for no motion, and the other cannot be seen: nothing is paced.
@Test func aViewerIsJudgedWhole() {
  let still = StreamViewer(isSeen: true, reduceMotion: true)
  let unseen = StreamViewer(isSeen: false, reduceMotion: false)
  #expect(StreamViewer.pacing(for: [still, unseen], preferred: .paced) == .immediate)
  #expect(StreamViewer.pacing(for: [], preferred: .paced) == .immediate)
  let seen = StreamViewer(isSeen: true, reduceMotion: false)
  #expect(StreamViewer.pacing(for: [still, seen], preferred: .paced) == .paced)
  #expect(StreamViewer.pacing(for: [seen], preferred: .immediate) == .immediate)
}

@Test func aTranscriptThatLeftStaysGone() {
  let store = MessageStreamStore(pacing: .paced, makeTicker: { ManualTicker() })
  let id = UUID()
  let seen = StreamViewer(isSeen: true, reduceMotion: false)
  store.transcriptAppeared(id, as: seen)
  store.transcriptDisappeared(id)
  store.transcriptChanged(id, to: seen)
  #expect(store.pacing == .immediate)
}

@Test func onlyTheBackgroundIsUnseenOnAPhone() {
  #expect(StreamViewer.isSeen(in: .active) && StreamViewer.isSeen(in: .inactive))
  #expect(!StreamViewer.isSeen(in: .background))
}
```

- [ ] **Step 5: Run** `./Scripts/test-swift.sh --filter 'MessageStreamStoreTests'`. Expected: FAIL to compile, `cannot find 'StreamViewer' in scope`.
- [ ] **Step 6: Implement the store and the move.** A store no transcript has registered with keeps the pacing it was made with, as now: model tests depend on it.
- [ ] **Step 7: Implement the view.** `StreamFollower` registers itself, so a change of visibility redraws that leaf and never the transcript around it. It holds an id and, on the Mac, `visible` (true until told otherwise) as `@State`, reads Reduce Motion and, on iOS, `scenePhase`, and calls the three functions from `onAppear`, `onChange` of its `StreamViewer` and `onDisappear`. On the Mac `WindowVisibility` is its background, sized and hidden from accessibility as at `CalloutEdge.swift:530`. Its `.id(ObjectIdentifier(streams))` stays, so a page that trades stores registers afresh. Remove `TranscriptView`'s own `onChange(of: reduceMotion)` and its `reduceMotion`, which nothing else there reads (`TranscriptContent` has its own).
- [ ] **Step 8: Keep the other hosted tests paced.** Pass `simulatesVisibleWindow: true` in `aTokenDoesNotRerunTheGrouping`, `StreamingTickTimingTests` and `TranscriptWorkTests`. Then list every hosted test that drives a ticker, `grep -rln 'ManualTicker()' Tests/WorkspaceUITests`, and give the flag to any other whose window draws a paced store.
- [ ] **Step 9: Run** `./Scripts/test-swift.sh --filter 'MessageStreamStoreTests|TranscriptScrollTests|DenseTranscriptViewTests|MarkdownViewTests|InUseCountTests|CardProblemViewTests|TranscriptWorkTests'`, then, each by itself, `./Scripts/test-swift.sh --filter 'ThreadCardViewTests'`, `./Scripts/test-swift.sh --filter 'CalloutEdge'` and `B4APP_TIMING=1 ./Scripts/test-swift.sh --filter 'StreamingTickTimingTests'`. Expected: PASS, and `TranscriptBudget`'s numbers unchanged. Then build the iOS branch of `StreamFollower`, which `swift test` does not compile: `./Scripts/generate-project.sh`, then `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'`. Expected: BUILD SUCCEEDED.
- [ ] **Step 10: Commit** `fix(transcript): stop the reveal's timer in a window nobody sees`

### Task 3: Keep settled documents across a thread switch

**Files:**
- Create: `Sources/WorkspaceUI/Streaming/SettledDocuments.swift`
- Modify: `Sources/WorkspaceUI/Streaming/MessageStreamStore.swift`, `Sources/WorkspaceUI/WorkspaceModel.swift` (`forget(threadId:)`, `forgetWorkspace()`), `Sources/WorkspaceUI/Tabs/ThreadPager.swift` (`ThreadPage`)
- Test: `Tests/WorkspaceUITests/MessageStreamStoreTests.swift`, `Tests/WorkspaceUITests/MarkdownViewTests.swift`

**Interfaces:**
- Consumes: step 1's `RenderWork.note(.parses, …)`, which stays beside `settledParses`: both rise only on a real parse. The rereads of step 6 still end in `streams.reset()` for another thread.
- Produces, also for section E's off-main parse if it is ever started:

```swift
/// The settled replies of the threads read lately, for every store of one model. Holds message text.
final class SettledDocuments {
  /// A guess (2 MB), counted in the UTF-8 bytes of the texts.
  static let limit = 2_000_000
  init(limit: Int = SettledDocuments.limit)
  private(set) var bytes: Int
  /// The item's document if it was parsed from this very text. A hit makes its thread the newest.
  func document(for item: DisplayItem, text: String) -> MarkdownDocument?
  /// Replaces the item's own entry, makes its thread the newest, and drops whole threads, least recently
  /// used first, until the texts fit; the newest thread always stays.
  func keep(_ document: MarkdownDocument, for item: DisplayItem, text: String)
  func forget(threadId: String)
  func removeAll()
}

// MessageStreamStore
let documents: SettledDocuments
init(pacing:makeTicker:documents: SettledDocuments = SettledDocuments())
convenience init(documents: SettledDocuments)  // paced, on a DisplayTicker, as `init()`
```

The model's cache is `model.streams.documents`: one per model, and an injected store brings its own.

- [ ] **Step 1: Write the failing tests that need no new type.** In `MarkdownViewTests.aSettledDocumentIsParsedOnce` the last expectation becomes `settledParses == 2`, and its comment says that another thread does not forget the documents. In `MessageStreamStoreTests`, give `item` a last parameter `thread: String = "th"`, and add:

```swift
private func reading(_ transport: ScriptedTransport, _ id: String) -> DisplayItem {
  let reply = item("n-\(id)", text: "Reply of \(id)", thread: id)
  transport.setRead(
    ThreadRead.Result(
      thread: PhoneFixture.thread(id, owner: nil), turns: [], items: [reply], requests: []))
  return reply
}

@Test func goingBackToAThreadParsesNothing() async throws {
  let transport = ScriptedTransport()
  let model = try await Phone.macModel(
    transport, threads: ["a", "b"].map { PhoneFixture.thread($0, owner: nil) })
  let (a, b) = (reading(transport, "a"), reading(transport, "b"))
  for (id, reply) in [("a", a), ("b", b), ("a", a)] {
    await model.openThread(id: id)
    try #require(model.detail?.thread.id == id)
    _ = model.streams.document(for: reply)
  }
  #expect(model.streams.settledParses == 2)
  await model.disconnect()
}
```

- [ ] **Step 2: Run** `./Scripts/test-swift.sh --filter 'MessageStreamStoreTests|MarkdownViewTests'`. Expected: both FAIL with 3 parses where 2 are expected: the traced fault.
- [ ] **Step 3: Write the cache's tests**

```swift
private func store(_ documents: SettledDocuments) -> MessageStreamStore {
  MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() }, documents: documents)
}

@Test func aChangedTextIsParsedAndReplacesItsOwn() {  // a B4 reply that grows
  let documents = SettledDocuments()
  _ = store(documents).document(for: item("m1", text: "Hel"))
  let other = store(documents)
  #expect(other.document(for: item("m1", text: "Hello")) == MarkdownParser.parse("Hello"))
  #expect(other.settledParses == 1 && documents.bytes == 5)
}

/// The live store takes over a page whose replies the page's own store has parsed.
@Test func aSecondStoreOnTheCacheDoesNotParse() {
  let documents = SettledDocuments()
  let (page, live) = (store(documents), store(documents))
  let reply = item("m1", text: "Hello")
  let drawn = page.document(for: reply)
  live.append("Hello", to: "m1")
  live.turnFinished()
  #expect(live.document(for: reply) == drawn)
  #expect(page.settledParses == 1 && live.settledParses == 0)
  #expect(!live.hasReplies)  // the handed-over document is not left waiting
}

@Test func aReplyThatStreamedIsKeptWithoutAParse() {
  let documents = SettledDocuments()
  let (live, page) = (store(documents), store(documents))
  live.append("Hello", to: "m1")
  live.turnFinished()
  let reply = item("m1", text: "Hello")
  _ = live.document(for: reply)
  _ = page.document(for: reply)
  #expect(live.settledParses == 0 && page.settledParses == 0)
}

@Test func theThreadReadLongestAgoGoesFirstAndTheNewestStays() {
  let documents = SettledDocuments(limit: 10)
  let (a, b, c) = (
    item("a", text: "éé", thread: "a"), item("b", text: "bbbb", thread: "b"),
    item("c", text: "cccc", thread: "c")
  )
  let first = store(documents)
  _ = first.document(for: a)
  _ = first.document(for: b)
  #expect(documents.bytes == 8)  // UTF-8 bytes, not characters
  _ = store(documents).document(for: a)  // read again: now newer than b
  _ = first.document(for: c)
  #expect(documents.document(for: b, text: "bbbb") == nil && documents.bytes == 8)
  #expect(documents.document(for: a, text: "éé") != nil)
  let text = String(repeating: "d", count: 20)  // longer than the limit by itself
  let long = item("d", text: text, thread: "d")
  let drawn = first.document(for: long)
  #expect(documents.bytes == 20 && documents.document(for: long, text: text) == drawn)
  // What a store has on screen is its own, whatever the cache let go.
  let parses = first.settledParses
  _ = first.document(for: b)
  #expect(first.settledParses == parses)
}

/// It holds message text, so a deleted thread, open or not, and an account that left leave none.
@Test func aForgottenThreadOrAccountLeavesNoText() async throws {
  let transport = ScriptedTransport()
  let model = try await Phone.macModel(
    transport, threads: ["a", "b", "c"].map { PhoneFixture.thread($0, owner: nil) })
  let replies = ["a", "b", "c"].map { reading(transport, $0) }
  await model.openThread(id: "a")
  for reply in replies { _ = model.streams.document(for: reply) }
  let documents = model.streams.documents
  model.forget(threadId: "b")
  #expect(documents.document(for: replies[1], text: "Reply of b") == nil)
  #expect(documents.document(for: replies[0], text: "Reply of a") != nil)
  model.forget(threadId: "a")
  #expect(documents.document(for: replies[0], text: "Reply of a") == nil)
  #expect(documents.bytes == "Reply of c".utf8.count)
  model.forgetWorkspace()
  #expect(documents.bytes == 0)
  await model.disconnect()
}
```

The file now imports `StreamingMarkdown`.

- [ ] **Step 4: Run** `./Scripts/test-swift.sh --filter 'MessageStreamStoreTests'`. Expected: FAIL to compile, `cannot find 'SettledDocuments' in scope`.
- [ ] **Step 5: Implement `SettledDocuments`,** one entry per item id holding its thread id, text and document, and an order of thread ids.
- [ ] **Step 6: Implement the store's side.** In `document(for:)`, after the stream and `settled` have both missed: take the item's native id out of `handedOver` in every case; then use the cache's document, else the one handed over if its text is equal, else a parse. Write the last two to the cache, and any of the three to `settled`. `reset()` does not touch `documents`.
- [ ] **Step 7: Implement the model's side.** `forget(threadId:)` calls `streams.documents.forget(threadId:)` outside the check that the thread is open. `forgetWorkspace()` calls `removeAll()` straight after its `streams.reset()`.
- [ ] **Step 8: Give the iPhone's pages the model's cache.** `ThreadPage` gets an initialiser with its present parameters that starts `still` as `MessageStreamStore(documents: model.streams.documents)`.
- [ ] **Step 9: Run** `./Scripts/test-swift.sh --filter 'MessageStreamStoreTests|MarkdownViewTests|MirrorModelTests|ThreadTabsModelTests|RenderWorkTests|TranscriptWorkTests'`. Expected: PASS, `aPageUsesTheLiveStoreThroughTheDocumentHandoff` unchanged.
- [ ] **Step 10: Check the pager on iOS,** which `swift test` does not compile: `./Scripts/generate-project.sh`, then `xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'`, then `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/TabSwipeTests`. Expected: BUILD SUCCEEDED and 3 tests passed.
- [ ] **Step 11: Commit** `perf(transcript): keep the replies of the threads read lately parsed`

### Task 4: Look, measure and record

**Files:**
- Create: `docs/decisions/D-NNN-a-reveal-paced-by-time.md`, `docs/verification/YYYY-MM-DD-reveal-pace-and-settled-documents.md` (the day it is run)
- Modify: `AGENTS.md` (Layout), `docs/milestones.md` (after the D-252 line)

**Interfaces:**
- Consumes: Tasks 1 to 3; step 3's `endBursts` in Diagnostics.
- Produces: the recorded footprint, and a note for whoever reads `endBursts`: an unseen window reports none after this change, so its numbers before and after do not compare.

- [ ] **Step 1: Watch one live reply on the Mac,** with a second window over the thread for part of it. Expect even movement, no jump beyond what a late frame owes, and the whole text on return. This is real inference: ask the owner first, and archive the thread by the native id recorded at its creation (`Scripts/archive-test-threads.py --created-id`), on failure too. If it is not run, the record says so.
- [ ] **Step 2: Record the footprint by hand on both platforms.** On `main` and on this branch, start the app afresh, open the same threads, whose replies come to more than 2 MB of text, in the same order, return to the first, and read `footprint -p <pid>`. The iPhone is the app's process in the Simulator, and the record says it is not a device. Record the four numbers and the threads' text size, no titles. If a growth is over 20 MB (this plan's choice; the spec names no figure), stop and bring it to the owner with the bound that would halve it.
- [ ] **Step 3: Write the decision** with `Scripts/docs-index.sh --next`'s number, taken when the pull request opens; `D-NNN` stands for it until then. **It amends D-252** in three places: its tick is a unit of time and a late tick catches up, uncapped; "no transcript on screen" becomes "no transcript that can be seen", by occlusion on the Mac and the background on iOS; the settled cache outlives a thread switch, 2 MB by whole threads, a guess. Name three limits: a covered window still parses each delta as it comes; the clock runs through sleep; a thread whose replies are all in its store's own cache does not count as used again, so it can leave the shared one while it is on screen, and is then parsed again on the next visit.
- [ ] **Step 4: Update `AGENTS.md`'s Layout.** To the `Sources/WorkspaceUI/Streaming/` bullet add `RevealPace` (the one rule for how much a stretch of time shows), `StreamViewer` (the one rule for whether a store is paced; `StreamFollower` registers each transcript) and `SettledDocuments` (one per model at `streams.documents`, 2 MB, emptied by `forgetWorkspace` and `forget(threadId:)`; a new store that draws settled replies takes it). Say that a hosted test of a paced reveal needs `simulatesVisibleWindow: true`, and that `Theme/WindowVisibility.swift` is the Mac's one reading of whether a window can be seen. Add one line to `docs/milestones.md`: `implemented` and `fixture-tested`, and `live-tested` only if Step 1 was run.
- [ ] **Step 5: Check the whole.** `./Scripts/test-swift.sh`, the format lint, `Scripts/docs-index.sh --check`, `python3 -m unittest discover -s Scripts/tests -p 'test_*.py'`, and `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'`. Expected: all pass. `Scripts/ci_scope.py` and `Scripts/test-swift.sh` need no edit: every file is under `Sources/WorkspaceUI/` or `Tests/WorkspaceUITests/`, and no suite is new.
- [ ] **Step 6: Commit** `docs: record the reveal's pace and the settled documents`
