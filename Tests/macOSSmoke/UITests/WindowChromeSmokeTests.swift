import AppKit
import XCTest

/// The Mac window's three columns (`MacShell`) under real mouse events, in a window and in full screen:
/// the top rows' buttons, the search, New thread and a card's Hide answer clicks, a divider and an empty
/// stretch of a top row follow a drag, and a double click there zooms
/// (`docs/superpowers/specs/2026-12-25-mac-window-chrome-design.md`).
///
/// The windows are the suite's desktop size, 1000 by 600 in CI. The widths waited for are
/// `WindowColumns`' at that size: both sides fit from 960, and the middle keeps 480.
final class WindowChromeSmokeTests: XCTestCase {
  @MainActor func testTheTopRowAnswersARealHand() async throws {
    continueAfterFailure = false
    let desktop = try desktopSize()
    let (app, _) = try await launch(
      width: desktop.width, height: desktop.height, reading: .failed)
    let window = app.windows.firstMatch
    let sidebar = app.descendants(matching: .any)["sidebar-column"]
    let panel = app.descendants(matching: .any)["inspector-panel"]
    let lights = window.buttons[XCUIIdentifierCloseWindow].frame
    XCTAssertEqual(lights.midY - window.frame.minY, 26, accuracy: 1, "the traffic lights' centre")

    try await toggleAndSearch(app, "in a window")
    try await hideTheCard(app)

    click(app.buttons["new-thread-toolbar"])
    try requireElement(app.descendants(matching: .any)["new-thread"], in: app)
    snap(app, "new-thread")

    row(app, "Archived recovery fixture").click()
    try requireElement(app.staticTexts["thread-title"], in: app)
    try requireElement(app.textViews["composer"], in: app)
    // The sidebar's divider, while the panel is closed: it then reaches 400 at any width from 880, but
    // with both sides open in a 1000 pt window the middle is already at 480 and it cannot widen.
    let divider = app.descendants(matching: .any)["sidebar-resize"]
    let grip = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let before = sidebar.frame.width
    XCTAssertEqual(before, 240, accuracy: 1)
    grip.press(
      forDuration: 0.1, thenDragTo: grip.withOffset(CGVector(dx: 100, dy: 0)), withVelocity: .slow,
      thenHoldForDuration: 0.2)
    try await wait("the sidebar to be 340 wide") { abs(sidebar.frame.width - 340) <= 2 }
    snap(app, "sidebar-dragged")
    divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleClick()
    try await wait("the sidebar's own width again") { abs(sidebar.frame.width - 240) <= 1 }

    // The panel takes 300, or what the sidebar's 240 and the middle's 480 leave: 280 of 1000.
    click(app.buttons["inspector-toggle"])
    try requireElement(panel, in: app)
    let middle = app.descendants(matching: .any)["thread-column"]
    let panelWidth = min(300, CGFloat(desktop.width) - 240 - 480)
    try await wait("the middle beside a \(panelWidth) pt panel") {
      abs(middle.frame.width - (CGFloat(desktop.width) - 240 - panelWidth)) <= 1
    }
    XCTAssertEqual(
      window.frame.width, CGFloat(desktop.width), accuracy: 1, "opening a side resized the window")
    snap(app, "both-sides")

    try await threadActions(app)

    // Full screen, and back.
    let resting = window.buttons[XCUIIdentifierCloseWindow].frame
    let size = window.frame.size
    try fullScreen(app, "Enter Full Screen")
    try await wait("full screen", timeout: .seconds(15)) { window.frame.width > size.width + 1 }
    try await Task.sleep(for: .seconds(1))
    snap(app, "full-screen")
    try await toggleAndSearch(app, "in full screen")
    click(app.buttons["inspector-toggle"])
    XCTAssertTrue(panel.disappears(within: 5), "the panel's toggle in full screen")
    click(app.buttons["inspector-toggle"])
    try requireElement(panel, in: app)
    // Out by its key: full screen hides the menu bar, and a click where View was opens another menu.
    // The key is fn F on this macOS and Control-Command-F before it.
    func restored() -> Bool {
      abs(window.frame.width - size.width) <= 1 && abs(window.frame.height - size.height) <= 1
    }
    app.typeKey("f", modifierFlags: .function)
    for _ in 0..<80 where !restored() { try await Task.sleep(for: .milliseconds(100)) }
    if !restored() { app.typeKey("f", modifierFlags: [.command, .control]) }
    try await wait("the window again", timeout: .seconds(15)) { restored() }
    try await wait("the traffic lights in place") {
      let now = window.buttons[XCUIIdentifierCloseWindow].frame
      return abs(now.midX - resting.midX) <= 1 && abs(now.midY - resting.midY) <= 1
    }
    snap(app, "after-full-screen")
  }

