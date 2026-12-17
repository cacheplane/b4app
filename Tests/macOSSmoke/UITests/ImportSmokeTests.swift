import AppKit
import XCTest

/// Exercise the shipped workspace, real coordinator, and two private fixture runtimes.
final class ImportSmokeTests: XCTestCase {
  @MainActor func testRecentSession() async throws { try await exercise(projects: false) }
  @MainActor func testProjectSession() async throws { try await exercise(projects: true) }

  @MainActor private func launchFixture(projects: Bool, compact: Bool = false) async throws -> XCUIApplication
  {
    continueAfterFailure = false
    let fixture = try await SmokeFixture.start(in: self, importing: true)
    addTeardownBlock { @MainActor in try await fixture.stop(in: self) }
    let app = XCUIApplication()
    addTeardownBlock { @MainActor in
      if app.state == .runningForeground || app.state == .runningBackground { app.terminate() }
    }
    app.launchEnvironment = [
      "SMOKE_SOCKET": fixture.socket, "SMOKE_WIDTH": compact ? "900" : "1000",
      "SMOKE_HEIGHT": compact ? "600" : "640",
      "SMOKE_DARK": projects ? "1" : "0", "SWIFTNIO_STRICT": "1",
    ]
    try launchWithWindow(app)
    try requireElement(app.buttons.matching(identifier: "thread-row").firstMatch, in: app, timeout: 30)
    return app
  }

  @MainActor func testKeyboardImport() async throws {
    let app = try await launchFixture(projects: true, compact: true)
    func enter(_ modifiers: XCUIElement.KeyModifierFlags = []) {
      app.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: modifiers)
    }
    app.typeKey("p", modifierFlags: [.command, .shift])
    try requireElement(app.textFields["palette-field"], in: app)
    app.typeText("import session")
    try requireElement(
      app.buttons.matching(identifier: "palette-row").matching(
        NSPredicate(format: "label BEGINSWITH %@", "Import Session")
      ).firstMatch, in: app)
    enter()
    try requireElement(app.buttons["sessionImport.show"], in: app)
    enter()
    let search = app.textFields["sessionImport.search"]
    try requireElement(search, in: app)
    let third = app.buttons.matching(identifier: "sessionImport.result").element(boundBy: 2)
    try requireElement(third, in: app, timeout: 20)
    for _ in 0..<2 { app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: []) }
    XCTAssertTrue(third.isSelected)
    enter()
    try requireElement(app.buttons["sessionImport.back"], in: app)
    XCTAssertTrue(third.isSelected, "Submitting the unchanged search must not reset the selection")
    app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
    try requireElement(app.buttons["sessionImport.review"], in: app)
    XCTAssertTrue(third.isSelected)
    app.typeKey("2", modifierFlags: .command)
    app.typeText("other/work")
    try requireElement(app.staticTexts["The layout is ready"], in: app, timeout: 20)
    XCTAssertTrue(app.buttons["sessionImport.projects"].isSelected)
    XCTAssertEqual(search.value as? String, "other/work")
    let confirm = app.buttons["sessionImport.confirm"]
    enter()
    try requireElement(confirm, in: app)
    enter()
    app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
    try requireElement(app.buttons["sessionImport.review"], in: app)
    XCTAssertEqual(search.value as? String, "other/work")
    enter()
    try requireElement(confirm, in: app)
    if app.buttons["sessionImport.consequences"].exists {
      XCTAssertFalse(confirm.isEnabled)
      app.typeKey("d", modifierFlags: .command)
    }
    let deadline = ContinuousClock.now + .seconds(5)
    while !confirm.isEnabled && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(100))
    }
    XCTAssertTrue(confirm.isEnabled)
    enter()
    XCTAssertTrue(confirm.exists)
    enter(.command)
    XCTAssertTrue(search.disappears(within: 20), app.debugDescription)
    let composer = app.textViews["composer"]
    try requireElement(composer, in: app)
    app.typeText("Continue here")
    XCTAssertEqual(composer.value as? String, "Continue here")
  }

  @MainActor private func exercise(projects: Bool) async throws {
    let app = try await launchFixture(projects: projects)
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
