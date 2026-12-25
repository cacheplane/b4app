import WorkspaceClient
import WorkspaceProtocol
import XCTest

/// The composer's small menus by real clicks, in the shipped root view over the real coordinator and two
/// fake runtimes: each menu changes its own choice and no other, and the cursor goes back to the field.
/// Nothing here sends a turn.
final class ComposerMenusSmokeTests: XCTestCase {
  private static let choices = ["picker-place", "picker-provider", "picker-model", "picker-permission"]

  @MainActor func testTheMenusChangeTheDraftAndTypingGoesOn() async throws {
    let (app, fixture) = try await launch(dark: false)
    let composer = app.textViews["composer"]
    app.buttons["new-thread-toolbar"].click()
    try requireElement(app.descendants(matching: .any)["new-thread"], in: app)
    try requireElement(composer, in: app)
    app.typeText("Hello")
    if values(app)["picker-provider"] != "Fixture runtime" {
      try choose("Fixture runtime", from: "picker-provider", in: app)
    }
    let place = try XCTUnwrap(values(app)["picker-place"])
    var expected = [
      "picker-place": place, "picker-provider": "Fixture runtime",
      "picker-model": "Default model", "picker-permission": "As configured",
    ]
    try await wait("the first choices") { self.values(app) == expected }

    // The model.
    try open("picker-model", showing: ["Default model", "GPT Fake"], in: app)
    snap(app, "model-menu")
    app.menuItems["GPT Fake"].click()
    expected["picker-model"] = "GPT Fake"
    try await wait("the model alone to change") { self.values(app) == expected }
    app.typeText(" a")
    XCTAssertEqual(composer.value as? String, "Hello a")

    // The permission.
    try open("picker-permission", showing: ["As configured", "Read only"], in: app)
    snap(app, "permission-menu")
    app.menuItems["Read only"].click()
    expected["picker-permission"] = "Read only"
    try await wait("the permission alone to change") { self.values(app) == expected }
    app.typeText(" b")
    XCTAssertEqual(composer.value as? String, "Hello a b")

    // The current provider again changes nothing.
    try open("picker-provider", showing: ["Fixture runtime", "Other fixture"], in: app)
    snap(app, "provider-menu")
    app.menuItems["Fixture runtime"].click()
    XCTAssertTrue(app.menuItems["Other fixture"].disappears(within: 5))
    // Time for a wrong change to show: nothing reports that none is coming.
    try await Task.sleep(for: .milliseconds(500))
    XCTAssertEqual(values(app), expected)

    // Escape closes a menu and changes nothing.
    try open("picker-permission", showing: ["Read only"], in: app)
    app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
    XCTAssertTrue(app.menuItems["Read only"].disappears(within: 5))
    app.typeText(" c")
    XCTAssertEqual(composer.value as? String, "Hello a b c")
    XCTAssertEqual(values(app), expected)

    // The folder's list.
    let places = app.descendants(matching: .any)["place-palette"]
    app.buttons["picker-place"].click()
    try requireElement(places, in: app)
    snap(app, "places")
    app.buttons["no-folder"].click()
    XCTAssertTrue(places.disappears(within: 5))
    expected["picker-place"] = "No folder"
    try await wait("the folder alone to change") { self.values(app) == expected }
    app.typeText(" d")
    XCTAssertEqual(composer.value as? String, "Hello a b c d")

    // Another provider starts on its default model and its configured permission.
    try choose("Other fixture", from: "picker-provider", in: app)
    expected["picker-provider"] = "Other fixture"
    expected["picker-model"] = "Default model"
    expected["picker-permission"] = "As configured"
    try await wait("the other provider's defaults") { self.values(app) == expected }
    app.typeText(" e")
    XCTAssertEqual(composer.value as? String, "Hello a b c d e")

    // Nothing above reached the runtime as a turn (`resumeCount` rejects any `turn/start`).
    _ = try fixture.resumeCount()
  }

  @MainActor func testAThreadsMenusChangeItsNextTurn() async throws {
    let (app, fixture) = try await launch(dark: true)
    app.buttons.matching(identifier: "thread-row").firstMatch.click()
    let composer = app.textViews["composer"]
    try requireElement(app.descendants(matching: .any)["picker-model"], in: app)
    try await wait("the draft to load") { composer.value as? String == SmokeFixture.draft }
    XCTAssertFalse(app.descendants(matching: .any)["picker-place"].exists)
    // The provider is words, not a menu.
    XCTAssertTrue(app.staticTexts["picker-provider"].exists)
    composer.click()
    app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: .command)

    try choose("GPT Fake", from: "picker-model", in: app)
    try open("picker-permission", showing: ["As configured", "Read only"], in: app)
    snap(app, "thread-permission-menu")
    app.menuItems["Read only"].click()
    try await wait("the thread's choices to be stored") {
      let thread = try await fixture.client.request(ThreadRead.self, .init(threadId: fixture.threadId)).thread
      return thread.model == "gpt-fake" && thread.permission == CodexPermission.readOnly.rawValue
    }
    try await wait("the row to follow") {
      self.values(app) == [
        "picker-provider": "Fixture runtime", "picker-model": "GPT Fake", "picker-permission": "Read only",
      ]
    }
    app.typeText(" a")
    XCTAssertEqual(composer.value as? String, SmokeFixture.draft + " a")
    _ = try fixture.resumeCount()
  }

  // MARK: Steps

  @MainActor private func launch(dark: Bool) async throws -> (XCUIApplication, SmokeFixture) {
    continueAfterFailure = false
    let fixture = try await SmokeFixture.start(in: self, importing: true)
    addTeardownBlock { @MainActor in try await fixture.stop(in: self) }
    let app = XCUIApplication()
    addTeardownBlock { @MainActor in
      if app.state == .runningForeground || app.state == .runningBackground { app.terminate() }
    }
    app.launchEnvironment = [
      "SMOKE_SOCKET": fixture.socket, "SMOKE_WIDTH": "900", "SMOKE_HEIGHT": "640",
      "SMOKE_DARK": dark ? "1" : "0", "SWIFTNIO_STRICT": "1",
    ]
    try launchWithWindow(app)
    try requireElement(app.buttons.matching(identifier: "thread-row").firstMatch, in: app, timeout: 30)
    return (app, fixture)
  }

  /// What each choice on screen says, by its identifier.
  @MainActor private func values(_ app: XCUIApplication) -> [String: String] {
    var values: [String: String] = [:]
    for id in Self.choices {
      let element = app.descendants(matching: .any)[id]
      if element.exists { values[id] = element.value as? String }
    }
    return values
  }

  @MainActor private func open(_ id: String, showing items: [String], in app: XCUIApplication) throws {
    app.descendants(matching: .any)[id].click()
    for item in items { try requireElement(app.menuItems[item], in: app) }
  }

  @MainActor private func choose(_ item: String, from id: String, in app: XCUIApplication) throws {
    try open(id, showing: [item], in: app)
    app.menuItems[item].click()
  }

  @MainActor private func snap(_ app: XCUIApplication, _ name: String) {
    let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
    screenshot.name = "composer-\(name)"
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
