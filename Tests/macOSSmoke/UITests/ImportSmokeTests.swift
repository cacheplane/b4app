import AppKit
import XCTest

/// Exercise the shipped workspace, real coordinator, and two private fixture runtimes.
final class ImportSmokeTests: XCTestCase {
  @MainActor func testRecentSession() async throws { try await exercise(projects: false) }
  @MainActor func testProjectSession() async throws { try await exercise(projects: true) }

  @MainActor private func exercise(projects: Bool) async throws {
    continueAfterFailure = false
    let fixture = try await SmokeFixture.start(in: self, importing: true)
    addTeardownBlock { @MainActor in try await fixture.stop(in: self) }
    let app = XCUIApplication()
    addTeardownBlock { @MainActor in
      if app.state == .runningForeground || app.state == .runningBackground { app.terminate() }
    }
    app.launchEnvironment = [
      "SMOKE_SOCKET": fixture.socket, "SMOKE_WIDTH": "1000", "SMOKE_HEIGHT": "640",
      "SMOKE_DARK": projects ? "1" : "0", "SWIFTNIO_STRICT": "1",
    ]
    try launchWithWindow(app)
    try requireElement(app.buttons.matching(identifier: "thread-row").firstMatch, in: app, timeout: 30)
    app.menuBars.menuBarItems["File"].click()
    app.menuItems["Import Session…"].click()
    func click(_ id: String) throws {
      let button = app.buttons["sessionImport." + id]
      try requireElement(button, in: app)
      XCTAssertTrue(button.isEnabled, button.debugDescription)
      button.click()
    }
    try click("show")
    let search = app.textFields["sessionImport.search"]
    try requireElement(search, in: app)
    try click(projects ? "claude" : "codex")
    if projects {
      try click("projects")
      search.click()
      app.typeText("other/work")
    }
    try requireElement(app.staticTexts[projects ? "Check layouts" : "earlier question"], in: app, timeout: 20)
    try requireElement(app.staticTexts[projects ? "The layout is ready" : "earlier answer"], in: app)
    XCTAssertFalse(app.buttons["sessionImport.confirm"].exists)
    try click("review")
    try click("edit")
    let title = app.textFields["sessionImport.name"]
    try requireElement(title, in: app)
    title.click()
    app.typeKey("a", modifierFlags: .command)
    app.typeText("Imported session")
    XCTAssertEqual(title.value as? String, "Imported session")
    try click("finishEditing")
    XCTAssertTrue(title.disappears(within: 5))
    try click("back")
    try click("review")
    let details = app.buttons["sessionImport.consequences"]
    if details.exists { details.click() }
    let confirm = app.buttons["sessionImport.confirm"]
    try requireElement(confirm, in: app)
    let deadline = ContinuousClock.now + .seconds(5)
    while !confirm.isEnabled && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(100))
    }
    try click("confirm")
    XCTAssertTrue(search.disappears(within: 20), app.debugDescription)
    let composer = app.textViews["composer"]
    try requireElement(composer, in: app)
    app.typeText("Continue here")
    XCTAssertEqual(composer.value as? String, "Continue here")
    XCTAssertTrue(
      app.buttons.matching(identifier: "thread-row").matching(
        NSPredicate(format: "label CONTAINS %@", "Imported session")
      ).firstMatch.appears(within: 5), app.debugDescription)
  }
}