  /// Exercise an 80-point drag without putting the window off the runner's display.
  /// Isolate this from alert dismissal, panel changes and double-click preferences.
  @MainActor func testAnEmptyTopRowMovesTheWindowAndBack() async throws {
    continueAfterFailure = false
    let (app, _) = try await launch(width: 820, height: 600)
    let window = app.windows.firstMatch
    let screen = try XCTUnwrap(NSScreen.main).visibleFrame
    let start = window.frame
    let distance: CGFloat = screen.maxX - start.maxX >= start.minX - screen.minX ? 80 : -80
    let target = start.offsetBy(dx: distance, dy: 0)
    XCTAssertGreaterThanOrEqual(target.minX, screen.minX)
    XCTAssertLessThanOrEqual(target.maxX, screen.maxX)
    for expected in [target, start] {
      let before = window.frame
      let empty = emptyStretch(app)
      let offset = CGVector(dx: expected.minX - before.minX, dy: 0)
      empty.press(
        forDuration: 0.1, thenDragTo: empty.withOffset(offset), withVelocity: .slow,
        thenHoldForDuration: 0.2)
      do {
        try await wait("the window to move from \(before) to \(expected) on \(screen)") {
          abs(window.frame.minX - expected.minX) <= 3
        }
      } catch {
        snap(app, "drag-missed")
        throw error
      }
      XCTAssertEqual(window.frame.minY, start.minY, accuracy: 3)
      XCTAssertEqual(window.frame.size, start.size)
    }
  }

