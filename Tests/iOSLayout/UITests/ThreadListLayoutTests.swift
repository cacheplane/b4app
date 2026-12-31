import XCTest
import notify

/// The iPhone's thread list: the three counts, a card for each thread that needs the owner, then a plain
/// row for every other thread, on the fixture's "states" screen (one thread in each state).
final class ThreadListLayoutTests: XCTestCase {
  private static let approve = "Fix the login bug"
  private static let ask = "Plan the schema migration"
  private static let ordinaryFailedHeight: CGFloat = 126
  private static let failed = "Restore the backup job"
  private static let finished = "Tidy the settings page"
  private static let working = "Draft the release notes"
  private static let quiet = "Audit the notification flow"

  @MainActor private func launch(
    screen: String = "states", byEnvironment: Bool = false, textSize: String? = nil,
    reduceMotion: Bool = false
  ) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": screen, "LAYOUT_NOTICE": "healthy"]
    app.launchEnvironment["LAYOUT_CARD_MOTION"] = "0"
    if byEnvironment { app.launchEnvironment["LAYOUT_ARRANGEMENT"] = "byEnvironment" }
    if reduceMotion { app.launchEnvironment["LAYOUT_REDUCE_MOTION"] = "1" }
    if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
    app.launchQuietly()
    XCTAssertTrue(tile(app, "needYou").appears(within: 60), "The counts are not shown")
    if screen == "states" {
      XCTAssertTrue(card(app, Self.approve).appears(within: 30), "The approval's card is not shown")
      waitForFullCards(app)
    }
    return app
  }

  /// Waits until the cards say what is asked and their answers can be pressed, which they cannot while a
  /// card still grows: until then the rows move, and a press meant for one lands on another.
  @MainActor private func waitForFullCards(_ app: XCUIApplication) {
    let log = app.descendants(matching: .any)["fixture.card-button-log"].firstMatch
    var states: [Substring: Substring] = [:]
    let deadline = Date.now.addingTimeInterval(30)
    repeat {
      let began = Date.now
      for line in (log.value as? String ?? "").split(separator: "\n") {
        // The time, the thread, the state, then the button's title.
        let parts = line.split(separator: " ", maxSplits: 3)
        if parts.count == 4 { states[parts[1] + " " + parts[3]] = parts[2] }
      }
      // The largest text has Review in place of Allow once.
      if states["thread-1 Deny"] == "enabled", !states.values.contains("disabled") { return }
      pause(afterLookStartedAt: began, atLeast: 0.1)
    } while Date.now < deadline
    XCTFail("The cards did not come to rest: \(states)")
  }

  /// A count, which XCTest calls a toggle and not a button.
  @MainActor private func tile(_ app: XCUIApplication, _ name: String) -> XCUIElement {
    app.descendants(matching: .any)["sidebar-tile-\(name)"].firstMatch
  }

  @MainActor private func all(_ app: XCUIApplication, _ identifier: String) -> [XCUIElement] {
    app.buttons.matching(identifier: identifier).allElementsBoundByIndex
  }

  @MainActor private func named(
    _ app: XCUIApplication, _ identifier: String, _ title: String
  ) -> XCUIElement {
    app.buttons.matching(identifier: identifier)
      .matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
  }

  @MainActor private func card(_ app: XCUIApplication, _ title: String) -> XCUIElement {
    named(app, "thread-card", title)
  }

  @MainActor private func row(_ app: XCUIApplication, _ title: String) -> XCUIElement {
    named(app, "thread-row", title)
  }

  /// One accessibility walk for the cards and rows in one screenshot. A drag or a
  /// tap invalidates these frames. Keep using live elements for gestures and waits.
  @MainActor private struct ListItems {
    var cards: [XCUIElementSnapshot] = []
    var rows: [XCUIElementSnapshot] = []

    init(_ app: XCUIApplication) throws {
      collect(try app.snapshot())
    }

    private mutating func collect(_ item: XCUIElementSnapshot) {
      if item.elementType == .button {
        if item.identifier == "thread-card" { cards.append(item) }
        if item.identifier == "thread-row" { rows.append(item) }
      }
      for child in item.children { collect(child) }
    }

    func card(_ title: String) -> CGRect? { cards.first { $0.label.contains(title) }?.frame }
    func row(_ title: String) -> CGRect? { rows.first { $0.label.contains(title) }?.frame }
  }

  @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
    attach(app.screenshot(), name)
  }

  @MainActor private func attach(_ screen: XCUIScreenshot, _ name: String) {
    let attachment = XCTAttachment(screenshot: screen)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor private func back(_ app: XCUIApplication) {
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(tile(app, "needYou").appears(within: 30), "Back returns to the list")
  }

  /// The states launch has already waited for growth and the answer hold to finish.
  @MainActor private func waitForWhatIsAsked(_ app: XCUIApplication) {
    XCTAssertTrue(
      card(app, "Run the login tests.").appears(within: 30), "The approval's card does not say what it asks")
  }

  /// Whether a count's filter is on, which a toggle speaks as its value.
  @MainActor private func isOn(_ tile: XCUIElement) -> Bool { tile.value as? String == "1" }

  /// Taps `element`, which opens the thread called `title`, and waits until it has slid over the list,
  /// which is then no longer on the screen: before that a tap on Back never reaches the app.
  @MainActor private func open(_ app: XCUIApplication, _ element: XCUIElement, _ title: String) {
    element.tap()
    XCTAssertTrue(app.navigationBars.staticTexts[title].appears(within: 30), "\(title) did not open")
    XCTAssertTrue(tile(app, "needYou").disappears(within: 30), "\(title) did not cover the list")
  }

  /// Drags `card` to the left, from near its right side.
  @MainActor private func drag(_ card: XCUIElement, to x: CGFloat, _ velocity: XCUIGestureVelocity) {
    card.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.3)).press(
      forDuration: 0.05, thenDragTo: card.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.3)),
      withVelocity: velocity, thenHoldForDuration: 0.1)
  }

  /// The approval's card was hidden: its thread is a row, and still counts as needing the owner.
  @MainActor private func assertHidden(_ app: XCUIApplication) {
    XCTAssertTrue(row(app, Self.approve).appears(within: 10), "A hidden card's thread is a row")
    XCTAssertTrue(card(app, Self.approve).disappears(within: 10), "The card went")
    XCTAssertEqual(all(app, "thread-card").count, 2, "Only that card went")
    XCTAssertEqual(tile(app, "needYou").label, "Need you, 3", "Hiding answers nothing")
    // Once the list is still, its items are in order. A `List`'s rows never overlap, so this says nothing
    // of what is drawn.
    Thread.sleep(forTimeInterval: 1)
    shot(app, "card-hidden")
    guard let list = try? ListItems(app) else { return XCTFail("Could not read the list") }
    let items = [
      list.card(Self.ask), list.card(Self.failed), list.row(Self.approve), list.row(Self.finished),
      list.row(Self.working), list.row(Self.quiet),
    ].compactMap { $0 }
    XCTAssertEqual(items.count, 6, "Expected both cards and all four rows after hiding")
    for (upper, lower) in zip(items, items.dropFirst()) {
      XCTAssertGreaterThanOrEqual(lower.minY, upper.maxY - 0.5, "Out of order: \(lower) is above \(upper)")
    }
  }

  @MainActor func testNoTitleIsDrawn() {
    // Long enough to scroll its counts and first rows away under the bar.
    let app = launch(screen: "scrolling")
    let heading = app.navigationBars.descendants(matching: .any)
      .matching(NSPredicate(format: "label == 'Threads'")).firstMatch
    XCTAssertTrue(heading.exists, "The screen keeps its name for VoiceOver")
    let bar = app.navigationBars.firstMatch.frame
    let leading = app.buttons["profile-button"].frame.maxX + 4
    let trailing = app.buttons["sidebar-more"].frame.minX - 12
    let between = CGRect(x: leading, y: bar.minY, width: trailing - leading, height: bar.height)
    XCTAssertGreaterThan(between.width, 100)
    // Rows show through the bar once they are under it. This screen's names end left of the middle and
    // their times start past the buttons, so between them only a title could be drawn.
    let clear = CGRect(x: bar.midX - 12, y: bar.minY, width: trailing - bar.midX + 12, height: bar.height)
    func drawn(_ name: String, _ crop: String, in part: CGRect) -> Double {
      let screen = app.screenshot()
      attach(screen, name)
      let part = cropped(screen, to: part)
      let attachment = XCTAttachment(image: part)
      attachment.name = "bar-\(crop)"
      attachment.lifetime = .keepAlways
      add(attachment)
      return foregroundFraction(part)
    }
    XCTAssertLessThan(drawn("no-title", "at-rest", in: between), 0.001)
    let counts = tile(app, "needYou")
    app.swipeUp()
    XCTAssertTrue(!counts.exists || counts.frame.maxY <= bar.maxY, "The counts are still under the bar")
    XCTAssertLessThan(drawn("no-title-scrolled", "scrolled", in: clear), 0.001)
  }

  @MainActor func testTheListLinesUp() throws {
    let app = launch()
    waitForWhatIsAsked(app)
    let width = app.frame.width
    let tiles = ["needYou", "working", "finished"].map { tile(app, $0).frame }
    XCTAssertEqual(
      tiles[0].minY - app.navigationBars.firstMatch.frame.maxY, 8, accuracy: 0.5,
      "The counts start right under the bar")
    XCTAssertEqual(tiles[0].minX, 16, accuracy: 0.5)
    XCTAssertEqual(tiles[2].maxX, width - 16, accuracy: 0.5)
    XCTAssertEqual(tiles[1].minX - tiles[0].maxX, 8, accuracy: 0.5)
    XCTAssertEqual(tiles[2].minX - tiles[1].maxX, 8, accuracy: 0.5)
    XCTAssertEqual(tiles[0].width, tiles[1].width, accuracy: 0.5)
    XCTAssertEqual(tiles[1].width, tiles[2].width, accuracy: 0.5)
    let screen = app.screenshot()
    attach(screen, "states")
    let list = try ListItems(app)
    let usual = drawnCard(screen, in: try XCTUnwrap(list.card(Self.failed)), lit: true)
    XCTAssertEqual(usual.height, Self.ordinaryFailedHeight, accuracy: 0.5)
    let cards = list.cards.map { drawnCard(screen, in: $0.frame, lit: true) }
    XCTAssertEqual(cards.count, 3)
    for card in cards {
      XCTAssertEqual(card.minX, 16, accuracy: 0.5)
      XCTAssertEqual(card.maxX, width - 16, accuracy: 0.5)
    }
    XCTAssertEqual(cards[0].minY - tiles[0].maxY, 14, accuracy: 0.5, "The first card is under the counts")
    XCTAssertEqual(cards[1].minY - cards[0].maxY, 10, accuracy: 0.5)
    XCTAssertEqual(cards[2].minY - cards[1].maxY, 10, accuracy: 0.5)
    let first = try XCTUnwrap(list.row(Self.finished))
    XCTAssertEqual(first.minY - cards[2].maxY, 16, accuracy: 0.5, "The rows start a section under the cards")
    XCTAssertEqual(first.height, 44, accuracy: 0.5)
  }

  /// A row opens its thread from anywhere on its 44 pt line, the whole width of the list, and not only
  /// from its words.
  @MainActor func testARowOpensFromItsEdges() {
    let app = launch()
    waitForWhatIsAsked(app)
    let width = app.frame.width
    for (x, fromTop) in [(CGFloat(6), CGFloat(5)), (width - 6, 39)] {
      // The last row over the "New thread" field; it is working, so opening it leaves it in its place.
      let row = row(app, Self.working)
      XCTAssertTrue(row.appears(within: 10))
      app.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: x, dy: row.frame.minY + fromTop)).tap()
      XCTAssertTrue(
        app.navigationBars.staticTexts[Self.working].appears(within: 30),
        "A tap at \(x), \(fromTop) did nothing")
      back(app)
    }
  }

  @MainActor func testCardsAreTheThreadsThatNeedYou() throws {
    let app = launch()
    let list = try ListItems(app)
    let cards = list.cards.map(\.label)
    XCTAssertEqual(cards.count, 3)
    let expected = [Self.approve, Self.ask, Self.failed]
    for (label, title) in zip(cards, expected) { XCTAssertTrue(label.contains(title), label) }
    let rows = list.rows.map(\.label)
    XCTAssertFalse(rows.isEmpty)
    for title in expected { XCTAssertFalse(rows.contains { $0.contains(title) }, "\(title) is also a row") }
    XCTAssertFalse(app.staticTexts["No threads yet."].exists, "The empty line is only for no threads")
  }

  @MainActor func testACountFilters() {
    let app = launch()
    let working = tile(app, "working")
    XCTAssertEqual(working.label, "Working, 1")
    XCTAssertFalse(isOn(working))
    working.tap()
    XCTAssertTrue(card(app, Self.approve).disappears(within: 10))
    XCTAssertTrue(row(app, Self.finished).disappears(within: 10))
    XCTAssertTrue(isOn(working))
    XCTAssertEqual(all(app, "thread-card").count, 0)
    let rows = all(app, "thread-row").map(\.label)
    XCTAssertEqual(rows.count, 1)
    XCTAssertTrue(rows[0].contains(Self.working), rows[0])
    shot(app, "filtered")
    working.tap()
    XCTAssertTrue(card(app, Self.approve).appears(within: 10))
    XCTAssertTrue(row(app, Self.finished).appears(within: 10))
    XCTAssertFalse(isOn(working))
    XCTAssertEqual(all(app, "thread-card").count, 3)
  }

  @MainActor func testAFilterStaysOnThroughAThread() {
    let app = launch()
    tile(app, "working").tap()
    XCTAssertTrue(card(app, Self.approve).disappears(within: 10))
    open(app, row(app, Self.working), Self.working)
    back(app)
    XCTAssertTrue(isOn(tile(app, "working")))
    XCTAssertTrue(row(app, Self.working).appears(within: 10))
    XCTAssertEqual(all(app, "thread-row").count, 1)
    XCTAssertEqual(all(app, "thread-card").count, 0)

    // Opening a finished thread reads it, so it is no longer finished: the filter stays, over nothing.
    tile(app, "finished").tap()
    XCTAssertTrue(row(app, Self.working).disappears(within: 10))
    open(app, row(app, Self.finished), Self.finished)
    back(app)
    XCTAssertTrue(isOn(tile(app, "finished")))
    XCTAssertTrue(row(app, Self.finished).disappears(within: 10))
    XCTAssertEqual(tile(app, "finished").label, "Finished, 0")
    XCTAssertTrue(app.staticTexts["Nothing has finished."].appears(within: 10))
  }

  @MainActor func testSwipingACardLeftHidesIt() {
    let app = launch()
    drag(card(app, Self.approve), to: 0.55, .slow)
    let hide = app.buttons["swipe-hide"]
    XCTAssertTrue(hide.appears(within: 10), "A card swiped left shows Hide")
    shot(app, "card-swiped")
    hide.tap()
    assertHidden(app)
  }

  /// Under Reduce Motion nothing slides: each picture taken as the card goes shows the items under it
  /// where they were or where they end.
  @MainActor func testHidingACardUnderReduceMotion() throws {
    let app = launch(reduceMotion: true)
    XCTAssertTrue(app.descendants(matching: .any)["fixture.reduce-motion"].firstMatch.exists)
    drag(card(app, Self.approve), to: 0.55, .slow)
    let hide = app.buttons["swipe-hide"]
    XCTAssertTrue(hide.appears(within: 10), "A card swiped left shows Hide")
    // Right of the marks, one of which turns, and left of the times, which count on.
    let page = app.windows.firstMatch.frame
    let top = card(app, Self.ask).frame.minY + 4
    let strip = CGRect(x: 50, y: top, width: page.width - 130, height: page.height - 100 - top)
    let button = hide.frame
    let before = XCUIScreen.main.screenshot()
    // By its place, since a tap on the element itself returns only when the list is still.
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: button.midX, dy: button.midY)).tap()
    let during = (0..<12).map { _ in XCUIScreen.main.screenshot() }
    assertHidden(app)
    let after = XCUIScreen.main.screenshot()
    let start = try drawnPixels(before, in: strip)
    let end = try drawnPixels(after, in: strip)
    XCTAssertGreaterThan(drawnDifference(start, end), 0.01, "The items moved up")
    for (index, picture) in during.enumerated() {
      let frame = try drawnPixels(picture, in: strip)
      let moved = min(drawnDifference(frame, start), drawnDifference(frame, end))
      XCTAssertLessThan(moved, 0.001, "Picture \(index) shows the items on their way")
    }
  }

  func testDrawnDifferenceCountsEachChangedPixelOnce() {
    let black = [UInt8](repeating: 0, count: 16)
    let pixels: [UInt8] = [40, 40, 40, 255, 41, 90, 100, 0, 0, 41, 0, 0, 0, 0, 41, 0]
    XCTAssertEqual(drawnDifference(black, pixels), 0.75)
    XCTAssertEqual(drawnDifference(pixels, black), 0.75)
    XCTAssertEqual(drawnDifference(black, black), 0)
    XCTAssertEqual(drawnDifference(black, []), 1)
  }

  @MainActor func testAFullSwipeUnderReduceMotion() {
    let app = launch(reduceMotion: true)
    drag(card(app, Self.approve), to: -0.1, .fast)
    assertHidden(app)
  }

  @MainActor func testAFullSwipeHidesACard() {
    let app = launch()
    drag(card(app, Self.approve), to: -0.1, .fast)
    assertHidden(app)
  }

  @MainActor func testHoldingACardOffersHideFirst() {
    let app = launch()
    card(app, Self.approve).press(forDuration: 1)
    let hide = app.buttons["Hide card"]
    XCTAssertTrue(hide.appears(within: 10), "Holding a card shows its menu")
    shot(app, "card-menu")
    for other in ["Rename…", "Pin", "Archive", "Delete…"] {
      XCTAssertTrue(app.buttons[other].exists, "The menu has \(other)")
      XCTAssertLessThan(hide.frame.maxY, app.buttons[other].frame.midY, "Hide card is above \(other)")
    }
    hide.tap()
    assertHidden(app)
  }

  /// The working thread asks for an approval while an alert about it is up, so its row leaves the list and
  /// a card enters. Waits past the list's 0.46 s motion.
  @MainActor private func askForApproval() {
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.raise-approval"), 0)
    Thread.sleep(forTimeInterval: 2)
  }

  /// The rename alert and what was typed in it stay when the thread's state changes, and Rename renames it.
  @MainActor func testRenameOutlivesTheRow() {
    let app = launch()
    row(app, Self.working).press(forDuration: 1)
    let rename = app.buttons["Rename…"]
    XCTAssertTrue(rename.appears(within: 10), "Holding a row shows its menu")
    rename.tap()
    let alert = app.alerts["Rename thread"]
    XCTAssertTrue(alert.appears(within: 10))
    let field = alert.textFields.firstMatch
    field.typeText(" today")
    let typed = field.value as? String
    XCTAssertTrue(typed?.contains("today") == true, typed ?? "")
    askForApproval()
    shot(app, "rename-after-the-change")
    XCTAssertTrue(alert.exists, "The alert left with its row")
    XCTAssertEqual(field.value as? String, typed, "What was typed is kept")
    alert.buttons["Rename"].tap()
    XCTAssertTrue(card(app, typed ?? "").appears(within: 10), "The thread is a card, renamed")
    XCTAssertEqual(tile(app, "needYou").label, "Need you, 4")
  }

  /// So does the delete confirmation, from the row's swipe.
  @MainActor func testDeleteOutlivesTheRow() {
    let app = launch()
    drag(row(app, Self.working), to: 0.45, .slow)
    let delete = app.buttons["swipe-delete"]
    XCTAssertTrue(delete.appears(within: 10), "A row swiped left shows Delete")
    delete.tap()
    let confirm = app.buttons["confirm-delete"]
    XCTAssertTrue(confirm.appears(within: 10))
    askForApproval()
    shot(app, "delete-after-the-change")
    XCTAssertTrue(confirm.exists, "The confirmation left with its row")
    XCTAssertTrue(app.alerts.firstMatch.label.contains(Self.working), app.alerts.firstMatch.label)
    app.alerts.buttons["Cancel"].tap()
    XCTAssertTrue(card(app, Self.working).appears(within: 10), "Cancel keeps the thread, now a card")
  }

  /// An alert about a thread goes when the thread does, as when another device deletes it.
  @MainActor func testAPromptLeavesWithItsThread() {
    let app = launch()
    row(app, Self.working).press(forDuration: 1)
    let rename = app.buttons["Rename…"]
    XCTAssertTrue(rename.appears(within: 10), "Holding a row shows its menu")
    rename.tap()
    let alert = app.alerts["Rename thread"]
    XCTAssertTrue(alert.appears(within: 10))
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.delete-working"), 0)
    XCTAssertTrue(alert.disappears(within: 10), "The alert stayed after its thread was deleted")
    XCTAssertTrue(row(app, Self.working).disappears(within: 10))
    XCTAssertTrue(card(app, Self.approve).isHittable, "The list can be used again")
  }

  @MainActor func testFoldingAProject() {
    let app = launch(byEnvironment: true)
    let heading = app.buttons.matching(identifier: "environment-header")
      .matching(NSPredicate(format: "label == 'Layout environment'")).firstMatch
    XCTAssertTrue(heading.appears(within: 10))
    XCTAssertEqual(heading.value as? String, "expanded")
    shot(app, "by-environment")
    XCTAssertTrue(row(app, Self.finished).exists)
    heading.tap()
    XCTAssertTrue(row(app, Self.finished).disappears(within: 10))
    XCTAssertTrue(row(app, Self.working).disappears(within: 10))
    XCTAssertTrue((heading.value as? String ?? "").hasPrefix("collapsed"), "\(heading.value ?? "")")
    XCTAssertEqual(all(app, "thread-card").count, 3, "An ask is never folded away")
    XCTAssertTrue(row(app, Self.quiet).exists, "The other group stays open")
    shot(app, "by-environment-folded")
    heading.tap()
    XCTAssertTrue(row(app, Self.finished).appears(within: 10))
  }

  @MainActor func testOpeningACardAndComingBack() {
    let app = launch()
    open(app, card(app, Self.approve), Self.approve)
    back(app)
    XCTAssertTrue(card(app, Self.approve).appears(within: 10), "An approval is a card until it is answered")
    XCTAssertFalse(row(app, Self.approve).exists)
    XCTAssertEqual(tile(app, "needYou").label, "Need you, 3")
    shot(app, "card-opened")
  }

  @MainActor func testAFailedCardIsARowAfterItIsRead() {
    let app = launch()
    open(app, card(app, Self.failed), Self.failed)
    back(app)
    XCTAssertTrue(row(app, Self.failed).appears(within: 10), "A failure that was read is a row")
    XCTAssertTrue(card(app, Self.failed).disappears(within: 10))
    XCTAssertEqual(tile(app, "needYou").label, "Need you, 2")
  }

  /// At the largest size the counts stack, a card is drawn taller, and no card is drawn over what
  /// follows it.
  @MainActor func testLargestText() throws {
    let app = launch(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
    let tiles = ["needYou", "working", "finished"].map { tile(app, $0).frame }
    for (upper, lower) in zip(tiles, tiles.dropFirst()) {
      XCTAssertEqual(upper.minX, lower.minX, accuracy: 0.5, "The counts stack")
      XCTAssertLessThanOrEqual(upper.maxY, lower.minY)
    }
    shot(app, "largest-text")
    // By its title: the middle of a card this tall is under the "New thread" field.
    let title = card(app, Self.approve).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
      .withOffset(CGVector(dx: 0, dy: 60))
    title.tap()
    XCTAssertTrue(app.navigationBars.staticTexts[Self.approve].appears(within: 30), "The card did not open")
    back(app)

    // What the bar and the "New thread" field leave of the list, past the bar's soft edge.
    let top = app.navigationBars.firstMatch.frame.maxY + 24
    let bottom = app.buttons["new-thread-dock"].frame.minY - 8
    // Each card and the item under it, measured as they are drawn when the space between them is in view:
    // a list gives its rows frames that never overlap, whatever is drawn in them.
    let width = app.frame.width
    var gaps: [String: CGFloat] = [:]
    var grown: CGFloat?
    let following = [Self.ask, Self.failed, Self.finished]
    for step in 0..<12 where gaps.count < following.count || grown == nil {
      if step > 0 {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(
          CGVector(dx: 0, dy: bottom - 40))
        start.press(
          forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -160)), withVelocity: .slow,
          thenHoldForDuration: 0.3)
      }
      let screen = app.screenshot()
      let list = try ListItems(app)
      if let frame = list.card(Self.failed), frame.minY >= top, frame.maxY <= bottom {
        grown = drawnCard(screen, in: frame, lit: true).height
      }
      for (upper, lower) in zip([Self.approve, Self.ask, Self.failed], following) where gaps[lower] == nil {
        guard let above = list.card(upper),
          let below = lower == Self.finished ? list.row(lower) : list.card(lower)
        else { continue }
        let boundary = above.maxY
        let edge = CGRect(
          x: 0, y: boundary - 20, width: width, height: below.minY - boundary + 80)
        guard edge.minY >= top, edge.maxY <= bottom else { continue }
        let gap = drawnGap(screen, in: edge)
        attach(screen, "under-\(upper)")
        XCTAssertNotNil(gap, "\(upper)'s card is drawn over \(lower)")
        gaps[lower] = gap.map { $0.upperBound - $0.lowerBound } ?? 0
      }
    }
    // With the lines on either side: the first card's is a hairline, since it has been opened, and the others' are
    // 1 pt, since they are lit.
    XCTAssertEqual(gaps[Self.ask] ?? 0, 11.3, accuracy: 0.7, "Two cards are 10 pt apart")
    XCTAssertEqual(gaps[Self.failed] ?? 0, 12, accuracy: 0.7, "Two cards are 10 pt apart")
    // The section's 16 pt and what is above a row's words in its own line.
    XCTAssertGreaterThan(gaps[Self.finished] ?? 0, 35, "A row starts a section under the last card")
    // Use the upper edge of the tolerance checked by testTheListLinesUp.
    XCTAssertGreaterThan(grown ?? 0, (Self.ordinaryFailedHeight + 0.5) * 1.5, "A card grows with its text")

    for _ in 0..<3 {
      if row(app, Self.quiet).isHittable { break }
      app.swipeUp()
    }
    XCTAssertTrue(row(app, Self.quiet).isHittable, "Every thread can be reached")
    shot(app, "largest-text-end")
  }
}
