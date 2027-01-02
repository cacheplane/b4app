import XCTest

final class DeviceLayoutTests: XCTestCase {
  @MainActor func testArchivedRefusalShowsRecoveryFromMirror() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": "archived-refusal", "LAYOUT_NOTICE": "none"]
    app.launchQuietly()
    let explanation = app.staticTexts.containing(
      NSPredicate(format: "label CONTAINS %@", "archived in Codex")
    ).firstMatch
    XCTAssertTrue(explanation.appears(within: 20))
    let command = app.buttons["Copy command"]
    let message = app.buttons["Copy message"]
    XCTAssertTrue(command.isHittable)
    XCTAssertTrue(message.isHittable)
    XCTAssertFalse(command.frame.intersects(message.frame))
    XCTAssertTrue(app.staticTexts["Continue my session"].exists)
  }

  @MainActor func testCurrentDeviceAndCancellationSurviveRefresh() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": "devices", "LAYOUT_NOTICE": "none"]
    app.launchQuietly()
    let account = app.buttons["Account"]
    XCTAssertTrue(account.appears(within: 20))
    // The row is in the accessibility tree while the Settings sheet is still sliding up.
    _ = settledFrame(account)
    account.tap()
    let refresh = app.buttons["Refresh devices"]
    XCTAssertTrue(refresh.appears(within: 10))
    for _ in 0..<5 {
      if refresh.isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(refresh.isHittable)
    let oldPhone = app.buttons["account.device.remove.old-00000002"]
    XCTAssertTrue(oldPhone.isHittable)
    XCTAssertFalse(app.buttons["account.device.remove.phone-1"].exists)
    XCTAssertFalse(app.buttons["account.device.remove.gone-00000003"].exists)
    let current = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "This device"))
      .firstMatch
    XCTAssertTrue(current.exists)
    XCTAssertLessThan(current.frame.minY, oldPhone.frame.minY)
    oldPhone.tap()
    let dialog = app.alerts.firstMatch
    XCTAssertTrue(dialog.appears(within: 5))
    XCTAssertTrue(
      dialog.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "00000002")).firstMatch.exists)
    let warning = dialog.staticTexts.containing(
      NSPredicate(format: "label CONTAINS %@", "Unsynced edits")
    ).firstMatch
    XCTAssertTrue(warning.exists)
    XCTAssertTrue(warning.label.contains("Synced history stays in your account"))
    XCTAssertTrue(warning.label.contains("offline"))
    dialog.buttons["Cancel"].tap()
    XCTAssertTrue(dialog.disappears(within: 5))
    XCTAssertTrue(oldPhone.isHittable)
    let y = refresh.frame.midY
    refresh.tap()
    XCTAssertTrue(refresh.wait(for: \.isEnabled, toEqual: true, timeout: 5))
    XCTAssertTrue(refresh.isHittable)
    XCTAssertEqual(refresh.frame.midY, y, accuracy: 4)
    XCTAssertTrue(oldPhone.isHittable)
  }
}
