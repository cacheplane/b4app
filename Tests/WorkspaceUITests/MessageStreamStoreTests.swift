import Foundation
import StreamingMarkdown
import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite @MainActor struct MessageStreamStoreTests {
  let store = MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() })

  /// An assistant reply whose stream is `native`, stored with `text`.
  private func item(_ native: String, text: String, thread: String = "th") -> DisplayItem {
    DisplayItem(
      id: "item-\(native)", threadId: thread, turnId: "t1", nativeItemId: native, role: .assistant,
      type: "agentMessage", payload: ["text": .string(text)], sequence: 1, provenance: .live)
  }

  @Test func aDeltaOpensAStreamAndTheRowDrawsItsText() {
    store.append("Hel", to: "m1")
    store.append("lo", to: "m1")
    #expect(store.text(for: item("m1", text: "")) == "Hello" && store.isStreaming("m1"))
  }

  @Test func aPageUsesTheLiveStoreThroughTheDocumentHandoff() {
    #expect(!store.hasReplies)
    store.append("Hello", to: "m1")
    #expect(store.hasReplies)
    store.turnFinished()
    #expect(store.hasReplies)
    _ = store.document(for: item("m1", text: "Hello"))
    #expect(store.settledParses == 0)
    #expect(!store.hasReplies)
    store.append("Another reply", to: "m2")
    store.reset()
    #expect(!store.hasReplies)
  }

  @Test func aCompletionWithTheFullTextHandsOverToTheStoredItem() {
    store.append("Hello", to: "m1")
    store.complete("m1", finalText: "Hello there")
    #expect(!store.isStreaming("m1"))
    #expect(store.text(for: item("m1", text: "Hello there")) == "Hello there")
  }

  @Test func aStaleCompletionDoesNotBlankTheRow() {  // the phone's gap
    store.append("Hello there", to: "m1")
    store.complete("m1", finalText: "")
    #expect(store.text(for: item("m1", text: "")) == "Hello there")
  }

  @Test func aWholeTextDeltaAfterAGapContinuesFromTheReadersPlace() {
    let ticker = ManualTicker()
    let store = MessageStreamStore(pacing: .paced, makeTicker: { ticker })
    store.append("Hello there", to: "m1")
    ticker.fire(11)
    store.complete("m1", finalText: "")
    ticker.fire(9)
    store.append("Hello there, friend", to: "m1")
    #expect(store.stream(for: "m1")?.shown == "Hello there" && store.isStreaming("m1"))
  }

  /// Fires `ticker` until it stops: the reveal has drained.
  private func drain(_ ticker: ManualTicker) {
    for _ in 0..<1_000 where ticker.running { ticker.fire() }
    #expect(!ticker.running)
  }

  @Test func aDeltaWhileACompletedStreamDrainsOpensTheNextStream() {  // the phone's mismatch
    let ticker = ManualTicker()
    let store = MessageStreamStore(pacing: .paced, makeTicker: { ticker })
    store.append("Hello there", to: "m1")
    store.complete("m1", finalText: "")
    store.append("Howdy", to: "m1")
    #expect(store.isStreaming("m1"))
    drain(ticker)
    #expect(store.stream(for: "m1")?.shown == "Howdy")
  }

  @Test func aWholeTextDeltaWhileACompletedStreamDrainsIsNotReplayed() {
    let ticker = ManualTicker()
    let store = MessageStreamStore(pacing: .paced, makeTicker: { ticker })
    store.append("Hello there", to: "m1")
    store.complete("m1", finalText: "")
    store.append("Hello there, friend", to: "m1")
    #expect(store.stream(for: "m1")?.shown == "Hello there" && store.isStreaming("m1"))
    drain(ticker)
    #expect(store.stream(for: "m1")?.shown == "Hello there, friend")
  }

  @Test func resetRevealsNothingMore() {
    let ticker = ManualTicker()
    let store = MessageStreamStore(pacing: .paced, makeTicker: { ticker })
    store.append("Hello there", to: "m1")
    let stream = store.stream(for: "m1")
    let revision = store.revision
    store.reset()
    #expect(stream?.shown == "" && store.revision == revision && !ticker.running)
  }

  @Test func theStoredTextWinsOnceTheTurnFinishes() {
    store.append("Hello there", to: "m1")
    store.turnFinished()
    #expect(store.stream(for: "m1") == nil)
    #expect(store.text(for: item("m1", text: "Hello")) == "Hello")
  }

  @Test func aStoredTextThatDivergesFromACompletedStreamWins() {
    store.append("Hello", to: "m1")
    store.complete("m1", finalText: "Hello")
    #expect(store.text(for: item("m1", text: "Rewritten")) == "Rewritten")
  }

  @Test func resetForgetsEverything() {
    store.append("Hello", to: "m1")
    store.append("Other", to: "m2")
    store.reset()
    #expect(store.stream(for: "m1") == nil && store.stream(for: "m2") == nil)
    #expect(store.text(for: item("m1", text: "")) == "")
    // Nothing of the forgotten stream is replayed into the next one.
    store.append("Next", to: "m1")
    #expect(store.stream(for: "m1")?.shown == "Next")
  }

  @Test func changingPacingAppliesToOpenStreams() {
    let ticker = ManualTicker()
    let store = MessageStreamStore(pacing: .paced, makeTicker: { ticker })
    store.append(String(repeating: "a", count: 500), to: "m1")
    #expect(store.stream(for: "m1")?.shown.isEmpty == true)
    store.pacing = .immediate
    #expect(store.stream(for: "m1")?.shown.count == 500)
    #expect(!ticker.running)
  }

  /// Reduce Motion, or no transcript on screen, shows everything at once; a transcript that is seen
  /// without it brings the store's own pacing back. An immediate store stays immediate.
  @Test func theRevealFollowsReduceMotionAndTheScreen() {
    let ticker = ManualTicker()
    let paced = MessageStreamStore(pacing: .paced, makeTicker: { ticker })
    let (one, two) = (UUID(), UUID())
    let seen = StreamViewer(isSeen: true, reduceMotion: false)
    paced.transcriptAppeared(one, as: StreamViewer(isSeen: true, reduceMotion: true))
    #expect(paced.pacing == .immediate)
    paced.transcriptChanged(one, to: seen)
    #expect(paced.pacing == .paced)
    // The next thread's transcript appears before the last one goes: still on screen.
    paced.transcriptAppeared(two, as: seen)
    paced.transcriptDisappeared(one)
    #expect(paced.pacing == .paced)
    paced.append(String(repeating: "a", count: 500), to: "m1")
    #expect(paced.stream(for: "m1")?.shown.isEmpty == true)
    paced.transcriptDisappeared(two)
    #expect(paced.stream(for: "m1")?.shown.count == 500 && !ticker.running)
    store.transcriptAppeared(UUID(), as: seen)
    #expect(store.pacing == .immediate)
  }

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
    let ticker = ManualTicker()
    let store = MessageStreamStore(pacing: .paced, makeTicker: { ticker })
    store.transcriptDisappeared(UUID())  // never registered: nothing left
    #expect(store.pacing == .paced)
    let id = UUID()
    let seen = StreamViewer(isSeen: true, reduceMotion: false)
    store.transcriptAppeared(id, as: seen)
    store.transcriptDisappeared(id)
    store.transcriptChanged(id, to: seen)
    #expect(store.pacing == .immediate)
    store.append("Hello there", to: "m1")
    #expect(store.stream(for: "m1")?.shown == "Hello there" && !ticker.running)
  }

  @Test func onlyTheBackgroundIsUnseenOnAPhone() {
    #expect(StreamViewer.isSeen(in: .active) && StreamViewer.isSeen(in: .inactive))
    #expect(!StreamViewer.isSeen(in: .background))
  }

  @Test func revisionBumpsOnEachReveal() {
    var tickers: [ManualTicker] = []
    let store = MessageStreamStore(
      pacing: .paced,
      makeTicker: {
        let ticker = ManualTicker()
        tickers.append(ticker)
        return ticker
      })
    let start = store.revision
    store.append(String(repeating: "a", count: 24), to: "m1")
    #expect(store.revision == start)  // nothing revealed yet
    tickers[0].fire()
    #expect(store.revision == start + 1)
    tickers[0].fire()
    #expect(store.revision == start + 2)
    store.append("b", to: "m2")
    tickers[1].fire()  // any stream's reveal
    #expect(store.revision == start + 3)
  }

  /// What a turn's end shows at once is reported before it is shown, so the pace can be judged from use.
  @Test func aTurnsEndReportsWhatWasNotYetShown() throws {
    let ticker = ManualTicker()
    let store = MessageStreamStore(pacing: .paced, makeTicker: { ticker })
    var bursts: [Int] = []
    store.onEndBurst = { bursts.append($0) }
    store.append(String(repeating: "a", count: 24), to: "m1")
    ticker.fire()
    let shown = try #require(store.stream(for: "m1")?.shown.count)
    try #require(shown > 0 && shown < 24)
    store.turnFinished()
    #expect(bursts == [24 - shown])
    // Its other callers find no streams, and say nothing.
    store.turnFinished()
    #expect(bursts.count == 1)
  }

  @Test func anEndWithNothingHeldBackIsNoBurst() {
    var bursts = 0
    store.onEndBurst = { _ in bursts += 1 }  // the suite's store is immediate
    store.append("Hello", to: "m1")
    store.turnFinished()
    #expect(bursts == 0)
  }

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

  private func makeStore(_ documents: SettledDocuments) -> MessageStreamStore {
    MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() }, documents: documents)
  }

  @Test func aChangedTextIsParsedAndReplacesItsOwn() {  // a B4 reply that grows
    let documents = SettledDocuments()
    _ = makeStore(documents).document(for: item("m1", text: "Hel"))
    let other = makeStore(documents)
    #expect(other.document(for: item("m1", text: "Hello")) == MarkdownParser.parse("Hello"))
    #expect(other.settledParses == 1 && documents.bytes == 5)
  }

  /// The live store takes over a page whose replies the page's own store has parsed.
  @Test func aSecondStoreOnTheCacheDoesNotParse() {
    let documents = SettledDocuments()
    let (page, live) = (makeStore(documents), makeStore(documents))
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
    let (live, page) = (makeStore(documents), makeStore(documents))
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
    let first = makeStore(documents)
    _ = first.document(for: a)
    _ = first.document(for: b)
    #expect(documents.bytes == 8)  // UTF-8 bytes, not characters
    _ = makeStore(documents).document(for: a)  // read again: now newer than b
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
    // A thread that only gave way is kept again when it is read again.
    _ = makeStore(documents).document(for: b)
    #expect(documents.document(for: b, text: "bbbb") != nil && documents.bytes == 4)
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
    // A deleted thread's page, still on screen for a moment, draws a reply it had not drawn before.
    let page = makeStore(documents)
    for reply in replies.prefix(2) { _ = page.document(for: reply) }
    #expect(page.settledParses == 2)
    #expect(documents.bytes == "Reply of c".utf8.count)
    model.forgetWorkspace()
    #expect(documents.bytes == 0)
    await model.disconnect()
  }

  /// A thread deleted elsewhere while the link was down is only missing from the next snapshot.
  @Test func aThreadMissingFromASnapshotLeavesNoText() async throws {
    let transport = ScriptedTransport()
    let threads = ["a", "b"].map { PhoneFixture.thread($0, owner: nil) }
    let model = try await Phone.macModel(transport, threads: threads)
    let replies = ["a", "b"].map { reading(transport, $0) }
    await model.openThread(id: "a")
    for reply in replies { _ = model.streams.document(for: reply) }
    let documents = model.streams.documents
    transport.set(threads: [threads[0]])
    try await model.refreshSnapshot()
    #expect(documents.document(for: replies[1], text: "Reply of b") == nil)
    #expect(documents.document(for: replies[0], text: "Reply of a") != nil)
    await model.disconnect()
  }
}