  /// One double click zooms once and stays there; the next puts the window back. Only where the system's
  /// title bar setting is its default, zoom.
  @MainActor func testADoubleClickOnTheTopRowZoomsOnce() async throws {
    if let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick"), action != "Maximize" {
      throw XCTSkip("This Mac's title bar double click is set to \(action)")
    }
    continueAfterFailure = false
    let (app, _) = try await launch(width: 900, height: 600)
    let window = app.windows.firstMatch
    let resting = window.frame
    let stretch = emptyStretch(app)
    stretch.doubleClick()
    let screen = NSScreen.main?.visibleFrame ?? .zero
    let saw = "from \(resting) on a screen of \(screen), clicked at \(stretch.screenPoint)"
    try await wait("the window to zoom \(saw)") {
      window.frame.width > resting.width + 50 || window.frame.height > resting.height + 50
    }
    try await Task.sleep(for: .seconds(1))
    XCTAssertTrue(
      window.frame.width > resting.width + 50 || window.frame.height > resting.height + 50,
      "the double click zoomed, then unzoomed: \(window.frame)")
    emptyStretch(app).doubleClick()
    try await wait("the window as it was") {
      abs(window.frame.width - resting.width) <= 2 && abs(window.frame.height - resting.height) <= 2
    }
  }

  /// The View menu's two items, by their words and by their shortcuts, and no other sidebar item.
  @MainActor func testTheViewMenuShowsAndHidesTheSides() async throws {
    continueAfterFailure = false
    let desktop = try desktopSize()
    let (app, _) = try await launch(width: desktop.width, height: desktop.height)
    let sidebar = app.descendants(matching: .any)["sidebar-column"]
    let panel = app.descendants(matching: .any)["inspector-panel"]
    let view = app.menuBars.menuBarItems["View"]
    view.click()
    let titles = view.menuItems.allElementsBoundByIndex.map(\.title)
    XCTAssertEqual(titles.filter { $0.contains("Sidebar") }, ["Hide Sidebar"], "\(titles)")
    XCTAssertEqual(titles.filter { $0.contains("Background") }, ["Show Background"], "\(titles)")
    snap(app, "view-menu")
    view.menuItems["Show Background"].click()
    try requireElement(panel, in: app)
    app.typeKey("i", modifierFlags: [.command, .control])
    XCTAssertTrue(panel.disappears(within: 5))
    app.typeKey("s", modifierFlags: [.command, .control])
    XCTAssertTrue(sidebar.disappears(within: 5))
    view.click()
    try requireElement(view.menuItems["Show Sidebar"], in: app)
    view.menuItems["Show Sidebar"].click()
    try requireElement(sidebar, in: app)
  }

  /// The sidebar's toggle and the search, clicked where they are drawn; the sidebar ends shown.
  @MainActor private func toggleAndSearch(_ app: XCUIApplication, _ place: String) async throws {
    let sidebar = app.descendants(matching: .any)["sidebar-column"]
    let row = app.buttons.matching(identifier: "thread-row").firstMatch
    let palette = app.descendants(matching: .any)["search-palette"]
    click(app.buttons["sidebar-toggle"])
    XCTAssertTrue(sidebar.disappears(within: 5), "the sidebar's toggle \(place)")
    XCTAssertFalse(row.exists && row.isHittable, "a hidden row can be clicked \(place)")
    let newThread = app.buttons["new-thread-toolbar"]
    XCTAssertFalse(newThread.exists && newThread.isHittable, "New thread shows without the sidebar \(place)")
    snap(app, "sidebar-hidden \(place)")
    click(app.buttons["sidebar-toggle"])
    try requireElement(sidebar, in: app)
    try await wait("the rows back \(place)") { row.exists && row.isHittable }
    click(app.buttons["command-center"])
    try requireElement(palette, in: app)
    app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
    XCTAssertTrue(palette.disappears(within: 5))
  }

  /// The failed thread's card, hidden by its Hide button, leaves the thread as a plain row. A card is one
  /// element to accessibility, so the button cannot be found by its `card-hide`: it is clicked by
  /// position, at the right end of the card's last line (10 pt of padding, a button 24 pt tall, the word
  /// about 24 wide).
  @MainActor private func hideTheCard(_ app: XCUIApplication) async throws {
    let card = app.descendants(matching: .any)["thread-card"].firstMatch
    try requireElement(card, in: app)
    XCTAssertTrue(card.label.contains("Reading fixture"), card.label)
    snap(app, "card")
    card.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -22, dy: -22))
      .click()
    XCTAssertTrue(card.disappears(within: 5), "the card's Hide")
    try requireElement(row(app, "Reading fixture"), in: app)
    // Opening the thread would have taken its card away too.
    XCTAssertFalse(app.staticTexts["thread-title"].exists, "the click opened the thread")
  }

  /// By the View menu's own item: its key is fn F on this macOS and Control-Command-F before it.
  @MainActor private func fullScreen(_ app: XCUIApplication, _ item: String) throws {
    app.menuBars.menuBarItems["View"].click()
    try requireElement(app.menuItems[item], in: app)
    app.menuItems[item].click()
  }

  @MainActor private func row(_ app: XCUIApplication, _ title: String) -> XCUIElement {
    app.buttons.matching(identifier: "thread-row")
      .matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
  }

  /// The menu by the thread's title: beside it, and Rename and Delete each raise their alert.
  @MainActor private func threadActions(_ app: XCUIApplication) async throws {
    let actions = app.descendants(matching: .any)["thread-actions"].firstMatch
    XCTAssertEqual(
      actions.frame.midY, app.staticTexts["thread-title"].frame.midY, accuracy: 3, "the menu by the title")
    for (item, title) in [("rename", "Rename thread"), ("delete", "Delete thread")] {
      click(actions)
      try requireElement(app.menuItems[item], in: app)
      snap(app, "thread-actions")
      app.menuItems[item].click()
      // In the window: an alert's buttons are mirrored in a Touch Bar, where a click is refused.
      let cancel = app.windows.buttons["Cancel"].firstMatch
      XCTAssertTrue(cancel.appears(within: 5), "\(title): no alert\n\(app.debugDescription)")
      snap(app, "alert-\(item)")
      cancel.click()
      XCTAssertTrue(cancel.disappears(within: 5))
    }
  }

  /// A point of the middle's top row with nothing on it, the sidebar showing: between its divider, which
  /// ends 4 pt in, and the search, which begins 24 pt in at the nearest.
  @MainActor private func emptyStretch(_ app: XCUIApplication) -> XCUICoordinate {
    let window = app.windows.firstMatch
    let column = app.descendants(matching: .any)["thread-column"].frame
    return window.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(dx: column.minX - window.frame.minX + 10, dy: 26))
  }

  /// By position: the pointer lands where the element is drawn, whatever accessibility makes of it.
  @MainActor private func click(_ element: XCUIElement) {
    element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
  }

  /// The size `RecoverySmokeTests` uses: 1200 by 600, and 1000 by 600 on CI's 1024 pt wide display.
  private func desktopSize() throws -> (width: Int, height: Int) {
    let env = ProcessInfo.processInfo.environment
    let width = try XCTUnwrap(Int(env["SMOKE_DESKTOP_WIDTH"] ?? "1200"))
    let height = try XCTUnwrap(Int(env["SMOKE_DESKTOP_HEIGHT"] ?? "600"))
    guard width >= 1000, height >= 600 else { throw NSError(domain: "SmokeAssertion", code: 5) }
    return (width, height)
  }

  @MainActor private func launch(
    width: Int, height: Int, reading: SmokeFixture.Reading? = nil
  ) async throws -> (XCUIApplication, SmokeFixture) {
    let fixture = try await SmokeFixture.start(in: self, reading: reading)
    addTeardownBlock { @MainActor in try await fixture.stop(in: self) }
    let app = XCUIApplication()
    addTeardownBlock { @MainActor in
      if app.state == .runningForeground || app.state == .runningBackground { app.terminate() }
    }
    // Not held to its size: these journeys move and zoom the window, and take it to full screen.
    app.launchEnvironment = [
      "SMOKE_SOCKET": fixture.socket, "SMOKE_WIDTH": String(width), "SMOKE_HEIGHT": String(height),
      "SMOKE_HOLD_SIZE": "0",
    ]
    try launchWithWindow(app)
    try requireElement(app.buttons.matching(identifier: "thread-row").firstMatch, in: app, timeout: 30)
    return (app, fixture)
  }

  @MainActor private func snap(_ app: XCUIApplication, _ name: String) {
    let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
    screenshot.name = "window-chrome-\(name)"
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
