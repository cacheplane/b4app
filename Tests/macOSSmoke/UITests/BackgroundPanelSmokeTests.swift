import AppKit
import XCTest

/// The Mac's right panel at the smallest window, in the shipped root view over the real coordinator:
/// its top-row button answers a click, opening it leaves the window as wide as it was while the sidebar
/// gives way, and the palette's "Show Background Tasks" opens it
/// (`docs/verification/2026-12-19-background-tasks-mac-window-checks.md`, findings 1 to 3).
final class BackgroundPanelSmokeTests: XCTestCase {
  @MainActor func testThePanelOpensFromItsButtonAndThePaletteAtTheSmallestWindow() async throws {
    continueAfterFailure = false
    let fixture = try await SmokeFixture.start(in: self)
    addTeardownBlock { @MainActor in try await fixture.stop(in: self) }
    let app = XCUIApplication()
    addTeardownBlock { @MainActor in
      if app.state == .runningForeground || app.state == .runningBackground { app.terminate() }
    }
    // Not held at 740: a window that widened for the panel would be put back, and pass.
    app.launchEnvironment = [
      "SMOKE_SOCKET": fixture.socket, "SMOKE_WIDTH": "740", "SMOKE_HEIGHT": "600", "SMOKE_HOLD_SIZE": "0",
    ]
    try launchWithWindow(app)
    try requireElement(app.buttons.matching(identifier: "thread-row").firstMatch, in: app, timeout: 30)

    let window = app.windows.firstMatch
    let palette = app.descendants(matching: .any)["search-palette"]
    let field = app.textFields["palette-field"]
    let rows = app.buttons.matching(identifier: "palette-row")
    let panel = app.descendants(matching: .any)["inspector-panel"]
    let toggle = app.buttons["inspector-toggle"]
    let sidebar = app.descendants(matching: .any)["sidebar-column"]

    // Open the fixture's thread, so the palette offers its "Show Background Tasks".
    app.typeKey("k", modifierFlags: .command)
    try requireElement(field, in: app)
    app.typeText("arch")
    try await wait("the thread to be found") { rows.firstMatch.label.contains("Archived recovery fixture") }
    app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
    XCTAssertTrue(palette.disappears(within: 5))
    try requireElement(app.textViews["composer"], in: app)
    XCTAssertFalse(panel.exists)
    XCTAssertEqual(window.frame.width, 740, accuracy: 1)

    // The button, clicked where it is drawn, opens the panel: a search drawn over it would open the
    // palette instead.
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    try requireElement(panel, in: app)
    XCTAssertFalse(palette.exists, "the click on the panel's button opened the palette")
    snap(app, "panel-open-at-minimum")
    // One side fits at 740: the sidebar gives way, its toggle goes to the thread's row, New thread
    // leaves with it, and the window stays as wide as it was.
    XCTAssertTrue(sidebar.disappears(within: 5), "the sidebar did not give way")
    XCTAssertEqual(window.frame.width, 740, accuracy: 1)
    for identifier in ["sidebar-toggle", "command-center", "inspector-toggle"] {
      let button = app.descendants(matching: .any)[identifier]
      XCTAssertTrue(button.exists && button.isHittable, "\(identifier) left the top row")
    }
    let newThread = app.buttons["new-thread-toolbar"]
    XCTAssertFalse(newThread.exists && newThread.isHittable, "New thread shows without the sidebar")

    // Closed from its button, then opened from the palette's Commands.
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    XCTAssertTrue(panel.disappears(within: 5))
    // The side that gave way is back with the room.
    try requireElement(sidebar, in: app)
    try requireElement(newThread, in: app)
    app.typeKey("p", modifierFlags: [.command, .shift])
    try requireElement(field, in: app)
    app.typeText("background")
    try await wait("Show Background Tasks to lead") {
      rows.firstMatch.label.hasPrefix("Show Background Tasks")
    }
    app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
    XCTAssertTrue(palette.disappears(within: 5))
    try requireElement(panel, in: app)
    snap(app, "panel-from-palette")
  }

  @MainActor private func snap(_ app: XCUIApplication, _ name: String) {
    let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
    screenshot.name = "background-panel-\(name)"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  @MainActor private func wait(
    _ what: String, timeout: Duration = .seconds(8), _ condition: @MainActor () async throws -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + timeout
    while !((try? await condition()) ?? false) {
      guard ContinuousClock.now < deadline else {
        XCTFail("Timed out waiting for \(what)")
        throw NSError(domain: "SmokeAssertion", code: 6)
      }
      try await Task.sleep(for: .milliseconds(100))
    }
  }
}
