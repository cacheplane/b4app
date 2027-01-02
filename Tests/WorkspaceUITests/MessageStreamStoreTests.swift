import Foundation
import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite @MainActor struct MessageStreamStoreTests {
  let store = MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() })

  /// An assistant reply whose stream is `native`, stored with `text`.
  private func item(_ native: String, text: String) -> DisplayItem {
    DisplayItem(
      id: "item-\(native)", threadId: "th", turnId: "t1", nativeItemId: native, role: .assistant,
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
}
