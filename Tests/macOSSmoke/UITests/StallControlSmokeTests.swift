import Foundation
import XCTest

/// TEMPORARY: the stall meter's control, in Debug. Is a key press inside a span of the meter?
final class StallControlSmokeTests: XCTestCase {
  /// What the app said: its presses, and what of the meter's report the control reads.
  private struct Measured: Decodable {
    struct Report: Decodable { var builds: [Build] }
    struct Build: Decodable { var stalls: [Stall] }
    struct Stall: Decodable { var wall: Spread, cpu: Spread }
    struct Spread: Decodable { var counts: [Int], total: Int }
    var presses: Int
    var held: Int
    var writes: Int
    var report: Report?

    /// How much more it holds than `before`. The last four of the nine buckets are over 100 ms.
    func since(_ before: Measured) -> Change {
      func sum(_ measured: Measured, _ part: (Stall) -> Int) -> Int {
        (measured.report?.builds ?? []).flatMap(\.stalls).reduce(0) { $0 + part($1) }
      }
      func change(_ part: (Stall) -> Int) -> Int { sum(self, part) - sum(before, part) }
      return Change(
        slow: change { $0.wall.counts.dropFirst(5).reduce(0, +) },
        waited: change { $0.wall.total - $0.cpu.total })
    }
  }

  private struct Change: CustomStringConvertible {
    /// The spans over 100 ms.
    var slow: Int
    /// All spans' wall time less their CPU time, in microseconds.
    var waited: Int
    var description: String { "\(slow) spans over 100 ms, \(waited / 1_000) ms more wall than CPU time" }
  }

  @MainActor func testAKeyPressIsInsideASpan() async throws {
    continueAfterFailure = false
    let fixture = try await SmokeFixture.start(in: self)
    addTeardownBlock { @MainActor in try await fixture.stop(in: self) }
    let app = XCUIApplication()
    addTeardownBlock { @MainActor in
      if app.state == .runningForeground || app.state == .runningBackground { app.terminate() }
    }
    app.launchEnvironment = [
      "SMOKE_SOCKET": fixture.socket, "SMOKE_WIDTH": "1100", "SMOKE_DARK": "0", "SMOKE_HEIGHT": "700",
      "SWIFTNIO_STRICT": "1", "SMOKE_STALL_CONTROL": "1",
    ]
    try launchWithWindow(app)
    try requireElement(app.buttons.matching(identifier: "thread-row").firstMatch, in: app, timeout: 30)
    try await Task.sleep(for: .seconds(2))  // what the launch costs is over

    let file = fixture.root.appendingPathComponent("stall-control.json")
    let (before, _) = try await read(1, app, file)
    try await pressFive(app)
    let (free, freeText) = try await read(2, app, file)
    try await pressFive(app)
    let (after, afterText) = try await read(3, app, file)
    let measured = [freeText, afterText]
    guard free.presses == 5, free.held == 0, after.presses == 10, after.held == 5 else {
      throw notJudged("\(after.presses) of 10 presses reached the app", measured)
    }
    let held = after.since(free)
    let isInside = held.slow >= 5 && held.waited >= 450_000
    let line =
      "7a Mac key press: inside a span: \(isInside ? "yes" : "NO"). Five presses held for 100 ms: \(held). "
      + "Five not held: \(free.since(before))."
    say(line, measured)
    XCTAssertGreaterThanOrEqual(held.slow, 5, line)
    XCTAssertGreaterThanOrEqual(held.waited, 450_000, line)
  }

  /// F13, by the character AppKit gives it.
  @MainActor private func pressFive(_ app: XCUIApplication) async throws {
    for _ in 0..<5 {
      app.typeKey("\u{F710}", modifierFlags: [])
      try await Task.sleep(for: .milliseconds(300))
    }
  }

  /// F16, then the file it has the app write, for the `number`th time.
  @MainActor private func read(
    _ number: Int, _ app: XCUIApplication, _ file: URL
  ) async throws -> (Measured, String) {
    app.typeKey("\u{F713}", modifierFlags: [])
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
      if let data = try? Data(contentsOf: file),
        let measured = try? JSONDecoder().decode(Measured.self, from: data), measured.writes == number
      {
        return (measured, String(decoding: data, as: UTF8.self))
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw notJudged("the app did not write its numbers (\(number))")
  }

  /// Attached, since `xcodebuild -quiet` keeps what a test prints out of the log: the script prints every
  /// attached line that starts with "7a ".
  @MainActor private func say(_ line: String, _ measured: [String] = []) {
    let attachment = XCTAttachment(string: ([line] + measured).joined(separator: "\n") + "\n")
    attachment.name = "7a"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// A harness that fails says nothing of the meter, so the test is skipped and not failed.
  @MainActor private func notJudged(_ reason: String, _ measured: [String] = []) -> XCTSkip {
    let line = "7a not judged: Mac key press: \(reason)"
    say(line, measured)
    return XCTSkip(line)
  }
}
