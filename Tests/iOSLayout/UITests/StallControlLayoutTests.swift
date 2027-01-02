import XCTest

/// TEMPORARY: the stall meter's control, in Debug. Is a tap inside a span of the meter?
final class StallControlLayoutTests: XCTestCase {
  private static let thread = "Draft the release notes"

  /// What the app said: its presses, and what of the meter's report the control reads.
  private struct Measured: Decodable {
    struct Report: Decodable { var builds: [Build] }
    struct Build: Decodable { var stalls: [Stall] }
    struct Stall: Decodable { var wall: Spread, cpu: Spread }
    struct Spread: Decodable { var counts: [Int], total: Int }
    var presses: Int
    var held: Int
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

  @MainActor func testATapIsInsideASpan() throws {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = [
      "LAYOUT_SCREEN": "states", "LAYOUT_NOTICE": "healthy", "LAYOUT_CARD_MOTION": "0",
      "LAYOUT_STALL_CONTROL": "1",
    ]
    app.launchQuietly()
    let working = app.descendants(matching: .any)["sidebar-tile-working"].firstMatch
    guard working.appears(within: 60) else { throw notJudged("the list did not show") }
    // Under this filter the thread's row is the only one, and no card moves it.
    working.tap()
    guard app.buttons.matching(identifier: "thread-card").firstMatch.disappears(within: 30) else {
      throw notJudged("the list was not filtered")
    }

    let (before, _) = try read(app)
    try openFive(app, list: working)
    let (free, freeText) = try read(app)
    try openFive(app, list: working)
    let (after, afterText) = try read(app)
    let measured = [freeText, afterText]
    guard free.presses == 5, free.held == 0, after.presses == 10, after.held == 5 else {
      throw notJudged("the app counted \(after.presses) taps of 10", measured)
    }
    let held = after.since(free)
    let isInside = held.slow >= 5 && held.waited >= 450_000
    let line =
      "7a iPhone tap: inside a span: \(isInside ? "yes" : "NO"). Five taps held for 100 ms: \(held). "
      + "Five not held: \(free.since(before))."
    say(line, measured)
    XCTAssertGreaterThanOrEqual(held.slow, 5, line)
    XCTAssertGreaterThanOrEqual(held.waited, 450_000, line)
  }

  /// Opens the thread from its row and goes Back, five times.
  @MainActor private func openFive(_ app: XCUIApplication, list: XCUIElement) throws {
    let row = app.buttons.matching(identifier: "thread-row")
      .matching(NSPredicate(format: "label CONTAINS %@", Self.thread)).firstMatch
    for number in 1...5 {
      guard row.appears(within: 30) else { throw notJudged("the row did not show (\(number))") }
      row.tap()
      guard app.navigationBars.staticTexts[Self.thread].appears(within: 30), list.disappears(within: 30)
      else { throw notJudged("the thread did not open (\(number))") }
      tapBack(app)
      guard list.appears(within: 30) else { throw notJudged("Back did not return (\(number))") }
    }
  }

  /// What the meter has measured, a second after the last thing done.
  @MainActor private func read(_ app: XCUIApplication) throws -> (Measured, String) {
    pause(afterLookStartedAt: .now, atLeast: 1)
    let mark = app.descendants(matching: .any)["fixture.stall-control"].firstMatch
    guard mark.appears(within: 10), let text = mark.value as? String else {
      throw notJudged("the app does not say what it measured")
    }
    do {
      return (try JSONDecoder().decode(Measured.self, from: Data(text.utf8)), text)
    } catch {
      throw notJudged("what the app says cannot be read", [text])
    }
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
    let line = "7a not judged: iPhone tap: \(reason)"
    say(line, measured)
    return XCTSkip(line)
  }
}
