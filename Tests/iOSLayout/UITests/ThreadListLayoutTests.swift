import XCTest

/// The iPhone's thread list: the three counts, a card for each thread that needs the owner, then a plain
/// row for every other thread, on the fixture's "states" screen (one thread in each state).
final class ThreadListLayoutTests: XCTestCase {
  private static let approve = "Fix the login bug"
  private static let ask = "Plan the schema migration"
  private static let failed = "Restore the backup job"
  private static let finished = "Tidy the settings page"
  private static let working = "Draft the release notes"
  private static let quiet = "Audit the notification flow"

  @MainActor private func launch(
    byEnvironment: Bool = false, textSize: String? = nil
  ) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": "states", "LAYOUT_NOTICE": "healthy"]
    if byEnvironment { app.launchEnvironment["LAYOUT_ARRANGEMENT"] = "byEnvironment" }
    if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
    app.launch()
    XCTAssertTrue(tile(app, "needYou").appears(within: 60), "The counts are not shown")
    XCTAssertTrue(card(app, Self.approve).appears(within: 30), "The approval's card is not shown")
    return app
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

  @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor private func back(_ app: XCUIApplication) {
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(tile(app, "needYou").appears(within: 30), "Back returns to the list")
  }

  /// Whether a count's filter is on, which a toggle speaks as its value.
  @MainActor private func isOn(_ tile: XCUIElement) -> Bool { tile.value as? String == "1" }

  /// Taps `element`, which opens the thread called `title`.
  @MainActor private func open(_ app: XCUIApplication, _ element: XCUIElement, _ title: String) {
    element.tap()
    XCTAssertTrue(app.navigationBars.staticTexts[title].appears(within: 30), "\(title) did not open")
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
  }

  @MainActor func testNoTitleIsDrawn() {
    let app = launch()
    let heading = app.navigationBars.descendants(matching: .any)
      .matching(NSPredicate(format: "label == 'Threads'")).firstMatch
    XCTAssertTrue(heading.exists, "The screen keeps its name for VoiceOver")
    let bar = app.navigationBars.firstMatch.frame
    let leading = app.buttons["profile-button"].frame.maxX + 4
    let trailing = app.buttons["sidebar-more"].frame.minX - 12
    let middle = CGRect(x: leading, y: bar.minY, width: trailing - leading, height: bar.height)
    XCTAssertGreaterThan(middle.width, 100)
    func drawn(_ name: String) -> Double {
      let part = cropped(app.screenshot(), to: middle)
      let attachment = XCTAttachment(image: part)
      attachment.name = "bar-\(name)"
      attachment.lifetime = .keepAlways
      add(attachment)
      return foregroundFraction(part)
    }
    shot(app, "no-title")
    XCTAssertLessThan(drawn("at-rest"), 0.001)
    app.swipeUp()
    shot(app, "no-title-scrolled")
    XCTAssertLessThan(drawn("scrolled"), 0.001)
  }

  @MainActor func testTheListLinesUp() {
    let app = launch()
    shot(app, "states")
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
    let cards = all(app, "thread-card").map { drawnCard(screen, in: $0.frame) }
    XCTAssertEqual(cards.count, 3)
    for card in cards {
      XCTAssertEqual(card.minX, 16, accuracy: 0.5)
      XCTAssertEqual(card.maxX, width - 16, accuracy: 0.5)
    }
    XCTAssertEqual(cards[0].minY - tiles[0].maxY, 14, accuracy: 0.5, "The first card is under the counts")
    XCTAssertEqual(cards[1].minY - cards[0].maxY, 10, accuracy: 0.5)
    XCTAssertEqual(cards[2].minY - cards[1].maxY, 10, accuracy: 0.5)
    let first = row(app, Self.finished).frame
    XCTAssertEqual(first.minY - cards[2].maxY, 16, accuracy: 0.5, "The rows start a section under the cards")
    XCTAssertEqual(first.height, 44, accuracy: 0.5)
    XCTAssertEqual(first.minX, 0, accuracy: 0.5)
    XCTAssertEqual(first.width, width, accuracy: 0.5)
  }

  @MainActor func testCardsAreTheThreadsThatNeedYou() {
    let app = launch()
    let cards = all(app, "thread-card").map(\.label)
    XCTAssertEqual(cards.count, 3)
    let expected = [Self.approve, Self.ask, Self.failed]
    for (label, title) in zip(cards, expected) { XCTAssertTrue(label.contains(title), label) }
    let rows = all(app, "thread-row").map(\.label)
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
    shot(app, "card-hidden")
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

  @MainActor func testLargestText() {
    let app = launch(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
    let tiles = ["needYou", "working", "finished"].map { tile(app, $0).frame }
    for (upper, lower) in zip(tiles, tiles.dropFirst()) {
      XCTAssertEqual(upper.minX, lower.minX, accuracy: 0.5, "The counts stack")
      XCTAssertLessThanOrEqual(upper.maxY, lower.minY)
    }
    shot(app, "largest-text")
    func assertApart() {
      let frames = (all(app, "thread-card") + all(app, "thread-row")).map(\.frame)
        .filter { $0.height > 0 }.sorted { $0.minY < $1.minY }
      for (upper, lower) in zip(frames, frames.dropFirst()) {
        XCTAssertLessThanOrEqual(upper.maxY, lower.minY + 0.5, "\(upper) reaches into \(lower)")
      }
    }
    assertApart()
    let first = card(app, Self.approve)
    XCTAssertGreaterThan(first.frame.height, 126, "A card grows with its text")
    open(app, first, Self.approve)
    back(app)
    for index in 1...3 {
      app.swipeUp()
      assertApart()
      shot(app, "largest-text-\(index)")
    }
    XCTAssertTrue(row(app, Self.quiet).exists, "Every thread can be reached")
  }
}
