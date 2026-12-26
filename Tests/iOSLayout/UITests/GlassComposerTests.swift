import XCTest
import notify

/// The iPhone's composer is Liquid Glass (D-288): a glass capsule holding the draft and its round
/// control. In a thread a glass ＋ beside it holds the model and the permission. On a new thread there is no
/// ＋: the folder, the runtime and model, and the permission are small menus under the field.
final class GlassComposerTests: XCTestCase {
  private static let largestStandardText = "UICTContentSizeCategoryXXXL"
  private static let largestText = "UICTContentSizeCategoryAccessibilityXXXL"
  private static let leastAccessibilityText = "UICTContentSizeCategoryAccessibilityM"
  /// The third of the five accessibility sizes.
  private static let middleAccessibilityText = "UICTContentSizeCategoryAccessibilityXL"

  /// `size` is a content size category's name; `extra` adds to the harness's environment.
  @MainActor private func launch(
    _ screen: String, size: String? = nil, extra: [String: String] = [:]
  ) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": screen, "LAYOUT_NOTICE": "healthy"].merging(extra) { $1 }
    if let size { app.launchArguments += ["-UIPreferredContentSizeCategoryName", size] }
    app.launch()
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
    Self.choices.map { app.buttons[$0].exists ? app.buttons[$0].value as? String ?? "" : "not on screen" }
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

  /// The new-thread screen, ready to be touched. It takes the cursor as it opens, so the keyboard carries
  /// the field and its choices up. XCTest fails a test that asks whether an element can be hit while it
  /// moves ("Failed to determine hittability"), so the row is at rest over the keyboard first.
  @MainActor private func newThread(_ app: XCUIApplication) {
    XCTAssertTrue(app.navigationBars.staticTexts["New thread"].appears(within: 60))
    XCTAssertTrue(app.buttons["picker-place"].appears(within: 10), "The choices are under the field")
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is up")
    _ = settledFrame(app.buttons["picker-place"])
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
        XCTAssertGreaterThanOrEqual(app.buttons[id].frame.minY, editor(app).frame.maxY, id)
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

  /// On a 375 pt phone with long names the folder has a line of its own, over the other two.
  @MainActor func testLongNamesPutTheFolderOnItsOwnLine() {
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
      XCTAssertLessThanOrEqual(frames[0].maxY, frames[1].minY + 0.5, "The folder is over the others")
      XCTAssertEqual(frames[1].midY, frames[2].midY, accuracy: 0.5, "The others share a line")
      XCTAssertLessThanOrEqual(frames[1].maxX, frames[2].minX)
      for frame in frames {
        XCTAssertGreaterThanOrEqual(frame.minX, edge)
        XCTAssertLessThanOrEqual(frame.maxX, edge + 375)
        XCTAssertGreaterThanOrEqual(frame.height, 44)
      }
      shot(app, "long-names-375-\(provider)")
    }
  }

