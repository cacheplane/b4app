import StreamingMarkdown
import Synchronization
import Testing

@testable import WorkspaceUI

@Suite @MainActor struct MessageStreamTests {
  @Test func immediatePacingShowsEachDeltaAtOnce() {
    let stream = MessageStream(pacing: .immediate, ticker: ManualTicker())
    stream.append("# Hi\n\nthe")
    #expect(stream.shown == "# Hi\n\nthe")
    #expect(stream.document.blocks.count == 2)
  }

  @Test func pacedRevealMovesByATwelfthOfTheBacklogPerTick() {
    let ticker = ManualTicker()
    let stream = MessageStream(pacing: .paced, ticker: ticker)
    stream.append(String(repeating: "a", count: 120))
    #expect(stream.shown.isEmpty && ticker.running)
    ticker.fire()
    #expect(stream.shown.count == 10)  // ceil(120 / 12)
    ticker.fire()
    #expect(stream.shown.count == 20)  // 10 + ceil(110 / 12)
  }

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

  /// No time, or a clock that went back, shows nothing and takes nothing from the time that comes after.
  @Test func timeThatDidNotPassCountsForNothing() {
    var pace = RevealPace()
    let none = [Duration.zero, .seconds(-5)].map { pace.advance(by: $0, backlog: 120, minimumStep: 1) }
    #expect(none == [0, 0])
    let one = pace.advance(by: RevealPace.beat, backlog: 120, minimumStep: 1)
    #expect(one == 10)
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

  @Test func aSmallBacklogTricklesOneCharacterPerTickAndTheTickerStopsWhenEmpty() {
    let ticker = ManualTicker()
    let stream = MessageStream(pacing: .paced, ticker: ticker)
    stream.append("abc")
    ticker.fire(3)
    #expect(stream.shown == "abc" && !ticker.running)
    stream.append("d")
    #expect(ticker.running)
  }

  @Test func completionDrainsWithinNineTicksAndFinishesOnce() {
    let ticker = ManualTicker()
    let stream = MessageStream(pacing: .paced, ticker: ticker)
    stream.append(String(repeating: "a", count: 900) + " **bo")
    stream.complete(finalText: stream.received)
    #expect(stream.phase == .streaming)
    ticker.fire(9)
    #expect(stream.shown == stream.received && stream.phase == .complete && !ticker.running)
    #expect(stream.document == MarkdownParser.parse(stream.received))  // no guess left: "**bo" literal
  }

  @Test func aFinalTextThatExtendsTheReceivedTextIsAppended() {
    let stream = MessageStream(pacing: .immediate, ticker: ManualTicker())
    stream.append("Hello")
    stream.complete(finalText: "Hello there")
    #expect(stream.shown == "Hello there" && stream.phase == .complete)
  }

  @Test func aFinalTextThatDiffersReplacesTheTextAtOnce() {
    let ticker = ManualTicker()
    let stream = MessageStream(pacing: .paced, ticker: ticker)
    stream.append("Hello wor")
    ticker.fire(2)
    stream.complete(finalText: "Goodbye")
    #expect(stream.shown == "Goodbye" && stream.phase == .complete)
    #expect(stream.document == MarkdownParser.parse("Goodbye"))
  }

  @Test func aStaleFinalTextRemovesNothing() {
    let stream = MessageStream(pacing: .immediate, ticker: ManualTicker())
    stream.append("Hello there")
    stream.complete(finalText: "Hel")
    #expect(stream.shown == "Hello there" && stream.phase == .complete)
    stream.complete(finalText: "")
    stream.append("x")
    #expect(stream.shown == "Hello there")
  }

  @Test func aRevealedPrefixIsNotReplayed() {
    let ticker = ManualTicker()
    let stream = MessageStream(pacing: .paced, ticker: ticker, revealedPrefix: "Hello the")
    stream.append("Hello there, friend")
    #expect(stream.shown == "Hello the")
    let other = MessageStream(pacing: .paced, ticker: ManualTicker(), revealedPrefix: "Hello")
    other.append("Goodbye")
    #expect(other.shown.isEmpty)
  }

  @Test func switchingToImmediateRevealsEverything() {
    let ticker = ManualTicker()
    let stream = MessageStream(pacing: .paced, ticker: ticker)
    stream.append(String(repeating: "a", count: 500))
    stream.pacing = .immediate
    #expect(stream.shown.count == 500 && !ticker.running)
  }

  @Test func aRevealNeverCutsAGrapheme() {
    let ticker = ManualTicker()
    let stream = MessageStream(pacing: .paced, ticker: ticker)
    let family = "👨‍👩‍👧‍👦"
    let scalars = Array(family.unicodeScalars)
    stream.append(String(String.UnicodeScalarView(scalars.prefix(3))))  // a delta ending mid-grapheme
    stream.append(String(String.UnicodeScalarView(scalars.dropFirst(3))) + "e\u{301}")
    var seen: [String] = []
    while ticker.running {
      ticker.fire()
      seen.append(stream.shown)
    }
    #expect(seen.allSatisfy { $0.isEmpty || $0 == family || $0 == family + "e\u{301}" })
  }

  @Test func onRevealFiresOncePerReveal() {
    let ticker = ManualTicker()
    let stream = MessageStream(pacing: .paced, ticker: ticker)
    var count = 0
    stream.onReveal = { count += 1 }
    stream.append(String(repeating: "a", count: 30))
    #expect(count == 0)
    ticker.fire()
    #expect(count == 1)
    ticker.fire(2)
    #expect(count == 3)
    stream.pacing = .immediate
    #expect(count == 4)
  }

  @Test func aDiscardedStreamIsNotKeptAliveByItsTicker() {
    let ticker = DisplayTicker()
    weak var weakStream: MessageStream?
    do {
      let stream = MessageStream(pacing: .paced, ticker: ticker)
      stream.append("abc")
      weakStream = stream
    }
    #expect(weakStream == nil)
    ticker.stop()
  }

  @Test func aLaterDeltaThatExtendsARevealedGraphemeIsRevealed() {
    let ticker = ManualTicker()
    let stream = MessageStream(pacing: .paced, ticker: ticker)
    stream.append("e")
    while ticker.running { ticker.fire() }
    #expect(stream.shown == "e")
    stream.append("\u{301}")
    while ticker.running { ticker.fire() }
    #expect(stream.shown == "e\u{301}")
    stream.complete(finalText: "e\u{301}")
    #expect(stream.phase == .complete)
    #expect(stream.document == MarkdownParser.parse("e\u{301}"))
  }

  @Test func aSplitEmojiSequenceIsCompletedByALaterDelta() {
    let ticker = ManualTicker()
    let stream = MessageStream(pacing: .paced, ticker: ticker)
    let family = "👨‍👩‍👧‍👦"
    let scalars = Array(family.unicodeScalars)
    stream.append(String(String.UnicodeScalarView(scalars.prefix(1))))
    while ticker.running { ticker.fire() }
    stream.append(String(String.UnicodeScalarView(scalars.dropFirst(1))))
    while ticker.running { ticker.fire() }
    #expect(stream.shown == family)
    stream.complete(finalText: family)
    #expect(stream.document == MarkdownParser.parse(family))
  }

  @Test func completingRightAfterAnExtensionDrainsAndFinishesOnce() {
    let ticker = ManualTicker()
    let stream = MessageStream(pacing: .paced, ticker: ticker)
    stream.append("caf")
    stream.append("e")
    ticker.fire(4)
    stream.append("\u{301}")
    stream.complete(finalText: "cafe\u{301} au lait")
    ticker.fire(9)
    #expect(stream.shown == "cafe\u{301} au lait" && stream.phase == .complete && !ticker.running)
    #expect(stream.document == MarkdownParser.parse("cafe\u{301} au lait"))
  }

  @Test func aCompletionWithNoDeltaHonoursTheRevealedPrefix() {
    let ticker = ManualTicker()
    let stream = MessageStream(pacing: .paced, ticker: ticker, revealedPrefix: "Hello")
    stream.complete(finalText: "Hello there")
    #expect(stream.shown == "Hello")
    ticker.fire(9)
    #expect(stream.shown == "Hello there" && stream.phase == .complete)
  }

  @Test func aStoppedDisplayTickerDoesNotTickAgain() async throws {
    let frames = ManualFrames()
    let ticker = DisplayTicker(frame: { try await frames.wait() })
    var ticks = 0
    ticker.onTick = { _ in ticks += 1 }
    ticker.start()
    await frames.requested()
    frames.release()
    await frames.requested()  // the loop ticked and waits for the next frame
    #expect(ticks == 1)

    // The frame is released and the ticker stopped before the loop runs again: it ends untouched.
    let loop = try #require(ticker.task)
    frames.release()
    ticker.stop()
    await loop.value
    #expect(ticks == 1 && frames.waiting == 0)
  }

  @Test func restartingADisplayTickerRunsOneLoop() async throws {
    let frames = ManualFrames()
    let ticker = DisplayTicker(frame: { try await frames.wait() })
    var ticks = 0
    ticker.onTick = { _ in ticks += 1 }
    for _ in 0..<5 {
      ticker.start()
      ticker.stop()
    }
    ticker.start()
    for frame in 1...3 {
      await frames.requested()
      #expect(frames.waiting == 1)  // one loop asks for frames; the stopped ones ended
      frames.release()
      await frames.requested()
      #expect(ticks == frame)
    }
    ticker.stop()
  }

  /// The ticker measures from the start that began its loop: neither a second `start()` nor idle time counts.
  /// The clock is read before the tick, so the time a tick's own work takes is in the next one.
  @Test func aDisplayTickerReportsTheTimeSinceTheLastTick() async {
    let frames = ManualFrames()
    var time = ContinuousClock.now
    var elapsed: [Duration] = []
    let ticker = DisplayTicker(frame: { try await frames.wait() }, now: { time })
    ticker.onTick = {
      elapsed.append($0)
      if elapsed.count == 1 { time += .milliseconds(5) }  // the first tick's work
    }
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
    #expect(elapsed == [.milliseconds(40), .milliseconds(15), .milliseconds(16)])
  }

  /// A reply that ends and another that begins inside one tick: the new loop measures from its own start.
  @Test func aDisplayTickerRestartedInsideATickMeasuresFromThere() async {
    let frames = ManualFrames()
    var time = ContinuousClock.now
    var elapsed: [Duration] = []
    let ticker = DisplayTicker(frame: { try await frames.wait() }, now: { time })
    ticker.onTick = { [weak ticker] passed in
      elapsed.append(passed)
      guard elapsed.count == 1 else { return }
      time += .milliseconds(7)
      ticker?.stop()
      ticker?.start()
    }
    ticker.start()
    for wait in [Duration.milliseconds(40), .milliseconds(10)] {
      await frames.requested()
      time += wait
      frames.release()
      await frames.requested()
    }
    ticker.stop()
    #expect(elapsed == [.milliseconds(40), .milliseconds(10)])  // not 17
  }
}

/// A `DisplayTicker` frame the test releases by hand. A cancelled wait throws, as `Task.sleep` does.
private final class ManualFrames: Sendable {
  private struct State {
    var waiting: [Int: CheckedContinuation<Void, any Error>] = [:]
    var next = 0
    var watchers: [CheckedContinuation<Void, Never>] = []
  }
  private let state = Mutex(State())

