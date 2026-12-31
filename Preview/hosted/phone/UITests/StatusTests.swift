import XCTest

final class StatusTests: XCTestCase {
  @MainActor private func launch(largeText: Bool = false) -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    if largeText {
      app.launchArguments += [
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
      ]
    }
    app.launch()
    XCTAssertTrue(app.buttons["status.scan"].waitForExistence(timeout: 10))
    return app
  }

  @MainActor private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: "status." + id).firstMatch
  }

  @MainActor private func checkLabel(_ app: XCUIApplication, _ id: String, _ text: String) {
    let value = element(app, id)
    let predicate = NSPredicate(format: "exists == true AND label CONTAINS %@", text)
    let wanted = XCTNSPredicateExpectation(predicate: predicate, object: value)
    XCTAssertEqual(XCTWaiter.wait(for: [wanted], timeout: 8), .completed, id)
  }

  @MainActor private func scan(_ app: XCUIApplication) {
    app.buttons["status.scan"].tap()
    app.buttons["Synthetic status QR"].tap()
    XCTAssertTrue(app.buttons["status.open"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["status.open"].isEnabled)
    XCTAssertFalse(element(app, "state").exists)
    app.buttons["status.open"].tap()
    checkLabel(app, "state", "Queued, generation 2")
  }

  @MainActor func testUnrelatedQRConsentOfflineRecoveryAndRevocation() {
    let app = launch()
    checkLabel(app, "origin", "https://hub.test.b4.run")
    XCTAssertFalse(app.buttons["status.open"].isEnabled)
    app.buttons["status.scan"].tap()
    app.buttons["Unrelated QR"].tap()
    checkLabel(app, "error", "isn’t a phone code")
    XCTAssertFalse(app.buttons["status.open"].isEnabled)
    scan(app)
    checkLabel(app, "project", "732cd1f3")
    checkLabel(app, "age", "Checked")
    let facts = element(app, "facts").label
    XCTAssertTrue(facts.contains("Access ends"))
    app.buttons["status.refresh"].tap()
    checkLabel(app, "error", "last known status")
    checkLabel(app, "state", "Queued, generation 2")
    XCTAssertEqual(element(app, "facts").label, facts)
    app.buttons["status.refresh"].tap()
    checkLabel(app, "state", "Preview failed, generation 2")
    XCTAssertFalse(element(app, "error").exists)
    app.buttons["status.refresh"].tap()
    checkLabel(app, "state", "Preview ready, generation 3")
    app.buttons["status.refresh"].tap()
    checkLabel(app, "error", "Access ended")
    XCTAssertFalse(element(app, "state").exists)
    XCTAssertFalse(element(app, "project").exists)
    XCTAssertFalse(app.buttons["status.open"].isEnabled)
  }

  @MainActor func testManualEntryAndForegroundRecheck() {
    let app = launch()
    let code = app.secureTextFields["status.code"]
    code.tap()
    code.typeText("BCDFGHJK\n")
    checkLabel(app, "error", "47-character phone code")
    XCTAssertFalse(app.buttons["status.open"].isEnabled)
    XCUIDevice.shared.press(.home)
    app.activate()
    XCTAssertTrue(code.waitForExistence(timeout: 5))
    code.tap()
    code.typeText("b4s_" + String(repeating: "a", count: 43) + "\n")
    XCTAssertTrue(app.buttons["status.open"].isEnabled)
    app.buttons["status.open"].tap()
    checkLabel(app, "state", "Queued, generation 2")
    XCUIDevice.shared.press(.home)
    app.activate()
    checkLabel(app, "error", "last known status")
    app.buttons["status.forget"].tap()
    XCTAssertFalse(element(app, "state").exists)
    XCTAssertFalse(app.buttons["status.open"].isEnabled)
  }

  @MainActor func testProtectedDataLossConcealsStatusAndDropsTheCode() {
    let app = launch()
    scan(app)
    app.buttons["fixture.lock"].tap()
    XCTAssertTrue(element(app, "state").waitForNonExistence(timeout: 5))
    XCTAssertFalse(element(app, "project").exists)
    XCTAssertFalse(app.buttons["status.refresh"].exists)
    app.buttons["fixture.lock"].tap()
    XCTAssertTrue(app.secureTextFields["status.code"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["status.open"].isEnabled)
    XCTAssertFalse(element(app, "state").exists)
  }

  @MainActor func testLargeTypeCanScanAndForget() {
    let app = launch(largeText: true)
    scan(app)
    app.buttons["status.forget"].tap()
    XCTAssertTrue(app.secureTextFields["status.code"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["status.open"].isEnabled)
  }
}
