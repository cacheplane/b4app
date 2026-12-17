import XCTest

/// The iPhone's thread rows: a thread that is not quiet is 60 pt on two lines at the default text
/// size, a quiet thread stays 44 pt on one, and both share the list's 16 pt margins.
final class ThreadRowLayoutTests: XCTestCase {
  @MainActor private func launch(largestText: Bool = false) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": "rows", "LAYOUT_NOTICE": "healthy"]
    if largestText {
      app.launchArguments += [
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
      ]
    }
    app.launch()
    return app
  }

  /// The row whose label contains `title`.
  @MainActor private func row(_ app: XCUIApplication, _ title: String) -> XCUIElement {
    app.buttons.matching(identifier: "thread-row")
      .matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
  }

  @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// The gap `LLA.Metrics.rowGap` opens above every row after the first of a list: a row's accessibility
  /// frame includes it. The last row has no larger gap above it, so its own height is the frame less this.
  private let rowGap: CGFloat = 1

  @MainActor func testFullRowIsSixtyPointsAndTheLastQuietRowFortyFourBesideIt() {
    let app = launch()
    let full = row(app, "Fix the login bug")
    let quiet = row(app, "Layout thread 03")
    XCTAssertTrue(full.appears(within: 60))
    XCTAssertTrue(quiet.appears(within: 10))
    XCTAssertEqual(full.frame.height, 60, accuracy: 0.5)
    XCTAssertEqual(quiet.frame.height - rowGap, 44, accuracy: 0.5)
    // One leading and one trailing edge for both kinds of row.
    XCTAssertEqual(full.frame.minX, quiet.frame.minX, accuracy: 0.5)
    XCTAssertEqual(full.frame.maxX, quiet.frame.maxX, accuracy: 0.5)
    XCTAssertTrue(quiet.label.contains("Quiet"), quiet.label)
    XCTAssertFalse(full.label.contains("Quiet"), full.label)
    shot(app, "rows")
  }

  @MainActor func testLargestTextGrowsTheRow() {
    let app = launch(largestText: true)
    let full = row(app, "Fix the login bug")
    XCTAssertTrue(full.appears(within: 60))
    XCTAssertGreaterThan(full.frame.height, 60)
    XCTAssertLessThan(full.frame.height, app.frame.height / 2, "one row does not take the screen")
    XCTAssertTrue(full.isHittable)
    let quiet = row(app, "Layout thread 03")
    XCTAssertTrue(quiet.appears(within: 10))
    XCTAssertGreaterThanOrEqual(quiet.frame.height - rowGap, 44)
    XCTAssertGreaterThan(quiet.frame.height - rowGap, 44, "a quiet row grows too, its title wrapping")
    shot(app, "rows-largest-text")
  }
}
