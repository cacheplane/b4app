import WorkspaceClient
import WorkspaceProtocol
import XCTest

/// The composer's small menus by real clicks, in the shipped root view over the real coordinator and two
/// fake runtimes: each menu changes its own choice and no other, and the cursor is in the field after it.
/// Nothing here sends a turn.
final class ComposerMenusSmokeTests: XCTestCase {
  private static let choices = ["picker-place", "picker-provider", "picker-model", "picker-permission"]
  /// What the fixture's thread says before anything is chosen.
  private static let thread = ["picker-model": "Default model", "picker-permission": "As configured"]

  @MainActor func testTheMenusChangeTheDraftAndTypingGoesOn() async throws {
    let (app, fixture, environment) = try await launch(dark: false)
    try openNewThread(in: app)
    try await type("Hello", reading: "Hello", in: app)
    // Either runtime can come first; the rest of the journey starts on Codex.
    let first = try await settle("the first read of the four choices", in: app) {
      $0.count == Self.choices.count
    }
    if first["picker-provider"] != "Fixture runtime" {
      try choose("Fixture runtime", from: "picker-provider", in: app)
    }
    var expected = [
      "picker-place": "No folder", "picker-provider": "Fixture runtime",
      "picker-model": "Default model", "picker-permission": "As configured",
    ]
    try await expect(expected, "the first choices", in: app)

    // The model.
    try open("picker-model", showing: ["Default model", "GPT Fake"], in: app)
    snap(app, "model-menu-light")
    app.menuItems["GPT Fake"].click()
    expected["picker-model"] = "GPT Fake"
    try await expect(expected, "the model alone changes", in: app)
    try await type(" a", reading: "Hello a", in: app)

    // The permission.
    try open("picker-permission", showing: ["As configured", "Read only"], in: app)
    snap(app, "permission-menu-light")
    app.menuItems["Read only"].click()
    expected["picker-permission"] = "Read only"
    try await expect(expected, "the permission alone changes", in: app)
    try await type(" b", reading: "Hello a b", in: app)

    // The current provider again changes nothing.
    try open("picker-provider", showing: ["Fixture runtime", "Other fixture"], in: app)
    snap(app, "provider-menu-light")
    app.menuItems["Fixture runtime"].click()
    XCTAssertTrue(app.menuItems["Other fixture"].disappears(within: 5))
    // Time for a wrong change to show: nothing reports that none is coming.
    try await Task.sleep(for: .milliseconds(500))
    try await expect(expected, "the current provider chosen again changes nothing", in: app)
    try await type(" c", reading: "Hello a b c", in: app)

    // Escape closes a menu and changes nothing.
    try open("picker-permission", showing: ["Read only"], in: app)
    escapeMenu(showing: "Read only", in: app)
    try await type(" d", reading: "Hello a b c d", in: app)
    try await expect(expected, "Escape changes nothing", in: app)

    // The folder's list: an environment, then back to no folder, so each choice changes the value.
    let places = app.descendants(matching: .any)["place-palette"]
    app.buttons["picker-place"].click()
    try requireElement(places, in: app)
    snap(app, "places-light")
    app.buttons["place-row-\(environment.id)"].click()
    XCTAssertTrue(places.disappears(within: 5))
    expected["picker-place"] = environment.name
    try await expect(expected, "the folder alone changes", in: app)
    try await type(" e", reading: "Hello a b c d e", in: app)
    app.buttons["picker-place"].click()
    try requireElement(places, in: app)
    app.buttons["no-folder"].click()
    XCTAssertTrue(places.disappears(within: 5))
    expected["picker-place"] = "No folder"
    try await expect(expected, "the folder alone changes back", in: app)
    try await type(" f", reading: "Hello a b c d e f", in: app)

    // Another provider starts on its default model and its configured permission.
    try choose("Other fixture", from: "picker-provider", in: app)
    expected["picker-provider"] = "Other fixture"
    expected["picker-model"] = "Default model"
    expected["picker-permission"] = "As configured"
    try await expect(expected, "another provider starts on its defaults", in: app)
    try await type(" g", reading: "Hello a b c d e f g", in: app)

    // A thread in light, for its picture; the other test drives it in dark.
    app.buttons.matching(identifier: "thread-row").firstMatch.click()
    try await expect(Self.thread, "the thread's choices", in: app)
    try open("picker-permission", showing: ["As configured", "Read only"], in: app)
    snap(app, "thread-permission-menu-light")
    escapeMenu(showing: "Read only", in: app)

    // Nothing above reached the runtime as a turn (`resumeCount` rejects any `turn/start`).
    _ = try fixture.resumeCount()
  }