  /// At every standard text size, on a 375 pt phone and a 402 pt one, the model and the permission are
  /// as wide as they are with nothing beside them: neither is cut, and all three stay in the row.
  @MainActor func testStandardTextCutsNeitherModelNorPermission() throws {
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
      XCTAssertEqual(width("picker-runtime"), width("alone-runtime"), accuracy: 0.5, "\(name): the model")
      XCTAssertEqual(
        width("picker-permission"), width("alone-permission"), accuracy: 0.5, "\(name): the permission")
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
    _ labels: [String], in room: CGRect, whole: Bool = true, by step: CGFloat, _ app: XCUIApplication
  ) -> [String] {
    var left = labels
    var top = CGFloat.nan
    var stuck = 0
    while true {
      let rows = slashRows(app)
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
      let from = app.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: room.midX, dy: room.midY))
      // Held at its end, so the rows stop where the finger does.
      from.press(
        forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: step)), withVelocity: .slow,
        thenHoldForDuration: 0.1)
    }
  }

  /// A thread or the new-thread screen on a 375 pt phone, the keyboard up and "/" typed, its runtime with
  /// twelve commands of its own; with `longFolder` a new thread starts in one whose name is long. Gives the
  /// list's card, and the room its rows have in it: over the footer and below the navigation bar.
  @MainActor private func openSlashList(
    _ screen: String, size: String? = nil, longFolder: Bool = false, _ name: String
  ) -> (app: XCUIApplication, card: CGRect, room: CGRect) {
    let app = launch(
      screen, size: size,
      extra: ["LAYOUT_WIDTH": "375", "LAYOUT_COMMANDS": "12", "LAYOUT_LONG_PLACE": longFolder ? "1" : "0"])
    if screen == "detail" {
      XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60), name)
    } else {
      newThread(app)
      if longFolder { chooseEnvironment(app) }
    }
    XCTAssertTrue(hittable(editor(app)), name)
    editor(app).tap()
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is up: \(name)")
    _ = settledFrame(editor(app))
    editor(app).typeText("/")
    let list = app.descendants(matching: .any)["slash-completions"]
    XCTAssertTrue(list.appears(within: 10), name)
    let card = settledFrame(list)
    shot(app, "slash-long-\(name)")
    // The footer's words stand in its middle, over the card's bottom edge and under a hairline.
    let words = app.descendants(matching: .any)["slash-context"].firstMatch.frame
    let top = max(card.minY, app.navigationBars.firstMatch.frame.maxY)
    let bottom = 2 * words.midY - card.maxY - 1
    return (app, card, CGRect(x: card.minX, y: top, width: card.width, height: bottom - top))
  }

  /// The card is exactly as wide as the composer it stands over, 16 pt from each side of the screen. Its rows
  /// stand one under the other inside it, each tall enough to tap, and nothing is drawn over the edges of one
  /// that is wholly in `room`: words taller or wider than their row leave dark marks there.
  @MainActor private func checkSlashList(
    _ app: XCUIApplication, _ card: CGRect, room: CGRect, _ name: String, line: UInt = #line
  ) {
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
  }

  /// With more commands than there is room for over the field, the keyboard up, on a 375 pt phone: the list
  /// stays below the navigation bar, every command can be scrolled wholly into it, and the
  /// first can be tapped after the last has been.
  @MainActor func testALongSlashListScrollsInTheRoomOverTheField() {
    for (name, screen, own) in [("new-thread", "model-picker", 3), ("thread", "detail", 6)] {
      let (app, card, room) = openSlashList(screen, name)
      let labels = slashRows(app).map(\.label)
      XCTAssertEqual(labels.count, own + 12, "\(name): \(labels)")
      XCTAssertLessThanOrEqual(card.maxY, editor(app).frame.minY, name)
      checkSlashList(app, card, room: room, name)
      // At a standard text size a row is one line, 44 pt tall, and the footer 40.
      for row in slashRows(app) {
        XCTAssertEqual(row.frame.height, 44, accuracy: 0.5, "\(name): \(row.label)")
      }
      XCTAssertEqual(card.maxY - room.maxY, 41, accuracy: 0.5, "\(name): the hairline and the footer")
      // Down to the last command, and back up to the first. A stop moves less than the rows seen whole.
      let step = min(room.height * 0.4, room.height - 44)
      XCTAssertEqual(unreached(labels, in: room, by: -step, app), [], "\(name): out of reach in \(room)")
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

  /// A value too long for its row is cut: it never makes the card wider than the field.
  @MainActor func testALongValueStaysInTheSlashList() {
    for (name, size) in [("default", nil), ("xxxl", Self.largestStandardText)] as [(String, String?)] {
      let name = "long-value-\(name)"
      let (app, card, room) = openSlashList("model-picker", size: size, longFolder: true, name)
      XCTAssertTrue(
        slashRows(app).first?.label.contains("customer-portal-billing-service") == true,
        "\(name): spoken whole")
      checkSlashList(app, card, room: room, name)
      app.terminate()
    }
  }

  /// At the accessibility text sizes a row is as tall as its words, the card stays as wide as the field, and
  /// every command can still be scrolled to and taken.
  @MainActor func testTheSlashListFitsAccessibilityText() {
    for (look, size) in [("ax3", Self.middleAccessibilityText), ("ax5", Self.largestText)] {
      for (screen, own) in [("model-picker", 3), ("detail", 6)] {
        let name = "\(screen)-\(look)"
        let (app, card, room) = openSlashList(screen, size: size, name)
        let rows = slashRows(app)
        let labels = rows.map(\.label)
        XCTAssertEqual(labels.count, own + 12, "\(name): \(labels)")
        checkSlashList(app, card, room: room, name)
        XCTAssertLessThanOrEqual(card.maxY, editor(app).frame.minY, name)
        XCTAssertTrue(hittable(slashRow(app, labels[0])), "\(name): the first can be tapped")
        // Another list starts at its top, with its first row clear of the navigation bar.
        let first = rows.first?.frame.minY ?? .nan
        editor(app).typeText("m")
        XCTAssertTrue(slashRow(app, labels[labels.count - 1]).disappears(within: 10), "\(name): narrowed")
        app.keys["delete"].tap()
        XCTAssertTrue(slashRow(app, labels[labels.count - 1]).appears(within: 10), "\(name): all again")
        XCTAssertEqual(
          settledFrame(slashRow(app, labels[0])).minY, first, accuracy: 0.5, "\(name): the first row again")
        XCTAssertGreaterThanOrEqual(first, room.minY - 0.5, "\(name): the first row under the bar")
        // The command has a line, and its title another.
        for row in rows { XCTAssertGreaterThan(row.frame.height, 80, "\(name): \(row.label)") }
        // The room holds any one row whole, and each can be scrolled into it.
        for row in rows { XCTAssertLessThanOrEqual(row.frame.height, room.height, "\(name): \(row.label)") }
        XCTAssertEqual(
          unreached(labels, in: room, whole: false, by: -room.height * 0.4, app), [],
          "\(name): out of reach in \(room)")
        checkSlashList(app, card, room: room, "\(name), at its end")
        shot(app, "slash-long-\(name)-end")
        // The last is the runtime's own and takes more words, so it is completed in the draft.
        slashRow(app, labels[labels.count - 1]).tap()
        XCTAssertTrue(
          app.buttons["slash-row"].firstMatch.disappears(within: 10), "\(name): the last was taken")
        XCTAssertEqual((editor(app).value as? String)?.hasPrefix("/tool12"), true, name)
        app.terminate()
      }
    }
  }

  /// The list's card clears the navigation bar and the field, the field clears the keyboard, and the list's
  /// heading and first row are whole in it.
  @MainActor private func checkListLeavesTheField(
    _ app: XCUIApplication, heading: String, _ name: String, line: UInt = #line
  ) {
    let list = app.descendants(matching: .any)["slash-completions"]
    let card = settledFrame(list)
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

  /// At the accessibility text sizes a new thread's choices step aside while the list shows, since it lists
  /// them too, so there is room for it and the field. They are back when it closes, the keyboard never having
  /// moved.
  @MainActor func testTheSlashListLeavesTheFieldAtAccessibilityText() {
    // Each size with more than a row of one name takes there, and less than one of two.
    for (look, size, oneName) in [
      ("ax1", Self.leastAccessibilityText, 60.0), ("ax3", Self.middleAccessibilityText, 80),
      ("ax5", Self.largestText, 110),
    ] {
      let app = launch("model-picker", size: size, extra: ["LAYOUT_WIDTH": "375", "LAYOUT_COMMANDS": "12"])
      newThread(app)
      let keyboard = settledFrame(app.keyboards.firstMatch)
      let order = readingOrder(app)
      let place = app.buttons["picker-place"].frame
      XCTAssertEqual(order.filter(Self.choices.contains), Self.choices, look)
      editor(app).typeText("/")
      let list = app.descendants(matching: .any)["slash-completions"]
      XCTAssertTrue(list.appears(within: 10), look)
      checkListLeavesTheField(app, heading: "New thread", look)
      for id in Self.choices { XCTAssertFalse(app.buttons[id].exists, "\(look): \(id) steps aside") }
      XCTAssertEqual(app.keyboards.firstMatch.frame.minY, keyboard.minY, accuracy: 0.5, look)
      // A command's values are a list too.
      let last = slashRows(app).last?.label ?? ""
      editor(app).typeText("model")
      XCTAssertTrue(slashRow(app, last).disappears(within: 10), "\(look): narrowed")
      app.buttons["slash-choose"].tap()
      let codex = slashRow(app, "Codex \u{00B7} Default, Current")
      XCTAssertTrue(codex.appears(within: 10), "\(look): the values")
      checkListLeavesTheField(app, heading: "Choose runtime and model", "\(look)-values")
      // The runtime and the model have a line each, in the title's size.
      let astra = slashRow(app, "Codex \u{00B7} GPT-6.3-Astra")
      XCTAssertGreaterThan(astra.frame.height, oneName, "\(look): \(astra.frame)")
      for id in Self.choices { XCTAssertFalse(app.buttons[id].exists, "\(look): \(id), values") }
      // A message closes it: the choices are back where they were, in their order, and work.
      editor(app).typeText("a")
      XCTAssertTrue(list.disappears(within: 10), look)
      XCTAssertTrue(app.buttons["picker-permission"].appears(within: 10), "\(look): the choices are back")
      XCTAssertEqual(settledFrame(app.buttons["picker-place"]).minY, place.minY, accuracy: 0.5, look)
      XCTAssertEqual(readingOrder(app), order, look)
      XCTAssertEqual(app.keyboards.firstMatch.frame.minY, keyboard.minY, accuracy: 0.5, look)
      shot(app, "slash-field-\(look)-closed")
      // The cursor never left the field.
      editor(app).typeText("b")
      XCTAssertEqual(editor(app).value as? String, "ab", look)
      choose(app, "Read only", from: "picker-permission")
      expect(app, ["No folder", "Codex, Default", "Read only"], "\(look): a choice made after")
      XCTAssertTrue(app.keyboards.firstMatch.exists, look)
      app.terminate()
    }
  }

  /// A pick that failed says so in the footer: where there is no room for both, in place of what Return does.
  @MainActor func testAFailedPickIsReadable() {
    let gone = "that was removed on another device a while ago"
    for (look, size) in [
      ("default", nil), ("xxxl", Self.largestStandardText), ("ax1", Self.leastAccessibilityText),
      ("ax5", Self.largestText),
    ] as [(String, String?)] {
      let app = launch(
        "detail", size: size,
        extra: ["LAYOUT_WIDTH": "375", "LAYOUT_COMMANDS": "12", "LAYOUT_UPDATES_THREAD": gone])
      XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60), look)
      XCTAssertTrue(hittable(editor(app)), look)
      editor(app).tap()
      XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), look)
      _ = settledFrame(editor(app))
      editor(app).typeText("/")
      let list = app.descendants(matching: .any)["slash-completions"]
      XCTAssertTrue(list.appears(within: 10), look)
      editor(app).typeText("perm")
      app.buttons["slash-choose"].tap()
      // A tap, never an arrow key: that is a hardware keyboard's, and the one on screen goes away for it and
      // comes back under the next tap.
      let readOnly = app.buttons.matching(
        NSPredicate(format: "identifier == 'slash-row' AND label BEGINSWITH 'Read only'")
      ).firstMatch
      XCTAssertTrue(hittable(readOnly), look)
      readOnly.tap()
      let failure = list.staticTexts["Thread \(gone) does not exist."].firstMatch
      XCTAssertTrue(failure.appears(within: 10), "\(look): the failure")
      let card = settledFrame(list)
      shot(app, "slash-failure-\(look)")
      let words = app.descendants(matching: .any)["slash-context"].firstMatch.frame
      XCTAssertGreaterThan(words.width, card.width * 0.75, "\(look): \(words) in \(card)")
      XCTAssertGreaterThanOrEqual(words.minX, card.minX, look)
      XCTAssertLessThanOrEqual(words.maxX, card.maxX, look)
      XCTAssertGreaterThan(redFraction(cropped(app.screenshot(), to: words)), 0.02, "\(look): drawn")
      // What Return does gives way to them on the screen, and is still there for VoiceOver, after them.
      let footer = CGRect(x: card.minX + 1, y: words.minY, width: card.width - 2, height: words.height)
      XCTAssertEqual(
        foregroundFraction(cropped(app.screenshot(), to: footer)), 0, "\(look): only the failure")
      let spoken = list.descendants(matching: .any).allElementsBoundByIndex.map(\.label)
      let said = spoken.lastIndex(of: "Thread \(gone) does not exist.")
      let hint = spoken.lastIndex { $0.hasPrefix("Use Read only") }
      XCTAssertNotNil(hint, "\(look): \(spoken)")
      XCTAssertLessThan(said ?? .max, hint ?? 0, "\(look): \(spoken)")
      // The row that failed is still whole over it.
      XCTAssertLessThanOrEqual(readOnly.frame.maxY, words.minY, "\(look): \(readOnly.frame) over \(words)")
      XCTAssertGreaterThanOrEqual(readOnly.frame.minY, card.minY, look)
      XCTAssertGreaterThanOrEqual(card.minY, app.navigationBars.firstMatch.frame.maxY - 0.5, look)
      XCTAssertLessThanOrEqual(card.maxY, editor(app).frame.minY, look)
      app.terminate()
    }
  }

  // MARK: Putting a new thread's keyboard away

  /// The new-thread screen over two open tabs, the keyboard up.
  @MainActor private func newThreadOverTabs(
    size: String? = nil, extra: [String: String] = [:]
  ) -> XCUIApplication {
    let app = launch(
      "new-thread", size: size, extra: ["LAYOUT_TABS": "thread-1,thread-2"].merging(extra) { $1 })
    newThread(app)
    return app
  }

  @MainActor private func headline(_ app: XCUIApplication) -> CGRect {
    app.staticTexts["Let's get started"].frame
  }

  @MainActor private func point(_ app: XCUIApplication, _ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
  }

  /// The middle of the empty space, between the navigation bar, or a notice under it, and the headline.
  @MainActor private func emptySpace(_ app: XCUIApplication) -> XCUICoordinate {
    let notice = app.descendants(matching: .any)["host-notice"].firstMatch
    let top = notice.exists ? notice.frame.maxY : app.navigationBars.firstMatch.frame.maxY
    return point(app, app.frame.midX, (top + headline(app).minY) / 2)
  }

  @MainActor private func drag(_ from: XCUICoordinate, _ dx: CGFloat, _ dy: CGFloat) {
    from.press(
      forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: dx, dy: dy)), withVelocity: .slow,
      thenHoldForDuration: 0)
  }

  /// The keyboard has gone, and the open tabs are at rest under the row of choices.
  @MainActor private func expectKeyboardDown(_ app: XCUIApplication, _ step: String, line: UInt = #line) {
    XCTAssertTrue(app.keyboards.firstMatch.disappears(within: 10), "\(step): the keyboard goes", line: line)
    let strip = app.descendants(matching: .any)["tab-strip"].firstMatch
    XCTAssertTrue(strip.appears(within: 10), "\(step): the tabs show", line: line)
    let tabs = settledFrame(strip)
    let choices = app.buttons["picker-permission"].frame
    XCTAssertLessThanOrEqual(choices.maxY, tabs.minY, "\(step): under the choices", line: line)
    XCTAssertLessThanOrEqual(tabs.maxY, app.frame.maxY, step, line: line)
  }

  /// The keyboard is where it was a second later, too: one on its way out still exists for a moment.
  @MainActor private func expectKeyboardStays(
    _ app: XCUIApplication, at top: CGFloat, _ step: String, line: UInt = #line
  ) {
    pause(afterLookStartedAt: .now, atLeast: 1)
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.exists, "\(step): the keyboard stays", line: line)
    guard keyboard.exists else { return }
    XCTAssertEqual(keyboard.frame.minY, top, accuracy: 0.5, step, line: line)
    XCTAssertFalse(app.descendants(matching: .any)["tab-strip"].exists, step, line: line)
  }

  /// A tap on the field brings the keyboard back. On its middle by position: `tap()` on the element itself
  /// puts the cursor before the draft, where a finger there puts it after.
  @MainActor private func writeAgain(_ app: XCUIApplication, _ step: String = "", line: UInt = #line) {
    editor(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "A tap on the field \(step)", line: line)
    _ = settledFrame(editor(app))
  }

  /// A tap on the empty space or the headline puts the keyboard away and keeps the draft; the field brings it
  /// back, Send works without it, and a tab is one tap away.
  @MainActor func testATapPutsTheNewThreadsKeyboardAway() {
    for look in ["light", "dark"] {
      let app = newThreadOverTabs(extra: look == "dark" ? ["LAYOUT_DARK": "1"] : [:])
      editor(app).typeText("Hello")
      shot(app, "new-thread-keyboard-up-\(look)")
      emptySpace(app).tap()
      expectKeyboardDown(app, "The empty space")
      XCTAssertEqual(editor(app).value as? String, "Hello", "The draft stays")
      shot(app, "new-thread-keyboard-down-\(look)")
      writeAgain(app)
      editor(app).typeText("!")
      XCTAssertEqual(editor(app).value as? String, "Hello!", "The cursor is back after the draft")
      let words = headline(app)
      point(app, words.midX, words.midY).tap()
      expectKeyboardDown(app, "The headline")
      XCTAssertEqual(editor(app).value as? String, "Hello!")
      if look == "light" {
        app.buttons["tab-thread-1"].tap()
        XCTAssertTrue(
          app.navigationBars.staticTexts["Fix the login bug"].appears(within: 10), "One tap opens a tab")
      } else {
        app.buttons["send"].tap()
        XCTAssertTrue(
          app.descendants(matching: .any)["new-thread-status"].firstMatch.appears(within: 10), "Send works")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Send leaves the keyboard down")
      }
      app.terminate()
    }
  }

  /// A drag down from the empty space or the headline puts it away, a short one too. One up or sideways, or
  /// one that starts on the notice, the field or a choice, does not, and a swipe right is still Back.
  @MainActor func testADragDownPutsTheNewThreadsKeyboardAway() {
    // With a line at the top that this folder's Mac is offline.
    let app = newThreadOverTabs(extra: ["LAYOUT_NOTICE": "host-offline"])
    defer { app.terminate() }
    chooseEnvironment(app)
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The sheet gives the keyboard back")
    let notice = app.descendants(matching: .any)["host-notice"].firstMatch
    XCTAssertTrue(notice.appears(within: 10))
    _ = settledFrame(editor(app))
    editor(app).typeText("Hello")
    let top = settledFrame(app.keyboards.firstMatch).minY
    let line = point(app, notice.frame.midX, notice.frame.midY)
    line.tap()
    expectKeyboardStays(app, at: top, "A tap on the notice")
    drag(line, 0, 60)
    expectKeyboardStays(app, at: top, "Down from the notice")
    var words = headline(app)
    let onHeadline = point(app, words.midX, words.midY)
    drag(emptySpace(app), -150, 10)
    expectKeyboardStays(app, at: top, "Sideways")
    drag(onHeadline, -150, 10)
    expectKeyboardStays(app, at: top, "Sideways on the headline")
    drag(onHeadline, 0, -120)
    expectKeyboardStays(app, at: top, "Up")
    drag(editor(app).coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)), 0, 60)
    expectKeyboardStays(app, at: top, "From the field")
    let permission = app.buttons["picker-permission"].frame
    drag(point(app, permission.midX, permission.midY), 0, 60)
    let open = item(app, "Read only")
    if open.exists {
      open.tap()
      XCTAssertTrue(open.disappears(within: 10))
    }
    expectKeyboardStays(app, at: top, "From a choice")
    drag(onHeadline, 0, 40)
    expectKeyboardDown(app, "Down from the headline")
    XCTAssertEqual(editor(app).value as? String, "Hello", "The draft stays")
    writeAgain(app)
    drag(emptySpace(app), 10, 150)
    expectKeyboardDown(app, "Down from the empty space")
    writeAgain(app)
    words = headline(app)
    swipeBack(app, fromX: app.frame.width * 0.15, y: words.midY)
    XCTAssertTrue(app.buttons["new-thread-dock"].appears(within: 10), "A swipe right goes back")
  }

  /// A menu in the row, taken from or left by a tap beside it, leaves the keyboard as it was, up or down. So
  /// does the "Start in" sheet.
  @MainActor func testAMenuLeavesTheNewThreadsKeyboardAsItWas() {
    let app = newThreadOverTabs()
    defer { app.terminate() }
    let top = settledFrame(app.keyboards.firstMatch).minY
    /// Opens the permission's menu and taps beside it, on the empty space.
    func leaveMenu(_ step: String) {
      XCTAssertTrue(hittable(app.buttons["picker-permission"]), step)
      app.buttons["picker-permission"].tap()
      let option = item(app, "Full access")
      XCTAssertTrue(hittable(option), step)
      point(app, 40, app.navigationBars.firstMatch.frame.maxY + 40).tap()
      XCTAssertTrue(option.disappears(within: 10), step)
    }
    choose(app, "Read only", from: "picker-permission")
    expect(app, ["No folder", "Codex, Default", "Read only"], "A choice with the keyboard up")
    expectKeyboardStays(app, at: top, "A choice")
    leaveMenu("A menu left, the keyboard up")
    expectKeyboardStays(app, at: top, "A menu left")
    emptySpace(app).tap()
    expectKeyboardDown(app, "The empty space")
    choose(app, "Full access", from: "picker-permission")
    expect(app, ["No folder", "Codex, Default", "Full access"], "A choice with the keyboard down")
    leaveMenu("A menu left, the keyboard down")
    pause(afterLookStartedAt: .now, atLeast: 1)
    expectKeyboardDown(app, "The keyboard stays down")
    chooseEnvironment(app)
    pause(afterLookStartedAt: .now, atLeast: 1)
    expectKeyboardDown(app, "The sheet leaves the keyboard down")
  }

  /// The `/` list keeps its own scrolling and taps. A tap beside it puts the keyboard away and leaves the list,
  /// as in a thread, with the choices under the field at every text size.
  @MainActor func testTheSlashListKeepsItsTouchesFromTheKeyboard() {
    for (look, size) in [("default", nil), ("ax5", Self.largestText)] as [(String, String?)] {
      let app = newThreadOverTabs(size: size, extra: ["LAYOUT_COMMANDS": "12"])
      let top = settledFrame(app.keyboards.firstMatch).minY
      editor(app).typeText("/")
      let list = app.descendants(matching: .any)["slash-completions"]
      XCTAssertTrue(list.appears(within: 10), look)
      let card = settledFrame(list)
      let bar = app.navigationBars.firstMatch.frame.maxY
      let first = slashRows(app).first?.frame.minY ?? .nan
      let inside = point(app, card.midX, (max(card.minY, bar) + card.maxY) / 2)
      drag(inside, 0, -80)
      XCTAssertLessThan(slashRows(app).first?.frame.minY ?? .nan, first - 20, "\(look): the list scrolls")
      expectKeyboardStays(app, at: top, "\(look): the list scrolled up")
      drag(inside, 0, 120)
      expectKeyboardStays(app, at: top, "\(look): the list scrolled down")
      // The footer's words take a tap and do nothing with it.
      app.descendants(matching: .any)["slash-context"].firstMatch.tap()
      expectKeyboardStays(app, at: top, "\(look): the footer")
      point(app, 6, card.midY).tap()
      expectKeyboardDown(app, "\(look): beside the list")
      XCTAssertTrue(list.exists, "\(look): the list stays, as in a thread")
      for id in Self.choices { XCTAssertTrue(hittable(app.buttons[id]), "\(look): \(id)") }
      XCTAssertLessThanOrEqual(settledFrame(list).maxY, editor(app).frame.minY, look)
      shot(app, "slash-keyboard-down-\(look)")
      choose(app, "Read only", from: "picker-permission")
      expect(app, ["No folder", "Codex, Default", "Read only"], "\(look): a choice under the list")
      XCTAssertFalse(app.keyboards.firstMatch.exists, look)
      writeAgain(app, look)
      XCTAssertTrue(list.exists, look)
      editor(app).typeText("p")
      XCTAssertEqual(editor(app).value as? String, "/p", look)
      app.terminate()
    }
  }

  /// VoiceOver has its own way: an action on the field, there only while the field has the cursor.
  @MainActor func testVoiceOverCanHideTheNewThreadsKeyboard() {
    let app = newThreadOverTabs()
    defer { app.terminate() }
    func actions() -> String {
      notify_post("com.cacheplane.b4app.layout.read-field-actions")
      pause(afterLookStartedAt: .now, atLeast: 1)
      return app.descendants(matching: .any)["fixture.field-actions"].firstMatch.label
    }
    XCTAssertTrue(actions().contains("Hide keyboard"), actions())
    notify_post("com.cacheplane.b4app.layout.run-hide-keyboard")
    expectKeyboardDown(app, "The action")
    XCTAssertFalse(actions().contains("Hide keyboard"), actions())
    writeAgain(app)
    XCTAssertTrue(actions().contains("Hide keyboard"), actions())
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
