import XCTest
import notify

/// The iPhone's composer is Liquid Glass (D-288): a glass capsule holding the draft and its round
/// control. In a thread a glass ＋ beside it holds the model and the permission. On a new thread there is no
/// ＋: the folder, the runtime and model, and the permission are small menus on a line inside the field, there once
/// the owner starts.
final class GlassComposerTests: XCTestCase {
  private static let largestStandardText = "UICTContentSizeCategoryXXXL"
  private static let largestText = "UICTContentSizeCategoryAccessibilityXXXL"

  /// `size` is a content size category's name; `extra` adds to the harness's environment.
  @MainActor private func launch(
    _ screen: String, size: String? = nil, extra: [String: String] = [:]
  ) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": screen, "LAYOUT_NOTICE": "healthy"].merging(extra) { $1 }
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launchQuietly()
    return app
  }

  @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// Whether `element` is hittable within `timeout`: on the new-thread screen the keyboard rises as it
  /// opens, carrying the cluster with it, and a look mid-move can find it not hittable.
  @MainActor private func hittable(_ element: XCUIElement, within timeout: TimeInterval = 5) -> Bool {
    let deadline = Date.now.addingTimeInterval(timeout)
    repeat {
      let began = Date.now
      if element.exists && element.isHittable { return true }
      pause(afterLookStartedAt: began, atLeast: 0.25)
    } while Date.now < deadline
    return element.exists && element.isHittable
  }

  /// The draft's editor: a vertical text field, which accessibility may call either.
  @MainActor private func editor(_ app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any).matching(
      NSPredicate(
        format: "identifier == 'composer' AND (elementType == %d OR elementType == %d)",
        XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)
    ).firstMatch
  }

  /// A menu item whose label starts with `title` (an item may carry its value as a subtitle).
  @MainActor private func item(_ app: XCUIApplication, _ title: String) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
  }

  @MainActor func testThreadComposerIsAGlassCluster() {
    let app = launch("detail")
    XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60))
    let plus = app.buttons["composer-plus"]
    XCTAssertTrue(plus.appears(within: 10), "The composer has a ＋")
    XCTAssertTrue(hittable(plus))
    XCTAssertTrue(editor(app).exists, "The draft is in the capsule")
    XCTAssertTrue(app.buttons["send"].exists)
    // The picker row under the field is gone.
    XCTAssertFalse(app.descendants(matching: .any)["picker-place"].exists)
    XCTAssertFalse(app.descendants(matching: .any)["picker-permission"].exists)
    shot(app, "thread-composer")
    plus.tap()
    XCTAssertTrue(item(app, "Permissions").appears(within: 5), "＋ holds the permission")
    XCTAssertTrue(item(app, "Model").exists, "＋ holds the runtime · model")
    // The thread's place is shown, fixed.
    XCTAssertTrue(app.buttons["menu-place"].exists, "＋ shows the place")
    XCTAssertFalse(app.buttons["menu-place"].isEnabled)
    shot(app, "thread-composer-menu")
    app.terminate()
  }

  // MARK: A new thread's choices

  private static let choices = ["picker-place", "picker-runtime", "picker-permission"]

  /// What the three choices say, the folder first.
  @MainActor private func values(_ app: XCUIApplication) -> [String] {
    // Read all three from the same screen. A new poll after a menu closes takes
    // a fresh snapshot. Never accept an ambiguous choice as the expected value.
    guard let screen = try? app.snapshot() else { return [] }
    var found: [String: [String]] = [:]
    func collect(_ item: XCUIElementSnapshot) {
      if item.elementType == .button, Self.choices.contains(item.identifier) {
        found[item.identifier, default: []].append(item.value as? String ?? "")
      }
      item.children.forEach(collect)
    }
    collect(screen)
    return Self.choices.map { id in
      guard let values = found[id] else { return "not on screen" }
      return values.count == 1 ? values[0] : "duplicate choice: " + id
    }
  }

  /// Every choice's value, not only the one just changed: a menu that also changed another fails here.
  @MainActor private func expect(
    _ app: XCUIApplication, _ expected: [String], _ step: String, line: UInt = #line
  ) {
    let deadline = Date.now.addingTimeInterval(8)
    var found = values(app)
    while found != expected, Date.now < deadline {
      pause(afterLookStartedAt: .now, atLeast: 0.25)
      found = values(app)
    }
    XCTAssertEqual(found, expected, step, line: line)
  }

  /// Opens the choice's menu and takes the item whose label starts with `title`.
  @MainActor private func choose(
    _ app: XCUIApplication, _ title: String, from id: String, shot name: String? = nil
  ) {
    XCTAssertTrue(hittable(app.buttons[id]), "\(id) can be tapped")
    app.buttons[id].tap()
    let option = item(app, title)
    XCTAssertTrue(hittable(option), "\(id) offers \(title)")
    if let name { shot(app, name) }
    option.tap()
  }

  @MainActor private func chooseEnvironment(_ app: XCUIApplication, shot name: String? = nil) {
    XCTAssertTrue(hittable(app.buttons["picker-place"]))
    app.buttons["picker-place"].tap()
    let environment = app.buttons["place-row-project-1"]
    XCTAssertTrue(hittable(environment), "The folder opens the Start in sheet")
    if let name { shot(app, name) }
    environment.tap()
    XCTAssertTrue(environment.disappears(within: 10), "Choosing closes the sheet")
  }

  /// The new-thread screen, started and ready to be touched. It takes the cursor as it opens, so the keyboard
  /// carries the field up. XCTest fails a test that asks whether an element can be hit while it moves ("Failed to
  /// determine hittability"), so all is still over the keyboard first.
  @MainActor private func newThread(_ app: XCUIApplication) {
    newThreadAtRest(app)
    // A letter typed and taken back starts the page. (A tap in a field that has the cursor also opens iOS's own
    // paste menu, which the next touch only closes.)
    editor(app).typeText("a")
    editor(app).typeText(XCUIKeyboardKey.delete.rawValue)
    XCTAssertTrue(app.buttons["picker-place"].appears(within: 10), "The choices are in the field")
    _ = settledFrame(app.buttons["picker-place"])
  }

  /// The new-thread screen as it opens.
  @MainActor private func newThreadAtRest(_ app: XCUIApplication) {
    XCTAssertTrue(app.navigationBars["New thread"].appears(within: 60))
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is up")
    _ = settledFrame(editor(app))
  }

  /// At rest there is the greeting in the bar and the field. A tap in the field brings the three choices into its
  /// glass, beside Send and over the keyboard; a tap on the empty space takes them and the keyboard away and keeps
  /// the words.
  @MainActor func testTheOptionsComeIntoTheField() {
    let app = newThreadOverTabs(atRest: true)
    defer { app.terminate() }
    let greeting = app.navigationBars.staticTexts["new-thread-greeting"]
    XCTAssertTrue(greeting.exists && greeting.label.hasPrefix("New thread. "), greeting.label)
    expectNoChoices(app, "At rest")
    shot(app, "new-thread-rest")
    let keyboard = settledFrame(app.keyboards.firstMatch).minY
    let line = editor(app).frame
    editor(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(app.buttons["picker-permission"].appears(within: 10), "A tap in the field")
    let place = settledFrame(app.buttons["picker-place"])
    let send = app.buttons["send"].frame
    XCTAssertLessThan(editor(app).frame.minY, line.minY - 20, "The field grew upward")
    for id in Self.choices {
      let frame = app.buttons[id].frame
      XCTAssertGreaterThanOrEqual(frame.minY, editor(app).frame.maxY - 1, id)
      XCTAssertLessThanOrEqual(frame.maxY, send.maxY + 0.5, "\(id) is in the glass")
      XCTAssertLessThanOrEqual(frame.maxX, send.minX + 0.5, "\(id) is beside Send")
      XCTAssertEqual(frame.midY, place.midY, accuracy: 0.5, id)
    }
    XCTAssertLessThanOrEqual(send.maxY, keyboard)
    shot(app, "new-thread-started")
    editor(app).typeText("Hello")
    // The first tap may only close iOS's paste menu.
    for _ in 0..<2 where app.keyboards.firstMatch.exists {
      emptySpace(app).tap()
      _ = app.keyboards.firstMatch.disappears(within: 3)
    }
    expectKeyboardDown(app, "The empty space")
    expectNoChoices(app, "Rewound")
    XCTAssertEqual(editor(app).value as? String, "Hello", "The words stay")
    writeAgain(app)
    XCTAssertTrue(app.buttons["picker-place"].appears(within: 10), "A tap starts it again")
  }

  /// "Start in" takes the keyboard and gives it back, and a longer draft keeps the choices at the field's foot.
  @MainActor func testChoosingAFolderDoesNotRewind() {
    let app = launch("new-thread")
    defer { app.terminate() }
    newThread(app)
    chooseEnvironment(app)
    XCTAssertTrue(hittable(app.buttons["picker-place"]), "The choices stay")
    editor(app).typeText("One\nTwo\nThree")
    let place = settledFrame(app.buttons["picker-place"])
    XCTAssertGreaterThanOrEqual(place.minY, editor(app).frame.maxY - 1, "Under three lines")
    for id in Self.choices { XCTAssertTrue(hittable(app.buttons[id]), id) }
  }

  @MainActor func testNewThreadComposerShowsItsChoices() {
    for look in ["light", "dark"] {
      let app = launch("new-thread", extra: look == "dark" ? ["LAYOUT_DARK": "1"] : [:])
      newThread(app)
      XCTAssertFalse(app.buttons["composer-plus"].exists)
      XCTAssertTrue(editor(app).exists)
      for id in Self.choices {
        XCTAssertTrue(hittable(app.buttons[id]), id)
        XCTAssertGreaterThanOrEqual(app.buttons[id].frame.height, 44, id)
        XCTAssertGreaterThanOrEqual(app.buttons[id].frame.minY, editor(app).frame.maxY - 1, id)
      }
      XCTAssertEqual(
        Self.choices.map { app.buttons[$0].label }, ["Folder", "Runtime and model", "Permissions"])
      expect(app, ["No folder", "Codex, Default", "As configured"], "Nothing is chosen")
      let keyboard = app.keyboards.firstMatch
      XCTAssertTrue(keyboard.appears(within: 10), "The keyboard is up")
      shot(app, "new-thread-\(look)")
      choose(app, "Read only", from: "picker-permission", shot: "new-thread-permission-menu-\(look)")
      expect(app, ["No folder", "Codex, Default", "Read only"], "The permission is chosen")
      XCTAssertTrue(keyboard.exists, "The keyboard stays up")
      // Choosing the folder (the "Start in" sheet) is `BannerLayoutTests.checkPlaceSheet`'s.
      app.terminate()
    }
  }

  /// Each menu changes its own setting and no other, but for another provider, which starts on "As
  /// configured".
  @MainActor func testModelPickerSwitchesBetweenMirroredRuntimes() {
    let app = launch("model-picker")
    defer { app.terminate() }
    newThread(app)
    choose(app, "GPT-6.3-Astra", from: "picker-runtime")
    expect(app, ["No folder", "Codex, GPT-6.3-Astra", "As configured"], "A model of this provider")
    choose(app, "Full access", from: "picker-permission")
    expect(app, ["No folder", "Codex, GPT-6.3-Astra", "Full access"], "A permission")
    chooseEnvironment(app, shot: "start-in")
    expect(app, ["Layout environment", "Codex, GPT-6.3-Astra", "Full access"], "A folder")
    choose(app, "GPT-6.2-Sol", from: "picker-runtime")
    expect(app, ["Layout environment", "Codex, GPT-6.2-Sol", "Full access"], "Another model keeps the rest")
    choose(app, "Fable", from: "picker-runtime", shot: "new-thread-model-menu")
    expect(app, ["Layout environment", "Claude Code, Fable", "As configured"], "Another provider")
    choose(app, "Plan mode", from: "picker-permission")
    expect(app, ["Layout environment", "Claude Code, Fable", "Plan mode"], "Its own permission")
    choose(app, "Fable", from: "picker-runtime")
    expect(app, ["Layout environment", "Claude Code, Fable", "Plan mode"], "The current model again")
    choose(app, "GPT-6.3-Astra", from: "picker-runtime")
    expect(app, ["Layout environment", "Codex, GPT-6.3-Astra", "As configured"], "The first provider again")
  }

  /// On a 375 pt phone with long names the three share the field's line, none over another or over Send.
  @MainActor func testLongNamesShareTheFieldsLine() {
    let app = launch("model-picker", extra: ["LAYOUT_WIDTH": "375", "LAYOUT_LONG_PLACE": "1"])
    defer { app.terminate() }
    newThread(app)
    chooseEnvironment(app)
    let edge = (app.frame.width - 375) / 2
    for (provider, name, permission) in [
      ("Codex", "GPT-6.3-Astra", "Full access"), ("Claude Code", "Sonnet", "Bypass permissions"),
    ] {
      choose(app, name, from: "picker-runtime")
      choose(app, permission, from: "picker-permission")
      expect(app, ["customer-portal-billing-service", "\(provider), \(name)", permission], permission)
      let frames = Self.choices.map { app.buttons[$0].frame }
      XCTAssertEqual(frames[0].midY, frames[1].midY, accuracy: 0.5, "One line")
      XCTAssertEqual(frames[1].midY, frames[2].midY, accuracy: 0.5, "One line")
      XCTAssertLessThanOrEqual(frames[0].maxX, frames[1].minX + 0.5)
      XCTAssertLessThanOrEqual(frames[1].maxX, frames[2].minX + 0.5)
      XCTAssertLessThanOrEqual(frames[2].maxX, app.buttons["send"].frame.minX + 0.5)
      for frame in frames {
        XCTAssertGreaterThanOrEqual(frame.minX, edge)
        XCTAssertLessThanOrEqual(frame.maxX, edge + 375)
        XCTAssertGreaterThanOrEqual(frame.height, 44)
      }
      shot(app, "long-names-375-\(provider)")
    }
  }

  /// At every standard text size, on a 375 pt phone and a 402 pt one, all three stay in the line's room, and a
  /// permission that never asks is as wide as it is with nothing beside it: its words are never cut.
  @MainActor func testStandardTextNeverCutsAPermissionThatNeverAsks() throws {
    let app = launch("choices-fit", extra: ["LAYOUT_LONG_PLACE": "1"])
    defer { app.terminate() }
    let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'fit '"))
    XCTAssertTrue(rows.firstMatch.appears(within: 60))
    shot(app, "choices-fit")
    var seen = 0
    func find(_ id: String, in element: XCUIElementSnapshot) -> XCUIElementSnapshot? {
      if element.identifier == id { return element }
      return element.children.lazy.compactMap { find(id, in: $0) }.first
    }
    func check(_ element: XCUIElementSnapshot) {
      guard element.identifier.hasPrefix("fit ") else { return element.children.forEach(check) }
      seen += 1
      let name = element.identifier
      func width(_ id: String) -> CGFloat { find(id, in: element)?.frame.width ?? .nan }
      let row = find("composer-choices", in: element)?.frame ?? .null
      if !name.contains("defaults") {
        XCTAssertEqual(
          width("picker-permission"), width("alone-permission"), accuracy: 0.5, "\(name): the permission")
      }
      for id in Self.choices {
        let frame = find(id, in: element)?.frame ?? .null
        XCTAssertTrue(row.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(name): \(id) \(frame) in \(row)")
        XCTAssertGreaterThanOrEqual(frame.height, 44, "\(name): \(id)")
      }
    }
    continueAfterFailure = true
    check(try app.snapshot())
    XCTAssertEqual(seen, 3 * 7 * 2, "Three drafts at seven sizes and two widths")
  }

  @MainActor func testLargeTextKeepsTheChoices() {
    for size in [Self.largestStandardText, Self.largestText] {
      let app = launch("model-picker", size: size, extra: ["LAYOUT_WIDTH": "375"])
      newThread(app)
      let edge = (app.frame.width - 375) / 2
      if size == Self.largestStandardText {
        shot(app, "new-thread-xxxl")
        choose(app, "Fable", from: "picker-runtime")
        choose(app, "Bypass permissions", from: "picker-permission")
        expect(app, ["No folder", "Claude Code, Fable", "Bypass permissions"], "The longest permission")
      }
      let frames = Self.choices.map { id in
        XCTAssertTrue(hittable(app.buttons[id]), "\(id) at \(size)")
        return app.buttons[id].frame
      }
      for frame in frames {
        XCTAssertGreaterThanOrEqual(frame.minX, edge)
        XCTAssertLessThanOrEqual(frame.maxX, edge + 375)
      }
      if size == Self.largestText {
        XCTAssertLessThanOrEqual(frames[0].maxY, frames[1].minY + 0.5, "One choice a line")
        XCTAssertLessThanOrEqual(frames[1].maxY, frames[2].minY + 0.5, "One choice a line")
      }
      XCTAssertLessThanOrEqual(frames[2].maxY, app.keyboards.firstMatch.frame.minY, "Over the keyboard")
      XCTAssertTrue(hittable(app.buttons["send"]))
      shot(app, "new-thread-\(size)")
      app.terminate()
    }
  }

  /// The `/` list stands over the field, never on the choices. Here the choices take a line each, which
  /// leaves room under the field for the one command "/perm" lists.
  @MainActor func testSlashListStandsOverTheField() {
    let app = launch("model-picker", size: Self.largestStandardText, extra: ["LAYOUT_WIDTH": "375"])
    defer { app.terminate() }
    newThread(app)
    choose(app, "Fable", from: "picker-runtime")
    choose(app, "Bypass permissions", from: "picker-permission")
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is up")
    for typed in ["/", "perm"] {
      editor(app).typeText(typed)
      let list = app.descendants(matching: .any)["slash-completions"]
      XCTAssertTrue(list.appears(within: 10), typed)
      shot(app, "new-thread-slash-\(typed == "/" ? "all" : typed)")
      XCTAssertLessThanOrEqual(list.frame.maxY, editor(app).frame.minY, "Over the field: \(typed)")
      for id in Self.choices { XCTAssertTrue(hittable(app.buttons[id]), "\(id): \(typed)") }
    }
  }

  /// A hardware keyboard's Return picks one row of the `/` list: a command's values stay open to choose
  /// from, and a command that takes more words waits in the draft for them. `typeKey(.return)` never
  /// reaches the field; a newline does, as a key press and a submit, like a real key. The field is tapped before
  /// more is typed: once, on a Mac so busy that iOS froze over the key for 13 s, it lost the focus it had taken back.
  @MainActor func testOneHardwareReturnPicksOnce() {
    for screen in ["new-thread", "detail"] {
      let app = launch(screen, extra: ["LAYOUT_COMMANDS": "2"])
      if screen == "detail" { writeInThread(app, screen) } else { newThread(app) }
      _ = typeSlash(app, "return-\(screen)")
      editor(app).typeText("model")
      app.typeKey("\n", modifierFlags: [])
      // A new thread's value names its runtime first.
      let value = app.buttons.matching(
        NSPredicate(format: "identifier == 'slash-row' AND label ENDSWITH 'GPT-6.3-Astra'")
      ).firstMatch
      XCTAssertTrue(value.appears(within: 5), "\(screen): the values")
      XCTAssertFalse(value.disappears(within: 1), "\(screen): and they stay")
      // A message closes them.
      editor(app).tap()
      editor(app).typeText("a")
      XCTAssertTrue(value.disappears(within: 5), screen)
      editor(app).typeText(XCUIKeyboardKey.delete.rawValue)
      _ = typeSlash(app, "return-\(screen)-runtime")
      editor(app).typeText("tool1")
      app.typeKey("\n", modifierFlags: [])
      XCTAssertTrue(
        app.descendants(matching: .any)["slash-completions"].disappears(within: 5), "\(screen): picked")
      XCTAssertEqual(editor(app).value as? String, "/tool1 ", "\(screen): completed for more words")
      app.terminate()
    }
  }

  // MARK: A long `/` list

  /// Every row of the `/` list by its label, with its frame, in one look.
  @MainActor private func slashRows(_ app: XCUIApplication) -> [(label: String, frame: CGRect)] {
    guard let list = try? app.descendants(matching: .any)["slash-completions"].snapshot() else { return [] }
    var rows: [(label: String, frame: CGRect)] = []
    func walk(_ element: XCUIElementSnapshot) {
      if element.identifier == "slash-row" { rows.append((element.label, element.frame)) }
      element.children.forEach(walk)
    }
    walk(list)
    return rows
  }

  @MainActor private func slashRow(_ app: XCUIApplication, _ label: String) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "identifier == 'slash-row' AND label == %@", label)).firstMatch
  }

  /// Scrolls the list towards its end (`by` negative) or its start until every row named has been wholly in
  /// `room`, looking once at each stop. Gives the rows that never were, when the list goes no further. With
  /// `whole` false a row's middle is enough: where one row fills the room, a stop is seldom just at one.
  @MainActor private func unreached(
    _ labels: [String], in room: CGRect, whole: Bool = true, by step: CGFloat, _ app: XCUIApplication,
    startingWith initial: [(label: String, frame: CGRect)]? = nil
  ) -> [String] {
    var rows = initial ?? slashRows(app)
    var left = labels
    var top = CGFloat.nan
    var stuck = 0
    while true {
      for row in rows {
        let seen = whole ? row.frame.minY...row.frame.maxY : row.frame.midY...row.frame.midY
        if seen.lowerBound >= room.minY - 0.5 && seen.upperBound <= room.maxY + 0.5 {
          left.removeAll { $0 == row.label }
        }
      }
      let now = rows.first?.frame.minY ?? .nan
      stuck = abs(now - top) < 1 ? stuck + 1 : 0
      if left.isEmpty || stuck == 2 || rows.isEmpty { return left }
      top = now
      // At the largest text size the long stroke starts right at a row boundary.
      // If it did not scroll, try the shorter stroke inside the row before declaring
      // the list stuck. Both strokes stay inside the list.
      let distance = stuck == 0 ? step : step / 2
      let from = point(app, room.midX, room.midY - distance / 2)
      // Held at its end, so the rows stop where the finger does.
      from.press(
        forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .slow,
        thenHoldForDuration: 0.1)
      rows = slashRows(app)
    }
  }

  /// The room the rows of the list's card have: over its footer and below the navigation bar.
  @MainActor private func slashRoom(_ app: XCUIApplication, _ card: CGRect) -> CGRect {
    // The footer's words stand in its middle, over the card's bottom edge and under a hairline.
    let words = app.descendants(matching: .any)["slash-context"].firstMatch.frame
    let top = max(card.minY, app.navigationBars.firstMatch.frame.maxY)
    let bottom = 2 * words.midY - card.maxY - 1
    return CGRect(x: card.minX, y: top, width: card.width, height: bottom - top)
  }

  /// "/" typed in the field, which has the cursor. Gives the list's card.
  @MainActor private func typeSlash(_ app: XCUIApplication, _ name: String, line: UInt = #line) -> CGRect {
    editor(app).typeText("/")
    let list = app.descendants(matching: .any)["slash-completions"]
    XCTAssertTrue(list.appears(within: 10), name, line: line)
    let card = settledFrame(list)
    shot(app, "slash-long-\(name)")
    return card
  }

  /// A thread's field, tapped, with the keyboard up and at rest.
  @MainActor private func writeInThread(_ app: XCUIApplication, _ name: String) {
    XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60), name)
    XCTAssertTrue(hittable(editor(app)), name)
    editor(app).tap()
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is up: \(name)")
    _ = settledFrame(editor(app))
  }

  /// The card is exactly as wide as the composer it stands over, 16 pt from each side of the screen. Its rows
  /// stand one under the other inside it, each tall enough to tap, and nothing is drawn over the edges of one
  /// that is wholly in `room`: words taller or wider than their row leave dark marks there.
  @discardableResult
  @MainActor private func checkSlashList(
    _ app: XCUIApplication, _ card: CGRect, room: CGRect, _ name: String, line: UInt = #line
  ) -> [(label: String, frame: CGRect)] {
    let edge = (app.frame.width - 375) / 2
    XCTAssertEqual(card.minX, edge + 16, accuracy: 0.5, "\(name): the card's side", line: line)
    XCTAssertEqual(card.maxX, edge + 375 - 16, accuracy: 0.5, "\(name): the card's side", line: line)
    let rows = slashRows(app)
    let screenshot = app.screenshot()
    for (row, next) in zip(rows, rows.dropFirst()) {
      XCTAssertLessThanOrEqual(row.frame.maxY, next.frame.minY + 0.5, "\(name): \(row.label)", line: line)
    }
    for (label, frame) in rows {
      XCTAssertGreaterThanOrEqual(frame.height, 44, "\(name): \(label)", line: line)
      XCTAssertGreaterThanOrEqual(frame.minX, card.minX, "\(name): \(label)", line: line)
      XCTAssertLessThanOrEqual(frame.maxX, card.maxX, "\(name): \(label)", line: line)
      guard room.insetBy(dx: 0, dy: -0.5).contains(frame) else { continue }
      let inside = frame.insetBy(dx: 4, dy: 2)
      for strip in [
        CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 2),
        CGRect(x: frame.minX, y: inside.maxY, width: frame.width, height: 2),
        CGRect(x: frame.minX, y: frame.minY, width: 4, height: frame.height),
        CGRect(x: inside.maxX, y: frame.minY, width: 4, height: frame.height),
      ] {
        XCTAssertEqual(
          foregroundFraction(cropped(screenshot, to: strip), darkerThan: mutedShade), 0,
          "\(name): words over an edge of \(label)", line: line)
      }
    }
    return rows
  }

  /// With more commands than there is room for over the field, the keyboard up, on a 375 pt phone: the list
  /// stays below the navigation bar, every command can be scrolled wholly into it, and the
  /// first can be tapped after the last has been.
  @MainActor func testALongSlashListScrollsInTheRoomOverTheField() {
    for (name, screen, own) in [("new-thread", "model-picker", 3), ("thread", "detail", 6)] {
      let app = launch(screen, extra: ["LAYOUT_WIDTH": "375", "LAYOUT_COMMANDS": "12"])
      if screen == "detail" { writeInThread(app, name) } else { newThread(app) }
      let card = typeSlash(app, name)
      let room = slashRoom(app, card)
      let rows = checkSlashList(app, card, room: room, name)
      let labels = rows.map(\.label)
      XCTAssertEqual(labels.count, own + 12, "\(name): \(labels)")
      XCTAssertLessThanOrEqual(card.maxY, editor(app).frame.minY, name)
      // At a standard text size a row is one line, 44 pt tall, and the footer 40.
      for row in rows {
        XCTAssertEqual(row.frame.height, 44, accuracy: 0.5, "\(name): \(row.label)")
      }
      XCTAssertEqual(card.maxY - room.maxY, 41, accuracy: 0.5, "\(name): the hairline and the footer")
      // Leave at least one row of overlap so a row cut at one stop fits wholly at the next.
      let step = min(room.height * 0.75, room.height - 44)
      XCTAssertEqual(
        unreached(labels, in: room, by: -step, app, startingWith: rows), [],
        "\(name): out of reach in \(room)")
      XCTAssertTrue(hittable(slashRow(app, labels[labels.count - 1])), "\(name): the last can be tapped")
      XCTAssertEqual(unreached([labels[0]], in: room, by: step, app), [], "\(name): back to the first")
      XCTAssertGreaterThanOrEqual(
        app.descendants(matching: .any)["slash-completions"].frame.minY,
        app.navigationBars.firstMatch.frame.maxY - 0.5, "The list stays below the bar: \(name)")
      // The first command lists its values.
      slashRow(app, labels[0]).tap()
      let commands = app.buttons.matching(
        NSPredicate(format: "identifier == 'slash-row' AND label BEGINSWITH '/'"))
      XCTAssertTrue(commands.firstMatch.disappears(within: 10), "\(name): \(labels[0]) was taken")
      XCTAssertTrue(app.buttons["slash-row"].firstMatch.exists, name)
      shot(app, "slash-long-\(name)-values")
      app.terminate()
    }
  }

  /// The list's card clears the navigation bar and the field, the field clears the keyboard, and the list's
  /// heading and first row are whole in it.
  @MainActor private func checkListLeavesTheField(
    _ app: XCUIApplication, _ card: CGRect, heading: String, _ name: String, line: UInt = #line
  ) {
    let list = app.descendants(matching: .any)["slash-completions"]
    shot(app, "slash-field-\(name)")
    let bar = app.navigationBars.firstMatch.frame.maxY
    let field = editor(app).frame
    let words = app.descendants(matching: .any)["slash-context"].firstMatch.frame
    // The footer can say the same words, and it stands lower.
    let title =
      list.staticTexts.matching(NSPredicate(format: "label == %@", heading)).allElementsBoundByIndex
      .map(\.frame).min { $0.minY < $1.minY } ?? .null
    let first = slashRows(app).first?.frame ?? .null
    let found = "\(name): bar \(bar), card \(card), heading \(title), row \(first), field \(field)"
    XCTAssertGreaterThanOrEqual(card.minY, bar - 0.5, "Under the bar: \(found)", line: line)
    XCTAssertLessThanOrEqual(card.maxY, field.minY, "Over the field: \(found)", line: line)
    XCTAssertLessThanOrEqual(
      field.maxY, app.keyboards.firstMatch.frame.minY, "Under the keyboard: \(found)", line: line)
    XCTAssertGreaterThanOrEqual(title.minY, card.minY, "The heading: \(found)", line: line)
    XCTAssertLessThanOrEqual(title.maxY, first.minY + 0.5, "The heading: \(found)", line: line)
    XCTAssertLessThanOrEqual(
      first.maxY, 2 * words.midY - card.maxY - 0.5, "The first row: \(found)", line: line)
  }

  /// What the new-thread screen's elements are called, in the order they are read.
  @MainActor private func readingOrder(_ app: XCUIApplication) -> [String] {
    guard let screen = try? app.descendants(matching: .any)["new-thread"].firstMatch.snapshot() else {
      return []
    }
    var names: [String] = []
    func walk(_ element: XCUIElementSnapshot) {
      if !element.identifier.isEmpty { names.append(element.identifier) }
      element.children.forEach(walk)
    }
    walk(screen)
    return names
  }

  /// A thread the mirror does not hold, which a pick then fails on (`LAYOUT_UPDATES_THREAD`).
  private static let gone = "that was removed on another device a while ago"

  /// The largest text size, which leaves the list the least room; `SlashListTests` checks how the heights add
  /// up. A new thread's choices step aside while the list shows, since it lists them too, so there is room
  /// for it and the field. A row is as tall as its words, and every command can be scrolled to. A tap beside the
  /// list puts the keyboard away and leaves the list, with the choices under the field. When it closes the
  /// choices are back where they were. Then the list in a thread, and a pick that fails.
  @MainActor func testTheSlashListAtTheLargestText() {
    let app = newThreadOverTabs(
      size: Self.largestText,
      extra: ["LAYOUT_WIDTH": "375", "LAYOUT_COMMANDS": "2", "LAYOUT_UPDATES_THREAD": Self.gone])
    defer { app.terminate() }
    let keyboard = settledFrame(app.keyboards.firstMatch).minY
    let order = readingOrder(app)
    let place = app.buttons["picker-place"].frame
    XCTAssertEqual(order.filter(Self.choices.contains), Self.choices)
    let list = app.descendants(matching: .any)["slash-completions"]
    let card = typeSlash(app, "new-thread-ax5")
    checkListLeavesTheField(app, card, heading: "New thread", "The commands")
    for id in Self.choices { XCTAssertFalse(app.buttons[id].exists, "\(id) steps aside") }
    checkKeyboardStays(app, at: keyboard, "The list opened")
    // The room holds any one row whole, and each can be scrolled into it.
    let room = slashRoom(app, card)
    let rows = checkStackedRows(app, card, room: room, count: 3 + 2, "The commands")
    let labels = rows.map(\.label)
    XCTAssertEqual(
      unreached(labels, in: room, whole: false, by: -room.height * 0.8, app, startingWith: rows), [],
      "Out of reach in \(room)")
    checkSlashList(app, card, room: room, "The commands, at their end")
    let last = slashRow(app, labels.last ?? "")
    XCTAssertTrue(hittable(last), "The last can be tapped")
    checkKeyboardStays(app, at: keyboard, "The list scrolled")
    // Another list starts at its top, with its first row clear of the navigation bar. One scrolled by less than
    // the bar covers is the hard one: its first row is then in the card, and under the bar.
    editor(app).typeText("t")
    XCTAssertTrue(slashRow(app, labels[0]).disappears(within: 10), "Narrowed")
    let narrowed = slashRows(app)
    XCTAssertEqual(narrowed.count, 2)
    drag(point(app, room.midX, room.midY), 0, -60)
    XCTAssertLessThan(
      slashRows(app).first?.frame.minY ?? .nan, (narrowed.first?.frame.minY ?? .nan) - 20, "It scrolls")
    editor(app).typeText(XCUIKeyboardKey.delete.rawValue)
    XCTAssertTrue(slashRow(app, labels[0]).appears(within: 10), "All again")
    XCTAssertEqual(
      settledFrame(slashRow(app, labels[0])).minY, rows[0].frame.minY, accuracy: 0.5, "From the top again")
    checkTapBesideTheList(app, card)
    writeAgain(app)
    // A command's values are a list too.
    editor(app).typeText("model")
    XCTAssertTrue(last.disappears(within: 10), "Narrowed to one")
    XCTAssertEqual(editor(app).value as? String, "/model", "The cursor is back after the draft")
    app.buttons["slash-choose"].tap()
    XCTAssertTrue(slashRow(app, "Codex \u{00B7} Default, Current").appears(within: 10), "The values")
    checkListLeavesTheField(app, settledFrame(list), heading: "Choose runtime and model", "The values")
    // The runtime and the model have a line each, in the title's size: one name alone takes less.
    let astra = slashRow(app, "Codex \u{00B7} GPT-6.3-Astra")
    XCTAssertGreaterThan(astra.frame.height, 110, "\(astra.frame)")
    for id in Self.choices { XCTAssertFalse(app.buttons[id].exists, "\(id), values") }
    // A message closes it: the choices are back where they were, in their order.
    editor(app).typeText("a")
    XCTAssertTrue(list.disappears(within: 10))
    XCTAssertTrue(app.buttons["picker-permission"].appears(within: 10), "The choices are back")
    XCTAssertEqual(settledFrame(app.buttons["picker-place"]).minY, place.minY, accuracy: 0.5)
    XCTAssertEqual(readingOrder(app), order)
    checkKeyboardStays(app, at: keyboard, "The list closed")
    // The cursor never left the field.
    editor(app).typeText("b")
    XCTAssertEqual(editor(app).value as? String, "ab")
    point(app, app.frame.midX, app.navigationBars.firstMatch.frame.maxY + 20).tap()
    expectKeyboardDown(app, "The empty space")
    XCTAssertTrue(hittable(app.buttons["send"]) && app.buttons["send"].isEnabled, "Send can be pressed")
    app.buttons["send"].tap()
    XCTAssertTrue(
      app.descendants(matching: .any)["new-thread-status"].firstMatch.appears(within: 10), "Send works")
    XCTAssertFalse(app.keyboards.firstMatch.exists, "Send leaves the keyboard down")
    openThread(app)
    let whole = typeSlash(app, "thread-ax5")
    XCTAssertLessThanOrEqual(whole.maxY, editor(app).frame.minY, "Over a thread's field")
    let first = checkStackedRows(app, whole, room: slashRoom(app, whole), count: 6 + 2, "In a thread")[0]
    XCTAssertGreaterThanOrEqual(
      first.frame.minY, app.navigationBars.firstMatch.frame.maxY - 0.5, "The first row under the bar")
    XCTAssertTrue(hittable(slashRow(app, first.label)), "The first can be tapped")
    checkFailedPick(app, "ax5")
  }

  /// From the new-thread screen, its keyboard on its way out, to thread-1 by its tab, with the cursor in the
  /// field.
  @MainActor private func openThread(_ app: XCUIApplication) {
    XCTAssertTrue(hittable(app.buttons["tab-thread-1"]), "The tab")
    app.buttons["tab-thread-1"].tap()
    writeInThread(app, "thread-1")
  }

  /// The rows of a list whose parts stand one under the other: the command has a line, and its title another,
  /// and any one of them fits in `room`. Gives them.
  @MainActor private func checkStackedRows(
    _ app: XCUIApplication, _ card: CGRect, room: CGRect, count: Int, _ name: String, line: UInt = #line
  ) -> [(label: String, frame: CGRect)] {
    let rows = checkSlashList(app, card, room: room, name, line: line)
    XCTAssertEqual(rows.count, count, "\(name): \(rows.map(\.label))", line: line)
    for row in rows {
      XCTAssertGreaterThan(row.frame.height, 80, "\(name): \(row.label)", line: line)
      XCTAssertLessThanOrEqual(row.frame.height, room.height, "\(name): \(row.label)", line: line)
    }
    return rows
  }

  /// A tap beside the `/` list puts the keyboard away and the page to rest, and leaves the list, as in a thread.
  @MainActor private func checkTapBesideTheList(
    _ app: XCUIApplication, _ card: CGRect, line: UInt = #line
  ) {
    point(app, card.minX - 10, card.midY).tap()
    expectKeyboardDown(app, "Beside the list", line: line)
    checkTabsUnderTheField(app, line: line)
    let list = app.descendants(matching: .any)["slash-completions"]
    XCTAssertTrue(list.exists, "The list stays", line: line)
    expectNoChoices(app, "Beside the list", line: line)
    XCTAssertLessThanOrEqual(settledFrame(list).maxY, editor(app).frame.minY, line: line)
    shot(app, "slash-keyboard-down")
  }

  /// At the largest standard text size a value too long for its row is cut: it never makes the card wider than
  /// the field. The list keeps its own scrolling and taps, and a tap beside it puts the keyboard away. Then a
  /// pick that fails in a thread.
  @MainActor func testTheSlashListAtTheLargestStandardText() {
    let app = newThreadOverTabs(
      size: Self.largestStandardText,
      extra: [
        "LAYOUT_WIDTH": "375", "LAYOUT_COMMANDS": "12", "LAYOUT_LONG_PLACE": "1",
        "LAYOUT_UPDATES_THREAD": Self.gone,
      ])
    defer { app.terminate() }
    chooseEnvironment(app)
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The sheet gives the keyboard back")
    let keyboard = settledFrame(app.keyboards.firstMatch).minY
    let card = typeSlash(app, "long-value")
    let room = slashRoom(app, card)
    let first = checkSlashList(app, card, room: room, "A long value").first
    XCTAssertEqual(first?.label.contains("customer-portal-billing-service"), true, "Spoken whole")
    let inside = point(app, room.midX, room.midY)
    drag(inside, 0, -80)
    XCTAssertLessThan(
      slashRows(app).first?.frame.minY ?? .nan, (first?.frame.minY ?? .nan) - 20, "The list scrolls")
    checkKeyboardStays(app, at: keyboard, "The list scrolled up")
    drag(inside, 0, 120)
    checkKeyboardStays(app, at: keyboard, "The list scrolled down")
    app.descendants(matching: .any)["slash-context"].firstMatch.tap()
    expectKeyboardStays(app, at: keyboard, "The footer")
    checkTapBesideTheList(app, card)
    openThread(app)
    _ = typeSlash(app, "thread-xxxl")
    checkFailedPick(app, "xxxl")
  }

  /// A pick that failed says so in the footer: where there is no room for both, in place of what Return does.
  /// The thread's list shows, for "/".
  @MainActor private func checkFailedPick(_ app: XCUIApplication, _ look: String) {
    let list = app.descendants(matching: .any)["slash-completions"]
    editor(app).typeText("perm")
    app.buttons["slash-choose"].tap()
    // A tap, never an arrow key: that is a hardware keyboard's, and the one on screen goes away for it and
    // comes back under the next tap.
    let readOnly = app.buttons.matching(
      NSPredicate(format: "identifier == 'slash-row' AND label BEGINSWITH 'Read only'")
    ).firstMatch
    XCTAssertTrue(hittable(readOnly), look)
    readOnly.tap()
    let failure = list.staticTexts["Thread \(Self.gone) does not exist."].firstMatch
    XCTAssertTrue(failure.appears(within: 10), "\(look): the failure")
    let card = settledFrame(list)
    shot(app, "slash-failure-\(look)")
    let words = app.descendants(matching: .any)["slash-context"].firstMatch.frame
    XCTAssertGreaterThan(words.width, card.width * 0.75, "\(look): \(words) in \(card)")
    XCTAssertGreaterThanOrEqual(words.minX, card.minX, look)
    XCTAssertLessThanOrEqual(words.maxX, card.maxX, look)
    let screenshot = app.screenshot()
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: words)), 0.02, "\(look): drawn")
    // What Return does gives way to them on the screen, and is still there for VoiceOver, after them.
    let footer = CGRect(x: card.minX + 1, y: words.minY, width: card.width - 2, height: words.height)
    XCTAssertEqual(
      foregroundFraction(cropped(screenshot, to: footer)), 0, "\(look): only the failure")
    // In one look: a query for each label took seconds.
    var spoken: [String] = []
    func walk(_ element: XCUIElementSnapshot) {
      spoken.append(element.label)
      element.children.forEach(walk)
    }
    if let list = try? list.snapshot() { walk(list) }
    let said = spoken.lastIndex(of: "Thread \(Self.gone) does not exist.")
    let hint = spoken.lastIndex { $0.hasPrefix("Use Read only") }
    XCTAssertNotNil(hint, "\(look): \(spoken)")
    XCTAssertLessThan(said ?? .max, hint ?? 0, "\(look): \(spoken)")
    // The row that failed is still whole over it.
    XCTAssertLessThanOrEqual(readOnly.frame.maxY, words.minY, "\(look): \(readOnly.frame) over \(words)")
    XCTAssertGreaterThanOrEqual(readOnly.frame.minY, card.minY, look)
    XCTAssertGreaterThanOrEqual(card.minY, app.navigationBars.firstMatch.frame.maxY - 0.5, look)
    XCTAssertLessThanOrEqual(card.maxY, editor(app).frame.minY, look)
  }

  // MARK: Putting a new thread's keyboard away

  /// The new-thread screen over two open tabs, the keyboard up.
  @MainActor private func newThreadOverTabs(
    size: String? = nil, extra: [String: String] = [:], atRest: Bool = false
  ) -> XCUIApplication {
    let app = launch(
      "new-thread", size: size, extra: ["LAYOUT_TABS": "thread-1,thread-2"].merging(extra) { $1 })
    if atRest { newThreadAtRest(app) } else { newThread(app) }
    return app
  }

  @MainActor private func point(_ app: XCUIApplication, _ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
  }

  /// The middle of the empty space, between the navigation bar, or a notice under it, and the field.
  @MainActor private func emptySpace(_ app: XCUIApplication) -> XCUICoordinate {
    let notice = app.descendants(matching: .any)["host-notice"].firstMatch
    let top = notice.exists ? notice.frame.maxY : app.navigationBars.firstMatch.frame.maxY
    return point(app, app.frame.midX, (top + editor(app).frame.minY) / 2)
  }

  @MainActor private func drag(
    _ from: XCUICoordinate, _ dx: CGFloat, _ dy: CGFloat, _ velocity: XCUIGestureVelocity = .slow
  ) {
    from.press(
      forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: dx, dy: dy)), withVelocity: velocity,
      thenHoldForDuration: 0)
  }

  /// The keyboard has gone, and the open tabs show.
  @MainActor private func expectKeyboardDown(_ app: XCUIApplication, _ step: String, line: UInt = #line) {
    XCTAssertTrue(app.keyboards.firstMatch.disappears(within: 10), "\(step): the keyboard goes", line: line)
    let strip = app.descendants(matching: .any)["tab-strip"].firstMatch
    XCTAssertTrue(strip.appears(within: 10), "\(step): the tabs show", line: line)
  }

  /// The choices cannot be pressed. They are not spoken either, which XCTest cannot tell: it lists what is hidden.
  @MainActor private func expectNoChoices(_ app: XCUIApplication, _ step: String, line: UInt = #line) {
    for id in Self.choices {
      let gone = NSPredicate { choice, _ in !((choice as? XCUIElement)?.isHittable ?? false) }
      let wait = XCTNSPredicateExpectation(predicate: gone, object: app.buttons[id])
      XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 5), .completed, "\(step): \(id)", line: line)
    }
  }

  /// The open tabs are at rest under the field, on the screen.
  @MainActor private func checkTabsUnderTheField(_ app: XCUIApplication, line: UInt = #line) {
    let tabs = settledFrame(app.descendants(matching: .any)["tab-strip"].firstMatch)
    // The one control, by the name it has while the `/` list shows.
    let control = app.buttons.matching(NSPredicate(format: "identifier IN {'send', 'slash-choose'}"))
      .firstMatch
    XCTAssertLessThanOrEqual(control.frame.maxY, tabs.minY, line: line)
    XCTAssertLessThanOrEqual(tabs.maxY, app.frame.maxY, line: line)
  }

  /// The keyboard is where it was, in one look. Nothing but the field raises it again, so after several touches
  /// `expectKeyboardStays` waits once for them all, for one still on its way out.
  @MainActor private func checkKeyboardStays(
    _ app: XCUIApplication, at top: CGFloat, _ step: String, line: UInt = #line
  ) {
    guard let keyboard = try? app.keyboards.firstMatch.snapshot() else {
      return XCTFail("\(step): the keyboard stays", line: line)
    }
    XCTAssertEqual(keyboard.frame.minY, top, accuracy: 0.5, step, line: line)
    XCTAssertFalse(app.descendants(matching: .any)["tab-strip"].exists, step, line: line)
  }

  /// The keyboard is where it was a second later, too: one on its way out still exists for a moment.
  @MainActor private func expectKeyboardStays(
    _ app: XCUIApplication, at top: CGFloat, _ step: String, line: UInt = #line
  ) {
    pause(afterLookStartedAt: .now, atLeast: 1)
    checkKeyboardStays(app, at: top, step, line: line)
  }

  /// A tap on the field brings the keyboard back. On its middle by position: `tap()` on the element itself
  /// puts the cursor before the draft, where a finger there puts it after.
  @MainActor private func writeAgain(_ app: XCUIApplication, _ step: String = "", line: UInt = #line) {
    editor(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "A tap on the field \(step)", line: line)
    _ = settledFrame(editor(app))
  }

  /// Opens the permission's menu and taps beside it, on the empty space.
  @MainActor private func leaveMenu(_ app: XCUIApplication, _ step: String, line: UInt = #line) {
    XCTAssertTrue(hittable(app.buttons["picker-permission"]), step, line: line)
    app.buttons["picker-permission"].tap()
    let option = item(app, "Full access")
    XCTAssertTrue(hittable(option), step, line: line)
    point(app, 40, app.navigationBars.firstMatch.frame.maxY + 40).tap()
    XCTAssertTrue(option.disappears(within: 10), step, line: line)
  }

  /// The names of the field's VoiceOver actions, read now: the harness counts its answers, and this waits for
  /// the next one.
  @MainActor private func fieldActions(_ app: XCUIApplication, line: UInt = #line) -> String {
    let answer = app.descendants(matching: .any)["fixture.field-actions"].firstMatch
    func read() -> String { answer.exists ? answer.label : "" }
    func count(_ actions: String) -> Int { Int(actions.prefix { $0 != ":" }) ?? 0 }
    let before = count(read())
    notify_post("com.cacheplane.b4app.layout.read-field-actions")
    let deadline = Date.now.addingTimeInterval(10)
    var actions = read()
    while count(actions) == before, Date.now < deadline {
      pause(afterLookStartedAt: .now, atLeast: 0.1)
      actions = read()
    }
    XCTAssertGreaterThan(count(actions), before, "The harness answers", line: line)
    XCTAssertFalse(actions.contains("no field"), "The harness finds the field: \(actions)", line: line)
    return actions
  }

  /// A tap on the empty space puts the keyboard away and keeps the draft, and so do a drag down from it, a drag so
  /// short that it is a tap, and an action on the field for VoiceOver, there only while the field has the cursor. A
  /// longer drag up or sideways, or one that starts on the notice, the field or a choice, does not, nor does a menu
  /// left by a tap beside it. The field brings it back, and a swipe right is still Back.
  @MainActor func testATapOrADragDownPutsTheNewThreadsKeyboardAway() {
    // Once a folder is chosen, with a line at the top that its Mac is offline.
    let app = newThreadOverTabs(extra: ["LAYOUT_NOTICE": "host-offline"])
    defer { app.terminate() }
    editor(app).typeText("Hello")
    shot(app, "new-thread-keyboard-up")
    emptySpace(app).tap()
    expectKeyboardDown(app, "The empty space")
    checkTabsUnderTheField(app)
    XCTAssertEqual(editor(app).value as? String, "Hello", "The draft stays")
    shot(app, "new-thread-keyboard-down")
    var actions = fieldActions(app)
    XCTAssertFalse(actions.contains("Hide keyboard"), actions)
    writeAgain(app)
    chooseEnvironment(app)
    let notice = app.descendants(matching: .any)["host-notice"].firstMatch
    XCTAssertTrue(notice.appears(within: 10))
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The sheet gives the keyboard back")
    _ = settledFrame(editor(app))
    editor(app).typeText("!")
    XCTAssertEqual(editor(app).value as? String, "Hello!", "The cursor is back after the draft")

    // What leaves it up.
    let top = settledFrame(app.keyboards.firstMatch).minY
    // On the notice's upper half. Its background, and so its frame, goes on up under the navigation bar, and
    // SwiftUI gives the empty space the touches up to about 15 pt over it.
    let noticeFrame = notice.frame
    let onNotice = noticeFrame.maxY - 26
    XCTAssertGreaterThan(onNotice, app.navigationBars.firstMatch.frame.maxY, "Under the bar")
    let line = point(app, noticeFrame.midX, onNotice)
    line.tap()
    checkKeyboardStays(app, at: top, "A tap on the notice")
    drag(line, 0, 60, .default)
    checkKeyboardStays(app, at: top, "Down from the notice")
    let middle = (noticeFrame.maxY + editor(app).frame.minY) / 2
    let space = point(app, app.frame.midX, middle)
    let left = point(app, app.frame.width * 0.3, middle + 20)
    for (from, dx, dy, step) in [
      (space, -60, 5, "Sideways"), (space, -150, 10, "Far sideways"), (left, 0, -60, "Up"),
      (editor(app).coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)), 0, 60, "From the field"),
    ] as [(XCUICoordinate, CGFloat, CGFloat, String)] {
      drag(from, dx, dy, .default)
      checkKeyboardStays(app, at: top, step)
    }
    let permission = app.buttons["picker-permission"].frame
    drag(point(app, permission.midX, permission.midY), 0, 60)
    // The drag may open the menu, and on a slow runner late: this is also the time a keyboard on its way out
    // after any touch above would need.
    let open = item(app, "Read only")
    if open.appears(within: 2) {
      open.tap()
      XCTAssertTrue(open.disappears(within: 10))
    }
    checkKeyboardStays(app, at: top, "From a choice")
    // Taking from a menu with the keyboard up is `testNewThreadComposerShowsItsChoices`'.
    leaveMenu(app, "A menu left")
    expectKeyboardStays(app, at: top, "A menu left")

    // What puts it away. A finger that hardly moves is a tap, as in a thread, whichever way it went: the drags
    // down are longer than that.
    actions = fieldActions(app)
    XCTAssertTrue(actions.contains("Hide keyboard"), actions)
    for (step, away) in [
      ("VoiceOver's action", { notify_post("com.cacheplane.b4app.layout.run-hide-keyboard") }),
      ("A tap that slid up", { self.drag(space, 0, -15) }),
      ("A tap that slid sideways", { self.drag(left, -15, 0) }),
      ("Straight down", { self.drag(left, 0, 100) }),
      ("Down from the empty space", { self.drag(space, 10, 150) }),
    ] as [(String, () -> Void)] {
      away()
      expectKeyboardDown(app, step)
      writeAgain(app, "after: \(step)")
    }
    XCTAssertEqual(editor(app).value as? String, "Hello!", "The draft stays")
    swipeBack(app, fromX: app.frame.width * 0.15, y: middle)
    XCTAssertTrue(app.buttons["new-thread-dock"].appears(within: 10), "A swipe right goes back")
  }

  @MainActor func testLargestTextKeepsControlsHittable() {
    let app = launch("detail", size: Self.largestText)
    // The thread, not the new-thread composer that shows while it opens.
    XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60))
    XCTAssertTrue(app.buttons["composer-plus"].appears(within: 10))
    shot(app, "thread-composer-ax")
    XCTAssertTrue(hittable(app.buttons["composer-plus"]))
    XCTAssertTrue(hittable(app.buttons["send"]))
    app.terminate()
  }
}