  /// The frames being waited for now.
  var waiting: Int { state.withLock { $0.waiting.count } }

  func wait() async throws {
    let id = state.withLock { state in
      state.next += 1
      return state.next
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        let watchers = state.withLock { state -> [CheckedContinuation<Void, Never>]? in
          // Cancelled before it waited: `onCancel` found nothing to end.
          if Task.isCancelled { return nil }
          state.waiting[id] = continuation
          defer { state.watchers = [] }
          return state.watchers
        }
        guard let watchers else { return continuation.resume(throwing: CancellationError()) }
        for watcher in watchers { watcher.resume() }
      }
    } onCancel: {
      state.withLock { $0.waiting.removeValue(forKey: id) }?.resume(throwing: CancellationError())
    }
  }

  /// Returns once a frame is being waited for.
  func requested() async {
    await withCheckedContinuation { (watcher: CheckedContinuation<Void, Never>) in
      let now = state.withLock { state in
        if !state.waiting.isEmpty { return true }
        state.watchers.append(watcher)
        return false
      }
      if now { watcher.resume() }
    }
  }

  /// Ends every frame being waited for.
  func release() {
    let released = state.withLock { state in
      defer { state.waiting = [:] }
      return Array(state.waiting.values)
    }
    for continuation in released { continuation.resume() }
  }
}
