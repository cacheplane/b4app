import XCTest

/// Swiping between the iPhone's tabs (D-288): a horizontal swipe on the thread, or on the message
/// capsule, pages to the neighbouring tab; a swipe right on the first tab is the system's Back to the
/// list; a code block that scrolls sideways keeps its own swipe.
final class TabSwipeTests: XCTestCase {
  private let first = ("thread-1", "Fix the login bug")
  private let second = ("thread-2", "Layout thread 02")
  private let third = ("thread-3", "Layout thread 03")

  @MainActor private func launch(reduceMotion: Bool = false) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": "tabs", "LAYOUT_NOTICE": "healthy"]
    if reduceMotion { app.launchEnvironment["LAYOUT_REDUCE_MOTION"] = "1" }
    for (key, value) in ProcessInfo.processInfo.environment where key.hasPrefix("B4TRACE") {
      app.launchEnvironment[key] = value
    }
    app.launch()
    return app
  }

  @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor private func title(_ app: XCUIApplication, _ thread: (String, String)) -> XCUIElement {
    app.navigationBars.staticTexts[thread.1]
  }

  /// Opens a thread from the list and waits for its title.
  @MainActor private func open(_ app: XCUIApplication, _ thread: (String, String)) {
    let row = app.buttons.matching(identifier: "thread-row")
      .matching(NSPredicate(format: "label CONTAINS %@", thread.1)).firstMatch
    XCTAssertTrue(row.appears(within: 60), "The list shows \(thread.1)")
    row.tap()
    XCTAssertTrue(title(app, thread).appears(within: 30))
  }

  @MainActor private func back(_ app: XCUIApplication) {
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(app.buttons["new-thread-dock"].appears(within: 30), "Back returns to the list")
  }

  /// A horizontal drag across the middle of the thread, well away from the screen's edges. `left` is
  /// the finger moving left. The system's Back from the content area began under XCTest's fast and
  /// default drags too, but those ended with too little travel or speed for it to finish (a probe:
  /// it went back on every slow drag and none of the others), so Back is swiped slowly. The plain
  /// thread with tabs off, with no pager and no gate, did the same: back on the slow drag, on none of
  /// four fast or default ones (D-288).
  @MainActor private func swipe(
    _ app: XCUIApplication, left: Bool, velocity: XCUIGestureVelocity = .fast
  ) {
    let y = 0.4
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.8 : 0.2, dy: y))
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: left ? 0.2 : 0.8, dy: y))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: 0)
  }

  /// A quick drag leftwards on `element`, from where its middle line crosses 80% of the screen's width
  /// (a code block's text runs far past the screen).
  @MainActor private func swipeLeft(
    _ app: XCUIApplication, on element: XCUIElement, by distance: CGFloat = 200
  ) {
    let origin = app.coordinate(withNormalizedOffset: .zero)
    let start = origin.withOffset(CGVector(dx: app.frame.width * 0.8, dy: element.frame.midY))
    let end = start.withOffset(CGVector(dx: -distance, dy: 0))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
  }

  /// The title stays `thread`'s for a moment after a swipe that must not page.
  @MainActor private func stays(_ app: XCUIApplication, _ thread: (String, String), _ message: String) {
    pause(afterLookStartedAt: .now, atLeast: 1.5)
    XCTAssertTrue(title(app, thread).exists, message)
  }

  @MainActor func testSwipesPageBetweenTabs() {
    let app = launch()
    journey(app, prefix: "tab-swipe")

    // While the draft is being written the thread does not page, so the keyboard stays.
    editor(app).tap()
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is up")
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3))
    start.press(
      forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.3)),
      withVelocity: .fast, thenHoldForDuration: 0)
    stays(app, third, "A swipe while writing does not page")
    shot(app, "tab-swipe-writing")
    app.terminate()
  }

  /// From the screen's left edge on a tab that is not the first, a swipe right pages to the left tab
  /// rather than going back; on the first tab a swipe right on the message capsule is the system's Back.
  @MainActor func testEdgeAndCapsuleSwipesRight() {
    let app = launch()
    open(app, first)
    back(app)
    open(app, second)
    back(app)
    open(app, third)

    // Slowly, as Back is swiped elsewhere: a slow drag is one that would finish the system's Back.
    let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.4)).withOffset(
      CGVector(dx: 2, dy: 0))
    edge.press(
      forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4)),
      withVelocity: .slow, thenHoldForDuration: 0)
    XCTAssertTrue(title(app, second).appears(within: 10), "A left-edge swipe on the third tab pages left")
    XCTAssertFalse(app.buttons["new-thread-dock"].exists, "It does not go back")
    shot(app, "tab-swipe-edge")

    swipe(app, left: false)
    XCTAssertTrue(title(app, first).appears(within: 10), "A swipe right pages to the first tab")
    let capsule = editor(app)
    XCTAssertTrue(capsule.appears(within: 10))
    let origin = app.coordinate(withNormalizedOffset: .zero)
    let start = origin.withOffset(CGVector(dx: capsule.frame.minX + 20, dy: capsule.frame.midY))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: app.frame.width * 0.6, dy: 0)),
      withVelocity: .slow, thenHoldForDuration: 0)
    XCTAssertTrue(
      app.buttons["new-thread-dock"].appears(within: 10), "A capsule swipe right on the first tab goes back")
    app.terminate()
  }

  /// The same swipes with Reduce Motion on: the pages cross-fade, and a code block still keeps its swipe.
  @MainActor func testSwipesUnderReduceMotion() {
    let app = launch(reduceMotion: true)
    XCTAssertTrue(
      app.descendants(matching: .any)["fixture.reduce-motion"].appears(within: 30), "Reduce Motion is on")
    journey(app, prefix: "tab-fade")
    app.terminate()
  }

  @MainActor func testProbeBackTravel() {
    let app = launch()
    for end in [0.60, 0.66, 0.70, 0.74, 0.80, 0.90] {
      open(app, first)
      pause(afterLookStartedAt: .now, atLeast: 1.5)
      let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4))
      let to = app.coordinate(withNormalizedOffset: CGVector(dx: end, dy: 0.4))
      NSLog("B4TRACE probe end=%.2f", end)
      from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0)
      let went = app.buttons["new-thread-dock"].appears(within: 3)
      NSLog("B4TRACE probe end=%.2f went=%d", end, went ? 1 : 0)
      if !went { back(app) }
    }
    app.terminate()
  }

  @MainActor private func editor(_ app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(
      NSPredicate(
        format: "identifier == 'composer' AND (elementType == %d OR elementType == %d)",
        XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)
    ).firstMatch
  }

  /// Opens three tabs, swipes through them to the list, then checks the code block and the capsule;
  /// ends on the third tab.
  @MainActor private func journey(_ app: XCUIApplication, prefix: String) {
    open(app, first)
    back(app)
    open(app, second)
    back(app)
    open(app, third)

    // The last tab has no right neighbour.
    swipe(app, left: true)
    stays(app, third, "A swipe left on the last tab stays on it")

    // A swipe right pages to the tab on the left, the neighbour's transcript coming in.
    swipe(app, left: false)
    XCTAssertTrue(title(app, second).appears(within: 10), "A swipe right pages to the left tab")
    shot(app, "\(prefix)-second")
    swipe(app, left: false)
    XCTAssertTrue(title(app, first).appears(within: 10), "A swipe right pages to the first tab")

    // On the first tab a swipe right is the system's Back.
    swipe(app, left: false, velocity: .slow)
    XCTAssertTrue(
      app.buttons["new-thread-dock"].appears(within: 10), "A swipe right on the first tab goes back")
    shot(app, "\(prefix)-back")

    // A code block wider than the screen scrolls under the swipe; the tab stays.
    open(app, second)
    let code = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'let wide'")).firstMatch
    XCTAssertTrue(code.appears(within: 10), "The wide code block shows")
    let before = code.frame.minX
    swipeLeft(app, on: code)
    stays(app, second, "A swipe on a code block scrolls it, not the tabs")
    XCTAssertLessThan(code.frame.minX, before - 20, "The code block scrolled sideways")
    shot(app, "\(prefix)-code")

    // A swipe left on the message capsule pages to the tab on the right.
    XCTAssertTrue(editor(app).appears(within: 10))
    swipeLeft(app, on: editor(app), by: 160)
    XCTAssertTrue(title(app, third).appears(within: 10), "A swipe left on the capsule pages to the right tab")
    shot(app, "\(prefix)-capsule")
  }
}
