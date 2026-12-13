import XCTest

/// Swiping between the iPhone's tabs (D-287): a horizontal swipe on the thread, or on the message
/// capsule, pages to the neighbouring tab; a swipe right on the first tab is the system's Back to the
/// list; a code block that scrolls sideways keeps its own swipe.
final class TabSwipeTests: XCTestCase {
  private let first = ("thread-1", "Fix the login bug")
  private let second = ("thread-2", "Layout thread 02")
  private let third = ("thread-3", "Layout thread 03")

  @MainActor private func launch() -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": "tabs", "LAYOUT_NOTICE": "healthy"]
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
  /// it went back on every slow drag and none of the others), so Back is swiped slowly.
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
    open(app, first)
    back(app)
    open(app, second)
    back(app)
    open(app, third)

    // The last tab has no right neighbour.
    swipe(app, left: true)
    stays(app, third, "A swipe left on the last tab stays on it")

    // A swipe right pages to the tab on the left, the neighbour's transcript sliding in.
    swipe(app, left: false)
    XCTAssertTrue(title(app, second).appears(within: 10), "A swipe right pages to the left tab")
    shot(app, "tab-swipe-second")
    swipe(app, left: false)
    XCTAssertTrue(title(app, first).appears(within: 10), "A swipe right pages to the first tab")

    // On the first tab a swipe right is the system's Back.
    swipe(app, left: false, velocity: .slow)
    XCTAssertTrue(
      app.buttons["new-thread-dock"].appears(within: 10), "A swipe right on the first tab goes back")
    shot(app, "tab-swipe-back")

    // A code block wider than the screen scrolls under the swipe; the tab stays.
    open(app, second)
    let code = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'let wide'")).firstMatch
    XCTAssertTrue(code.appears(within: 10), "The wide code block shows")
    let before = code.frame.minX
    swipeLeft(app, on: code)
    stays(app, second, "A swipe on a code block scrolls it, not the tabs")
    XCTAssertLessThan(code.frame.minX, before - 20, "The code block scrolled sideways")
    shot(app, "tab-swipe-code")

    // A swipe left on the message capsule pages to the tab on the right.
    let editor = app.descendants(matching: .any).matching(
      NSPredicate(
        format: "identifier == 'composer' AND (elementType == %d OR elementType == %d)",
        XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)
    ).firstMatch
    XCTAssertTrue(editor.appears(within: 10))
    swipeLeft(app, on: editor, by: 160)
    XCTAssertTrue(title(app, third).appears(within: 10), "A swipe left on the capsule pages to the right tab")
    shot(app, "tab-swipe-capsule")
    app.terminate()
  }
}
