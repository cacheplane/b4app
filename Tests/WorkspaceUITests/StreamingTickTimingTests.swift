#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The time one tick of a paced reveal takes in a hosted thread with the Mac's card: the delta, the
  /// reveal, the parse and the layout that follows, in a thread of one turn and of 75. It is the main
  /// thread's CPU time, over the whole thread view, so its numbers do not compare with those from before the
  /// card was hosted, which were elapsed time over the transcript alone. A guard against a gross regression,
  /// not a frame-time measurement of the running app, and CI does not run it. `B4APP_TIMING_DIR=<dir>` also
  /// writes the numbers to `<dir>/streaming-tick-<turns>.json`.
  @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_TIMING"] != nil)) @MainActor
  struct StreamingTickTimingTests {
    @Test(arguments: [1, 75]) func aTickOfAPacedRevealIsCheap(turns: Int) async throws {
      // With Reduce Motion on, the reply would be shown as it arrives, with no tick.
      SystemMotion.on()
      let live = try await WorkloadModel(
        TranscriptWorkload(seed: 5, turns: turns, toolsPerTurn: 3, textLength: 200, mix: .tools))
      // Not a `HostedScreen`, whose accessibility tree would be timed too.
      let size = CGSize(width: 720, height: 480)
      let window = SnapshotWindow(
        rootView: ThreadCardViewTests.Live(model: live.model).frame(width: size.width, height: size.height),
        untitled: true, size: size, simulatesVisibleWindow: true)
      defer { window.close() }
      let root = window.host
      let deadline = ContinuousClock.now + .seconds(30)
      while !live.isAtRest {
        try #require(ContinuousClock.now < deadline, "the thread's read did not end")
        await pass(root)
      }
      for _ in 0..<10 { await pass(root) }

      // Every block kind three times over, arriving 24 characters a tick, as a fast stream would.
      let streams = live.model.streams
      #expect(streams.pacing == .paced)
      let native = "n-a\(turns)"
      let reply = Array(repeating: TranscriptWorkload.everyKind, count: 3).joined(separator: "\n\n")
      var rest = Substring(reply)
      var times: [UInt64] = []
      func tick(_ delta: String = "") async {
        let start = threadTime()
        streams.append(delta, to: native)
        live.ticker.fire()
        root.layoutSubtreeIfNeeded()
        turnRunLoop()
        // Work SwiftUI deferred to the run loop is laid out here.
        root.layoutSubtreeIfNeeded()
        times.append(threadTime() - start)
        await Task.yield()
      }
      #if DEBUG
        let thread = live.workload.detail.thread.id
        let bodies = RenderWork.counts(of: thread)[.blockBodies] ?? 0
      #endif
      while !rest.isEmpty {
        let delta = String(rest.prefix(24))
        rest = rest.dropFirst(24)
        await tick(delta)
      }
      streams.complete(native, finalText: reply)
      while live.ticker.running { await tick() }
      #expect(streams.stream(for: native)?.shown == reply)
      #if DEBUG
        #expect((RenderWork.counts(of: thread)[.blockBodies] ?? 0) > bodies, "the ticks drew no block")
        #expect((RenderWork.counts(of: thread)[.cards] ?? 0) > 0, "no card was drawn")
      #endif

      func ms(_ nanoseconds: UInt64) -> Double { Double(nanoseconds) / 1e6 }
      let sorted = times.sorted()
      let median = ms(sorted[sorted.count / 2])
      let worst = ms(sorted[sorted.count - 1])
      #expect(worst < 250, "worst tick \(worst) ms, median \(median) ms, \(times.count) ticks")
      if let directory = ProcessInfo.processInfo.environment["B4APP_TIMING_DIR"] {
        let numbers: [String: Double] = [
          "ticks": Double(times.count), "characters": Double(reply.count), "medianMs": median,
          "p95Ms": ms(sorted[sorted.count * 95 / 100]), "worstMs": worst,
        ]
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: numbers, options: [.sortedKeys, .prettyPrinted])
          .write(to: URL(fileURLWithPath: "\(directory)/streaming-tick-\(turns).json"))
      }
      await live.model.disconnect()
    }

    private func pass(_ root: NSView) async {
      root.layoutSubtreeIfNeeded()
      turnRunLoop()
      await Task.yield()
    }

    /// Synchronous by design: `RunLoop.run` is unavailable from async code.
    private func turnRunLoop() { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
  }

  /// The calling thread's CPU time in nanoseconds.
  private func threadTime() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }
#endif