  @MainActor func testAThreadsMenusChangeItsNextTurn() async throws {
    let (app, fixture, _) = try await launch(dark: true)
    // A new thread in dark, for its picture; the other test drives it in light.
    try openNewThread(in: app)
    // The page shows its choices once the owner starts, which opening it is not (D-417).
    app.textViews["composer"].click()
    try await settle("the new thread's choices", in: app) { $0.count == Self.choices.count }
    try open("picker-provider", showing: ["Fixture runtime", "Other fixture"], in: app)
    snap(app, "provider-menu-dark")
    escapeMenu(showing: "Other fixture", in: app)

    app.buttons.matching(identifier: "thread-row").firstMatch.click()
    // The model and the permission alone, in the field: neither the folder nor the provider is named.
    var expected = Self.thread
    try await expect(expected, "the thread's choices", in: app)
    try await expectField(SmokeFixture.draft, in: app)

    // Opening a thread puts no cursor in its field, and nothing here clicks it: a choice does.
    try choose("GPT Fake", from: "picker-model", in: app)
    // The field is drawn again when the thread comes back; the next menu waits for that.
    expected["picker-model"] = "GPT Fake"
    try await expect(expected, "the model alone changes", in: app)
    app.typeKey(XCUIKeyboardKey.downArrow.rawValue, modifierFlags: .command)
    try await type(" a", reading: SmokeFixture.draft + " a", in: app)
    try open("picker-permission", showing: ["As configured", "Read only"], in: app)
    snap(app, "thread-permission-menu-dark")
    app.menuItems["Read only"].click()
    try await wait("the thread's choices to be stored") {
      let thread = try await fixture.client.request(ThreadRead.self, .init(threadId: fixture.threadId)).thread
      return thread.model == "gpt-fake" && thread.permission == CodexPermission.readOnly.rawValue
    }
    expected["picker-permission"] = "Read only"
    try await expect(expected, "the field follows the thread", in: app)
    try await type(" b", reading: SmokeFixture.draft + " a b", in: app)
    _ = try fixture.resumeCount()
  }

  // MARK: Steps

  /// The app over two fake runtimes and one environment, made here since the fixture has none.
  @MainActor private func launch(
    dark: Bool
  ) async throws -> (XCUIApplication, SmokeFixture, WorkEnvironment) {
    continueAfterFailure = false
    let fixture = try await SmokeFixture.start(in: self, importing: true)
    addTeardownBlock { @MainActor in try await fixture.stop(in: self) }
    let environment = try await fixture.client.request(
      EnvironmentCreate.self,
      .init(name: "Fixture work", folders: [fixture.root.appendingPathComponent("work").path]),
      options: .init(operationId: UUID().uuidString)
    ).environment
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
    return (app, fixture, environment)
  }

  @MainActor private func openNewThread(in app: XCUIApplication) throws {
    app.buttons["new-thread-toolbar"].click()
    try requireElement(app.descendants(matching: .any)["new-thread"], in: app)
    try requireElement(app.textViews["composer"], in: app)
  }

  /// One look at an element; nil when it is not on screen, or when more than one matches. Asking whether it
  /// exists and then for its value is two looks, and one that goes between them fails the test at once.
  @MainActor private func look(_ element: XCUIElement) -> XCUIElementSnapshot? { try? element.snapshot() }

  @MainActor private func look(_ id: String, in app: XCUIApplication) -> XCUIElementSnapshot? {
    look(app.descendants(matching: .any)[id])
  }

  /// What each choice on screen says, by its identifier.
  @MainActor private func values(_ app: XCUIApplication) -> [String: String] {
    var values: [String: String] = [:]
    for id in Self.choices { values[id] = look(id, in: app)?.value as? String }
    return values
  }

  /// Types where the cursor is, and waits until the whole field reads `text`: keys that went elsewhere, or
  /// a field that changed under them, fail here and not at a later step.
  @MainActor private func type(_ keys: String, reading text: String, in app: XCUIApplication) async throws {
    app.typeText(keys)
    try await expectField(text, in: app)
  }

  @MainActor private func expectField(_ text: String, in app: XCUIApplication) async throws {
    let deadline = ContinuousClock.now + .seconds(8)
    while true {
      let read = look(app.textViews["composer"])?.value as? String
      if read == text { return }
      guard ContinuousClock.now < deadline else {
        XCTFail("The field reads \(String(describing: read)), not \"\(text)\"")
        throw NSError(domain: "SmokeAssertion", code: 8)
      }
      try await Task.sleep(for: .milliseconds(100))
    }
  }

  @MainActor private func expect(
    _ expected: [String: String], _ what: String, in app: XCUIApplication
  ) async throws {
    try await settle("\(what): expected \(expected)", in: app) { $0 == expected }
  }

  /// Waits for the choices' values. A failure says what each control gave, since a value the runner reads
  /// differently from the unit tests looks the same as a wrong one.
  @discardableResult @MainActor private func settle(
    _ what: String, in app: XCUIApplication, _ condition: ([String: String]) -> Bool
  ) async throws -> [String: String] {
    let deadline = ContinuousClock.now + .seconds(8)
    while true {
      let read = values(app)
      if condition(read) { return read }
      guard ContinuousClock.now < deadline else {
        let seen = Self.choices.map { id in
          guard let element = look(id, in: app) else { return "\(id): not on screen, or several match" }
          return "\(id): label \"\(element.label)\", value \(String(describing: element.value))"
        }
        XCTFail("\(what)\n\(seen.joined(separator: "\n"))")
        throw NSError(domain: "SmokeAssertion", code: 7)
      }
      try await Task.sleep(for: .milliseconds(100))
    }
  }

  @MainActor private func escapeMenu(showing item: String, in app: XCUIApplication) {
    app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
    XCTAssertTrue(app.menuItems[item].disappears(within: 5))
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
