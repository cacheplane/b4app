import XCTest
import notify

/// Holding a row of the iPhone's thread list, on the fixture's "states" screen: its preview, its menu, and a
/// hidden card's answers there, which the fake Mac takes as `LAYOUT_ANSWER` says.
final class RowPreviewLayoutTests: XCTestCase {
  private static let approve = "Fix the login bug"
  private static let finished = "Tidy the settings page"
  private static let reply = "The settings are in three groups now, and the old page is gone."
  private static let command = "swift test --filter LoginTests"
  private static let waiting = "Waiting for your Mac…"

  // MARK: Reading the app

  @MainActor private func launch(
    answer: String? = nil, briefDelay: Double? = nil, textSize: String? = nil
  ) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": "states", "LAYOUT_NOTICE": "healthy"]
    if let answer { app.launchEnvironment["LAYOUT_ANSWER"] = answer }
    if let briefDelay { app.launchEnvironment["LAYOUT_BRIEF_DELAY"] = "\(briefDelay)" }
    if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
    app.launch()
    XCTAssertTrue(card(app).appears(within: 60), "The approval's card is not shown")
    return app
  }

  @MainActor private func named(
    _ app: XCUIApplication, _ identifier: String, _ title: String
  ) -> XCUIElement {
    app.buttons.matching(identifier: identifier)
      .matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
  }

  @MainActor private func card(_ app: XCUIApplication) -> XCUIElement {
    named(app, "thread-card", Self.approve)
  }

  @MainActor private func row(_ app: XCUIApplication, _ title: String = approve) -> XCUIElement {
    named(app, "thread-row", title)
  }

  /// The preview, as the system lists it: one element of its own name, over a plain one for each line.
  @MainActor private func preview(_ app: XCUIApplication) -> XCUIElement {
    app.otherElements.matching(NSPredicate(format: "label == 'Preview'")).firstMatch
  }

  @MainActor private func line(_ app: XCUIApplication, _ start: String) -> XCUIElement {
    preview(app).descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", start))
      .firstMatch
  }

  /// An item of the open menu, never the button of a card behind it.
  @MainActor private func item(_ app: XCUIApplication, _ title: String) -> XCUIElement {
    app.collectionViews.containing(NSPredicate(format: "label == 'Rename…'")).buttons
      .matching(NSPredicate(format: "label == %@", title)).firstMatch
  }

  @MainActor private func mark(_ app: XCUIApplication, _ name: String) -> String {
    app.descendants(matching: .any)["fixture.\(name)"].firstMatch.value as? String ?? ""
  }

  /// Waits, looking as `appears` does, until `condition` holds.
  @MainActor private func wait(
    within timeout: TimeInterval = 20, _ what: String, file: StaticString = #filePath, line: UInt = #line,
    until condition: () -> Bool
  ) {
    let deadline = Date.now.addingTimeInterval(timeout)
    repeat {
      let began = Date.now
      if condition() { return }
      pause(afterLookStartedAt: began, atLeast: 0.1)
    } while Date.now < deadline
    XCTAssertTrue(condition(), what, file: file, line: line)
  }

  @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
    // The screen's, always upright: the app's own is cut when only its scene has turned.
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor private func post(_ name: String) {
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.\(name)"), 0)
  }

  /// Holds the row until its menu shows, once nothing has moved for longer than a change holds the answers.
  @MainActor private func hold(_ app: XCUIApplication, _ title: String = approve) {
    Thread.sleep(forTimeInterval: 1.5)
    row(app, title).press(forDuration: 1)
    XCTAssertTrue(app.buttons["Rename…"].appears(within: 10), "Holding a row shows its menu")
    Thread.sleep(forTimeInterval: 0.5)
  }

  /// Hides the approval's card from its own menu, once it says what is asked.
  @MainActor private func hideCard(_ app: XCUIApplication) {
    wait("The card does not say what is asked") { card(app).label.contains(Self.command) }
    // Near its top: at the largest text its middle is under the field.
    card(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).press(forDuration: 1)
    let hide = app.buttons["Hide card"]
    XCTAssertTrue(hide.appears(within: 10))
    hide.tap()
    XCTAssertTrue(card(app).disappears(within: 10), "The card stays")
  }

  // MARK: At rest

  @MainActor func testHoldingARowShowsWhatItsThreadSaid() {
    let app = launch()
    hold(app, Self.finished)
    shot(app, "reply")
    let reply = line(app, Self.reply)
    XCTAssertTrue(reply.appears(within: 10), "The preview does not say the reply")
    XCTAssertTrue(line(app, "Replied ").exists)
    XCTAssertLessThan(line(app, Self.finished).frame.maxY, reply.frame.minY + 1)
    XCTAssertLessThan(reply.frame.maxY, app.buttons["Rename…"].frame.minY)
    XCTAssertFalse(item(app, "Allow once").exists || app.buttons["Hide card"].exists)
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
    XCTAssertTrue(app.buttons["Rename…"].disappears(within: 10), "The menu stays")
    XCTAssertFalse(app.navigationBars.staticTexts[Self.finished].exists, "Closing the menu opened the thread")
    row(app, Self.finished).tap()
    XCTAssertTrue(app.navigationBars.staticTexts[Self.finished].appears(within: 30), "A tap opens the thread")
  }

  @MainActor func testLateDetailsMoveNothing() {
    let app = launch(briefDelay: 5)
    // The cards' own reads are as late, and move the rows.
    wait("The card does not say what is asked") { card(app).label.contains(Self.command) }
    hold(app, Self.finished)
    XCTAssertFalse(line(app, Self.reply).exists, "The reply was not late")
    let before = app.buttons["Rename…"].frame
    shot(app, "late-before")
    XCTAssertTrue(line(app, Self.reply).appears(within: 10), "The reply never came")
    Thread.sleep(forTimeInterval: 0.5)
    shot(app, "late-after")
    let after = app.buttons["Rename…"].frame
    XCTAssertEqual(before.minY, after.minY, accuracy: 0.5)
    XCTAssertEqual(before.minX, after.minX, accuracy: 0.5)
    XCTAssertEqual(before.height, after.height, accuracy: 0.5)
  }

  // MARK: A hidden card

  @MainActor func testAHiddenCardsMenuAnswersAndTheCardComesBack() {
    let app = launch(answer: "accept-on-signal")
    hideCard(app)
    hold(app)
    shot(app, "asks")
    let command = line(app, Self.command)
    XCTAssertTrue(command.exists, "The preview does not say the command")
    let items = [command] + ["Allow once", "Deny", "Rename…"].map { item(app, $0) }
    for (upper, lower) in zip(items, items.dropFirst()) {
      XCTAssertTrue(lower.exists)
      XCTAssertLessThan(upper.frame.midY, lower.frame.midY, "\(upper.label) is over \(lower.label)")
    }
    item(app, "Allow once").tap()
    wait("The card did not come back to say it waits") {
      card(app).exists && card(app).label.contains(Self.waiting)
    }
    shot(app, "answered")
    post("sync-answer")
    XCTAssertTrue(card(app).disappears(within: 20), "The answered card leaves")
    XCTAssertEqual(mark(app, "answers"), "1")
    XCTAssertFalse(app.navigationBars.staticTexts[Self.approve].exists, "The thread was opened")
  }

  @MainActor func testARefusalFromTheMenuShowsOnTheCard() {
    let app = launch(answer: "refuse")
    hideCard(app)
    hold(app)
    item(app, "Deny").tap()
    wait("The refusal is not said") {
      card(app).exists && card(app).label.contains("The agent is not running.")
    }
    wait("The answers did not come back") {
      let marks = app.descendants(matching: .any).matching(identifier: "fixture.card-button")
        .matching(NSPredicate(format: "label ENDSWITH %@ AND value == 'enabled'", ", " + Self.approve))
      return marks.count == 2
    }
    shot(app, "refused")
    XCTAssertEqual(mark(app, "answers"), "1")
  }

  @MainActor func testAMenuOpenWhenItsRequestChangesAnswersNothing() {
    let app = launch()
    hideCard(app)
    hold(app)
    post("replace-ask")
    Thread.sleep(forTimeInterval: 2.5)
    shot(app, "replaced")
    XCTAssertTrue(item(app, "Allow once").exists, "The menu closed")
    item(app, "Allow once").tap()
    wait("The next ask is not shown") { card(app).exists && card(app).label.contains("rm -r build") }
    Thread.sleep(forTimeInterval: 1.5)
    shot(app, "replaced-after")
    XCTAssertEqual(mark(app, "answers"), "0")
    XCTAssertFalse(card(app).label.contains(Self.waiting))
  }

  @MainActor func testAHiddenCardsRowHasItsAnswersAsActions() {
    let app = launch()
    hideCard(app)
    XCTAssertTrue(row(app).label.contains(Self.command), row(app).label)
    let actions = app.descendants(matching: .any)["fixture.field-actions"].firstMatch
    post("read-row-actions")
    XCTAssertTrue(actions.appears(within: 10))
    XCTAssertTrue(actions.label.hasPrefix("1: Allow once, Deny, Rename…"), actions.label)
  }

  // MARK: Whole

  /// A hidden card's menu offers Allow once for the command its preview draws, so none of it may be cut. The
  /// system gives a preview on a phone held sideways about three quarters of what it asks for.
  @MainActor func testThePreviewIsWholeWhenItIsLarge() {
    var app = launch()
    hideCard(app)
    post("sideways")
    let window = app.windows.firstMatch
    wait("The phone did not turn") { window.frame.width > window.frame.height }
    hold(app)
    shot(app, "sideways")
    assertWhole(app, sideways: true)
    XCTAssertTrue(item(app, "Allow once").isEnabled)

    app = launch(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
    hideCard(app)
    let dock = app.buttons["new-thread-dock"].frame.minY
    for _ in 0..<8 where !row(app).exists || row(app).frame.maxY > dock - 20 {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
      start.press(
        forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -200)), withVelocity: .slow,
        thenHoldForDuration: 0.3)
    }
    hold(app)
    shot(app, "largest")
    assertWhole(app, sideways: false)
    // The command does not fit the chip at this size, so it cannot be allowed from here.
    XCTAssertTrue(item(app, "Deny").exists)
    XCTAssertFalse(item(app, "Allow once").exists)
  }

  /// The preview is drawn to its own sides, on the screen's own picture, and its lines are inside them.
  @MainActor private func assertWhole(_ app: XCUIApplication, sideways: Bool) {
    let frame = preview(app).frame
    let window = app.windows.firstMatch.frame
    XCTAssertTrue(window.contains(frame), "\(frame) in \(window)")
    // The picture is always upright, with the app's own top at its right when it is on its side.
    let upright =
      sideways
      ? CGRect(x: window.height - frame.maxY, y: frame.minX, width: frame.height, height: frame.width)
      : frame
    let drawn = drawnCard(XCUIScreen.main.screenshot(), in: upright.insetBy(dx: -8, dy: -8))
    for (side, own) in [
      (drawn.minX, upright.minX), (drawn.maxX, upright.maxX), (drawn.minY, upright.minY),
      (drawn.maxY, upright.maxY),
    ] { XCTAssertEqual(side, own, accuracy: 2, "Drawn in \(drawn), laid out in \(upright)") }
    for start in ["Waiting ", Self.approve, "Run the login tests.", Self.command, "/Users/", "Layout "] {
      let line = line(app, start)
      XCTAssertTrue(line.exists, "No line says \(start)")
      XCTAssertTrue(frame.insetBy(dx: 4, dy: 4).contains(line.frame), "\(start): \(line.frame) in \(frame)")
    }
  }
}
