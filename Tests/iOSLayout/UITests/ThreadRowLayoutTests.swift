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

  @MainActor func testFullRowIsSixtyPointsAndQuietRowFortyFour() {
    let app = launch()
    let full = row(app, "Fix the login bug")
    // The last row: a row's accessibility frame includes the gap above it (24 pt above the first quiet
    // row, which opens the lower list, and the 1 pt hairline above the others), so the last quiet row
    // is the one that reads 44 pt plus the hairline.
    let quiet = row(app, "Layout thread 03")
    XCTAssertTrue(full.appears(within: 60))
    XCTAssertTrue(quiet.appears(within: 10))
    XCTAssertEqual(full.frame.height, 60, accuracy: 0.5)
    XCTAssertEqual(full.frame.height, 60, accuracy: 0.5)
    let seen = app.buttons.matching(identifier: "thread-row").allElementsBoundByIndex.map {
      "\($0.label) \($0.frame)"
    }
    XCTAssertEqual(quiet.frame.height, 44.5, accuracy: 0.6, "44 pt and the 1 pt hairline above")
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
    XCTAssertGreaterThanOrEqual(row(app, "Layout thread 02").frame.height, 44)
    shot(app, "rows-largest-text")
  }
}
