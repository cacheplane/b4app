import XCTest

extension XCUIApplication {
  /// Launches the app without Xcode's copy of its log. Xcode starts an app it tests with
  /// `OS_ACTIVITY_DT_MODE=YES`, and the app then also writes every log line to stderr on the thread that
  /// logs it. XCTest logs as it walks the accessibility tree to answer a look, on the app's main thread, so
  /// each look also paid for the copy: 2.2 million lines in one hosted run (D-423). The lines still
  /// reach the Simulator's log, where `Scripts/collect_layout_trace.py` reads the `LAYOUT-TRACE` ones.
  @MainActor func launchQuietly() {
    launchEnvironment["OS_ACTIVITY_DT_MODE"] = "NO"
    launch()
  }
}

extension XCUIElement {
  /// Whether the element exists within `timeout`, looking first and then every 0.1 s.
  /// XCTest's `waitForExistence` took at least a second even for an element already on screen: 267 of
  /// the 275 waits in the two UI suites took 0.9 to 1.6 s (main e04f5f8, run 43612368923). The
  /// condition and the timeout are the same; only the time between looks is shorter.
  @MainActor func appears(within timeout: TimeInterval) -> Bool { settles(to: true, within: timeout) }

  /// Whether the element is gone within `timeout`, looked for the same way.
  @MainActor func disappears(within timeout: TimeInterval) -> Bool { settles(to: false, within: timeout) }

  @MainActor private func settles(to wanted: Bool, within timeout: TimeInterval) -> Bool {
    let deadline = Date.now.addingTimeInterval(timeout)
    repeat {
      let began = Date.now
      if exists == wanted { return true }
      pause(afterLookStartedAt: began, atLeast: 0.1)
    } while Date.now < deadline
    // One look after the deadline: a slow look must not end the wait on its own (the gate record
    // 2026-11-14-layout-shards-hosted).
    return exists == wanted
  }
}

/// Wait between two looks at the app: `minimum`, or as long as the last look took if that was longer.
/// XCTest answers every look (`exists`, `frame`, a query) on the app's main thread, walking the app's
/// accessibility tree; on a hosted runner a look took seconds, and looks every 0.1 s held the app's
/// main thread almost wholly (102 of 107 samples in one, run 48923779428), so the app could not draw
/// what the test waited for. Pausing as long as the look leaves the app at least half its main thread.
@MainActor func pause(afterLookStartedAt began: Date, atLeast minimum: TimeInterval) {
  let look = Date.now.timeIntervalSince(began)
  RunLoop.current.run(until: Date.now.addingTimeInterval(max(minimum, look)))
}

/// The element's frame once two looks agree: the keyboard carries the field up, and the list with it.
@MainActor func settledFrame(_ element: XCUIElement) -> CGRect {
  let deadline = Date.now.addingTimeInterval(10)
  var last = CGRect.null
  while Date.now < deadline {
    let began = Date.now
    let frame = element.frame
    if frame == last { return frame }
    last = frame
    pause(afterLookStartedAt: began, atLeast: 0.25)
  }
  return last
}

/// A swipe right that the system's Back takes from the content area: a slow drag from `fromX` to 95%
/// of the screen's width at height `y`, in points.
///
/// Back finishes only when the page has been carried past the middle of the screen (or is still moving
/// fast at release), and the page starts to follow about 30 pt after the finger does. A slow drag from
/// 20% to 80% of the width carried it 213 pt of an iPhone 17 Pro's 402 pt, 53%, and XCTest's slow drag
/// is nearly at rest when it lifts: a probe on the same phone went back from 46% and did not from 43%
/// (`docs/verification/2026-12-14-tab-gesture-tests-on-hosted-runners.md`). On a hosted runner a few
/// points more before the page followed left it short, and Back was undone (run 49353982767). XCTest's
/// fast and default drags over that distance never finished it either (D-288). This drag carries the
/// page about 290 pt, 72%.
@MainActor func swipeBack(_ app: XCUIApplication, fromX: CGFloat, y: CGFloat) {
  let origin = app.coordinate(withNormalizedOffset: .zero)
  let start = origin.withOffset(CGVector(dx: fromX, dy: y))
  let end = origin.withOffset(CGVector(dx: app.frame.width * 0.95, dy: y))
  start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
}
