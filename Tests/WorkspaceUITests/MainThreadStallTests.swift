import Foundation
import Testing

@testable import WorkspaceUI

/// The real observers on the real main loop. Lower bounds only: other suites share the main thread.
@Suite(.serialized) @MainActor struct MainThreadStallTests {
  /// A class, since the timer's block is `@Sendable` and may not capture a `var`.
  private final class Seen {
    var spans: [StallRule.Span] = []
    var worked = false
    var done = false
  }

  /// What the loop waits on: with no timer and no source it would return at once. The caller removes it.
  private func heldPort() -> Port {
    let port = Port()
    RunLoop.main.add(port, forMode: .common)
    return port
  }

  /// Runs `work` inside the loop, after a wake, and turns the loop until the meter has seen a wait after it.
  private func spans(during work: @escaping @MainActor () -> Void) -> [StallRule.Span] {
    let port = heldPort()
    defer { RunLoop.main.remove(port, forMode: .common) }
    let seen = Seen()
    let meter = MainThreadStalls(onSpan: {
      seen.spans.append($0)
      if seen.worked { seen.done = true }
    })
    meter.start()
    defer { meter.stop() }
    let timer = Timer(timeInterval: 0.01, repeats: false) { _ in
      MainActor.assumeIsolated {
        work()
        seen.worked = true
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    for _ in 0..<1_000 where !seen.done { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    #expect(seen.done, "the loop never waited after the work")
    return seen.spans
  }

  private func cpuTime() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

  @Test(arguments: 0..<3) func aBlockedThreadIsWallWithoutCPU(_ round: Int) {
    let found = spans { usleep(100_000) }
    #expect(found.contains { $0.wall - $0.cpu >= .milliseconds(90) }, "\(found)")
  }

  @Test(arguments: 0..<3) func aBusyThreadIsBoth(_ round: Int) {
    let found = spans {
      let start = cpuTime()
      while cpuTime() - start < 100_000_000 {}
    }
    #expect(found.contains { $0.wall >= .milliseconds(100) && $0.cpu >= .milliseconds(100) }, "\(found)")
  }

  /// With nothing else to do, the loop turns once more when asked, not at the next event.
  @Test func anotherTurnComesWhenAsked() {
    let port = heldPort()
    defer { RunLoop.main.remove(port, forMode: .common) }
    var waits = 0
    let meter = MainThreadStalls(
      onSpan: { _ in },
      onWait: {
        waits += 1
        return waits < 20
      })
    meter.start()
    defer { meter.stop() }
    // All twenty within one half second, which the timers of an idle loop do not give. Ten tries: another
    // suite's layout can take a whole one.
    for _ in 0..<10 where waits < 20 {
      waits = 0
      RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    }
    #expect(waits >= 20)
  }

  @Test func aStoppedMeterSaysNothing() throws {
    let port = heldPort()
    defer { RunLoop.main.remove(port, forMode: .common) }
    var heard = 0
    let meter = MainThreadStalls(
      onSpan: { _ in heard += 1 },
      onWait: {
        heard += 1
        return false
      })
    meter.start()
    defer { meter.stop() }
    for _ in 0..<1_000 where heard == 0 { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    try #require(heard > 0, "the meter never ran")
    meter.stop()
    heard = 0
    for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    #expect(heard == 0)
  }
}
