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
    app.launchEnvironment["LAYOUT_CARD_MOTION"] = "0"
    if let answer { app.launchEnvironment["LAYOUT_ANSWER"] = answer }
    if let briefDelay { app.launchEnvironment["LAYOUT_BRIEF_DELAY"] = "\(briefDelay)" }
    if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
    app.launchQuietly()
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

  /// Closes the menu by a touch outside it.
  @MainActor private func closeMenu(_ app: XCUIApplication) {
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
    XCTAssertTrue(app.buttons["Rename…"].disappears(within: 10), "The menu stays")
  }

  /// Hides the approval's card from its own menu, once it says what is asked.
  @MainActor private func hideCard(_ app: XCUIApplication, asking command: String = command) {
    wait("The card does not say what is asked") { card(app).label.contains(command) }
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
    closeMenu(app)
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

  /// An open preview's thread is read again as it moves; a closed one's is not.
  @MainActor func testClosingTheMenuEndsItsReads() {
    let app = launch()
    hold(app, Self.finished)
    let open = Int(mark(app, "brief-reads")) ?? 0
    post("touch-finished")
    wait("An open preview's thread is not read again") { Int(mark(app, "brief-reads")) ?? 0 > open }
    closeMenu(app)
    // The read from the touch keeps its thread for two seconds.
    Thread.sleep(forTimeInterval: 3)
    let closed = mark(app, "brief-reads")
    post("touch-finished")
    Thread.sleep(forTimeInterval: 2)
    XCTAssertEqual(mark(app, "brief-reads"), closed, "A closed preview's thread is read")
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

  /// The thread asks for another command, or gives the same request another reason. The first could not be
  /// answered anyway, its request being resolved; the second could, but for what the menu was drawn for.
  @MainActor func testAMenuOpenWhenItsRequestChangesAnswersNothing() {
    for (change, asks) in [("replace-ask", "rm -r build"), ("grow-ask", "now that a session is kept")] {
      let app = launch()
      hideCard(app)
      hold(app)
      post(change)
      wait("The next ask is not shown") { card(app).exists && card(app).label.contains(asks) }
      Thread.sleep(forTimeInterval: 1.5)
      shot(app, change)
      item(app, "Allow once").tap()
      XCTAssertTrue(app.buttons["Rename…"].disappears(within: 10), "The answer was not pressed")
      Thread.sleep(forTimeInterval: 1.5)
      XCTAssertEqual(mark(app, "answers"), "0", change)
      XCTAssertTrue(card(app).label.contains(asks), change)
      XCTAssertFalse(card(app).label.contains(Self.waiting), change)
    }
  }

  /// The row stays while its thread is renamed, and leaves for a card and comes back while it asks for
  /// another command. Either way a new hold starts afresh, and its answer is sent.
  @MainActor func testASecondHoldSaysAndAnswersWhatIsAskedNow() {
    let app = launch(answer: "refuse")
    hideCard(app)
    hold(app)
    XCTAssertTrue(line(app, Self.command).exists)
    closeMenu(app)
    let renamed = "Fix the login bug that signs everybody out"
    post("rename")
    XCTAssertTrue(row(app, renamed).appears(within: 10), "The row is not renamed")
    hold(app)
    shot(app, "second-hold-renamed")
    XCTAssertTrue(line(app, renamed).exists, "The preview kept its last words")
    item(app, "Deny").tap()
    wait("The renamed row's answer was not sent") { mark(app, "answers") == "1" }
    XCTAssertEqual(mark(app, "answered"), "state-approval-thread-1")
    wait("The refusal is not said") { card(app).exists && card(app).label.contains("is not running") }

    post("replace-ask")
    hideCard(app, asking: "rm -r build")
    hold(app)
    shot(app, "second-hold-asks")
    XCTAssertTrue(line(app, "rm -r build").exists, "The preview does not say the new command")
    XCTAssertFalse(line(app, Self.command).exists, "The preview says the old command")
    item(app, "Allow once").tap()
    wait("No answer was sent") { mark(app, "answers") == "2" }
    XCTAssertEqual(mark(app, "answered"), "state-approval-thread-1-next")
  }

  /// An answer pressed while the list holds its cards', another card having just come. A touch waits until
  /// the app is still, so the finger is on Deny before the card comes, and lifts within the second. When it
  /// lifts is a loaded Mac's to say, but the harness writes it down, as it does when the new card was drawn:
  /// only a try that shows it soon after that is judged, and each one after it is timed by the last. When the
  /// row's own card came back says nothing of it: a press just before the new card is sent, and drawn after.
  @MainActor func testAnAnswerPressedAsTheListChangesIsNotSent() throws {
    var late: [String] = []
    var wait = 1.3
    for _ in 0..<5 {
      let app = launch()
      hideCard(app)
      hold(app)
      let deny = item(app, "Deny")
      let began = ProcessInfo.processInfo.systemUptime
      DispatchQueue.global().asyncAfter(deadline: .now() + wait) {
        notify_post("com.cacheplane.b4app.layout.raise-approval")
      }
      deny.press(forDuration: 1.5)
      var cameAt: Double?
      var liftedAt: Double?
      self.wait("A card did not come") {
        cameAt = drawn("thread-5", in: mark(app, "card-button-log"), after: began)
        liftedAt = Double(mark(app, "touch-lifted")).map { $0 / 1000 }.flatMap { $0 > began ? $0 : nil }
        return cameAt != nil && liftedAt != nil
      }
      guard let came = cameAt, let lifted = liftedAt else { return }
      // The hold began a little before the card was drawn, and the press is judged a little after the finger
      // lifts, so the end of the second is not used.
      guard came < lifted, lifted < came + 0.6 else {
        late.append("\(lifted - came)")
        wait = max(wait + lifted - came - 0.3, 0)
        continue
      }
      XCTAssertEqual(mark(app, "answers"), "0", "Pressed \(lifted - came) s after the card came")
      XCTAssertTrue(card(app).appears(within: 10), "The card did not come back")
      XCTAssertFalse(card(app).label.contains(Self.waiting))
      return
    }
    throw XCTSkip("No finger lifted soon after the new card was drawn: \(late)")
  }

  /// When a button of the thread's card was first drawn after a time, both on this Mac's clock.
  private func drawn(_ threadId: String, in log: String, after time: Double) -> Double? {
    for line in log.split(separator: "\n") {
      let words = line.split(separator: " ")
      guard words.count > 2, words[1] == threadId, let at = Double(words[0]) else { continue }
      if at / 1000 > time { return at / 1000 }
    }
    return nil
  }

  /// A notification's thread opens over the list while the menu is open.
  @MainActor func testAnAnswerPressedUnderAThreadIsNotSent() {
    let app = launch()
    hideCard(app)
    hold(app)
    post("open-finished")
    Thread.sleep(forTimeInterval: 2.5)
    shot(app, "covered-menu")
    XCTAssertTrue(item(app, "Deny").exists, "The menu closed")
    item(app, "Deny").tap()
    Thread.sleep(forTimeInterval: 1.5)
    shot(app, "covered-pressed")
    XCTAssertEqual(mark(app, "answers"), "0")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(card(app).appears(within: 20), "The card did not come back")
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
    for _ in 0..<8 {
      if row(app).exists, row(app).frame.maxY <= dock - 20 { break }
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
