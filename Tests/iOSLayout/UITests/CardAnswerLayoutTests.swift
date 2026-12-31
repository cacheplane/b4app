import XCTest
import notify

/// Answering from the iPhone's thread list, on the fixture's "states" screen: "Fix the login bug" asks to
/// run a command, and the fake Mac takes the answer as `LAYOUT_ANSWER` says. A card is one accessibility
/// element, so its buttons are read from the harness's marks over them (`fixture.card-button`).
final class CardAnswerLayoutTests: XCTestCase {
  private static let approve = "Fix the login bug"
  private static let ask = "Plan the schema migration"
  private static let working = "Draft the release notes"
  private static let finished = "Tidy the settings page"
  private static let command = "swift test --filter LoginTests"
  private static let waiting = "Waiting for your Mac…"

  // MARK: Reading the app

  @MainActor private func launch(
    answer: String? = nil, notice: String = "healthy", textSize: String? = nil, reduceMotion: Bool = false,
    catchUp: Int? = nil, growthDuration: TimeInterval = CardMotion.duration
  ) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": "states", "LAYOUT_NOTICE": notice]
    if let answer { app.launchEnvironment["LAYOUT_ANSWER"] = answer }
    if reduceMotion { app.launchEnvironment["LAYOUT_REDUCE_MOTION"] = "1" }
    if let catchUp { app.launchEnvironment["LAYOUT_CATCH_UP"] = "\(catchUp)" }
    if growthDuration != CardMotion.duration {
      app.launchEnvironment["LAYOUT_CARD_GROWTH"] = "\(growthDuration)"
    }
    if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
    app.launchQuietly()
    XCTAssertTrue(card(app, Self.approve).appears(within: 60), "The approval's card is not shown")
    return app
  }

  @MainActor private func card(_ app: XCUIApplication, _ title: String) -> XCUIElement {
    named(app, "thread-card", title)
  }

  @MainActor private func row(_ app: XCUIApplication, _ title: String) -> XCUIElement {
    named(app, "thread-row", title)
  }

  @MainActor private func named(
    _ app: XCUIApplication, _ identifier: String, _ title: String
  ) -> XCUIElement {
    app.buttons.matching(identifier: identifier)
      .matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
  }

  /// The mark over the button called `title` on `thread`'s card.
  @MainActor private func button(
    _ app: XCUIApplication, _ title: String, on thread: String = approve
  ) -> XCUIElement {
    buttons(app, on: thread).matching(NSPredicate(format: "label BEGINSWITH %@", title + ", ")).firstMatch
  }

  @MainActor private func buttons(_ app: XCUIApplication, on thread: String = approve) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(identifier: "fixture.card-button")
      .matching(NSPredicate(format: "label ENDSWITH %@", ", " + thread))
  }

  @MainActor private func isEnabled(_ mark: XCUIElement) -> Bool { mark.value as? String == "enabled" }

  /// Taps the middle of what `mark` stands over; the mark itself takes no touch.
  @MainActor private func tap(_ app: XCUIApplication, _ mark: XCUIElement) {
    let frame = mark.frame
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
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

  /// Read the approval's marks together. Separate queries can straddle a change to the answers and
  /// each makes the app walk the whole accessibility tree. Never keep a snapshot across a poll or a tap.
  @MainActor private func approvalMarks(_ app: XCUIApplication) -> [XCUIElementSnapshot] {
    guard let screen = try? app.snapshot() else { return [] }
    var marks: [XCUIElementSnapshot] = []
    func walk(_ element: XCUIElementSnapshot) {
      if element.identifier == "fixture.card-button", element.label.hasSuffix(", " + Self.approve) {
        marks.append(element)
      }
      element.children.forEach(walk)
    }
    walk(screen)
    return marks
  }

  /// Both answers must be enabled in the same screen.
  @MainActor private func waitForLiveAnswers(_ app: XCUIApplication) {
    wait("The answers did not come alive") {
      let marks = approvalMarks(app)
      return ["Allow once", "Deny"].allSatisfy { title in
        marks.contains { $0.label == title + ", " + Self.approve && $0.value as? String == "enabled" }
      }
    }
  }

  /// Waits until no card has moved for a second: longer than a growth takes, its wait for the rows
  /// included.
  @MainActor private func waitForStillCards(_ app: XCUIApplication) {
    let asked = uptime
    wait("The cards still move") {
      let now = uptime
      return now - max(asked, motion(app, after: asked).end) > 1
    }
  }

  @discardableResult
  @MainActor private func shot(_ app: XCUIApplication, _ name: String) -> XCUIScreenshot {
    let screen = app.screenshot()
    let attachment = XCTAttachment(screenshot: screen)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    return screen
  }

  @MainActor private func post(_ name: String) {
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.\(name)"), 0)
  }

  /// A change to a button of a card, the approval's unless another is asked for, as the harness wrote it down,
  /// with the app's own time: a look at the app can take longer than the second a change holds the answers.
  private struct Change: Equatable {
    let at: Double
    let state: String
    let title: String
  }

  @MainActor private func changes(_ app: XCUIApplication, of thread: String = "thread-1") -> [Change] {
    let log = app.descendants(matching: .any)["fixture.card-button-log"].firstMatch.value as? String ?? ""
    return log.split(separator: "\n").compactMap { line in
      let parts = line.split(separator: " ", maxSplits: 3)
      guard parts.count == 4, parts[1] == thread, let at = Double(parts[0]) else { return nil }
      return Change(at: at / 1000, state: String(parts[2]), title: String(parts[3]))
    }
  }

  /// `title` was disabled first among `changes`, and could be pressed again a second later. On a loaded Mac
  /// what comes late, as a brief does, may hold it once more after that: it is held for its second every
  /// time, and the last time says that it came back.
  @MainActor private func assertHeld(_ title: String, in changes: [Change]) {
    var own = changes.filter { $0.title == title && $0.state != "gone" }
    if own.count > 2, own.last?.state == "disabled" { own.removeLast() }
    let times = stride(from: 0, to: max(own.count, 2), by: 2)
    XCTAssertEqual(own.map(\.state), times.flatMap { _ in ["disabled", "enabled"] }, "\(title): \(changes)")
    guard own.count >= 2, own.count.isMultiple(of: 2) else { return }
    let held = times.map { own[$0 + 1].at - own[$0].at }
    // The log has whole milliseconds, of two clocks.
    for time in held { XCTAssertGreaterThan(time, 0.99, "\(title) was held for a second: \(changes)") }
    XCTAssertLessThan(held.last ?? 0, 4, "\(title) came back: \(changes)")
  }

  /// No card moved while an answer could be pressed, by the frames. The log dates "disabled" from the hold's
  /// start, so it does not say that a button was disabled late.
  @MainActor private func assertNoMoveUnderLiveAnswers(_ app: XCUIApplication, after mark: Double) {
    let motion = motion(app, after: mark)
    XCTAssertGreaterThan(motion.frames.count, 1, "No card was seen to move")
    XCTAssertEqual(motion.movesUnderLiveAnswers, [], "Cards moved under live answers")
  }

  /// The changes since the first `before`, once `title` can be pressed again after one of them.
  @MainActor private func changes(
    _ app: XCUIApplication, after before: Int, until title: String
  ) -> [Change] {
    var after: [Change] = []
    wait("\(title) was not held, or did not come back") {
      after = Array(changes(app).dropFirst(before))
      return after.last { $0.title == title }?.state == "enabled"
    }
    return after
  }

  /// The app's own time, as `Change` has it: the Simulator's processes and this one share the Mac's clock.
  private var uptime: Double { ProcessInfo.processInfo.systemUptime }

  @MainActor private func assertThreadNotOpened(_ app: XCUIApplication) {
    XCTAssertFalse(app.navigationBars.staticTexts[Self.approve].exists, "The thread was opened")
    XCTAssertTrue(app.descendants(matching: .any)["sidebar-tile-needYou"].firstMatch.exists)
  }

  // MARK: The card

  @MainActor func testACardSaysWhatIsAsked() {
    let app = launch()
    waitForLiveAnswers(app)
    let screen = shot(app, "asking")
    let label = card(app, Self.approve).label
    XCTAssertTrue(label.contains("Run the login tests."), label)
    XCTAssertTrue(label.contains(Self.command), label)
    XCTAssertTrue(label.contains("in /Users/dev/app"), label)
    let allow = button(app, "Allow once").frame
    let deny = button(app, "Deny").frame
    let card = drawnCard(screen, in: card(app, Self.approve).frame, lit: true)
    XCTAssertEqual(buttons(app).count, 2)
    XCTAssertEqual(allow.height, 44, accuracy: 0.5)
    XCTAssertEqual(deny.height, 44, accuracy: 0.5)
    XCTAssertEqual(allow.width, deny.width, accuracy: 0.5)
    XCTAssertEqual(allow.minY, deny.minY, accuracy: 0.5)
    XCTAssertEqual(deny.minX - allow.maxX, 8, accuracy: 0.5)
    XCTAssertTrue(card.contains(allow) && card.contains(deny), "\(allow), \(deny) in \(card)")
  }

  /// A card offers Allow once only for a command its chip draws whole, so a full line must fit its card at
  /// every text size, from an iPad's narrowest list to the widest iPhone. The harness measures the ink.
  @MainActor func testAFullChipLineFitsEveryCard() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": "chip-fit", "LAYOUT_NOTICE": "healthy"]
    app.launchQuietly()
    let fit = app.descendants(matching: .any)["fixture.chip-fit"].firstMatch
    XCTAssertTrue(fit.appears(within: 60))
    wait(within: 60, "Nothing was measured") { (fit.value as? String)?.isEmpty == false }
    XCTAssertEqual(fit.value as? String, "60 of 60 fit")
  }

  @MainActor func testStackedButtonsAtTheLargestText() {
    let app = launch(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
    // The command does not fit at this size, so the card offers Review.
    wait("Review and Deny are not shown") {
      let labels = approvalMarks(app).map(\.label)
      return labels.count == 2 && Set(labels) == ["Review, " + Self.approve, "Deny, " + Self.approve]
    }
    for _ in 0..<4 {
      if card(app, Self.approve).frame.maxY <= app.buttons["new-thread-dock"].frame.minY - 40 { break }
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
      start.press(
        forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -160)), withVelocity: .slow,
        thenHoldForDuration: 0.3)
    }
    shot(app, "stacked")
    let review = button(app, "Review").frame
    let deny = button(app, "Deny").frame
    XCTAssertEqual(review.minX, deny.minX, accuracy: 0.5)
    XCTAssertEqual(review.width, deny.width, accuracy: 0.5)
    XCTAssertEqual(deny.minY - review.maxY, 8, accuracy: 0.5, "Review is over Deny")
    XCTAssertLessThan(deny.maxY, card(app, Self.ask).frame.minY, "The buttons stay in their card")
  }

  // MARK: Answering

  @MainActor func testAllowingFromACard() {
    let app = launch(answer: "accept-on-signal")
    waitForLiveAnswers(app)
    let before = changes(app).count
    tap(app, button(app, "Allow once"))
    wait("The card does not say it waits") {
      let card = card(app, Self.approve)
      return card.exists && card.label.contains(Self.waiting)
    }
    // Looking up the waiting label can take longer than the fixture's ordinary sync delay.
    post("sync-answer")
    XCTAssertTrue(row(app, Self.approve).appears(within: 20), "An answered thread is a row")
    XCTAssertTrue(card(app, Self.approve).disappears(within: 10), "The card leaves")
    // The list can keep a row it no longer shows, so its buttons may not have gone yet.
    let after = changes(app).dropFirst(before).filter { $0.state != "gone" }
    XCTAssertEqual(after.map(\.state), ["disabled", "disabled"], "An answer came alive again: \(after)")
    assertThreadNotOpened(app)
  }

  /// The Mac takes the answer and the thread's rows never follow.
  /// The card offers Open in place of its answers 10 s after the Mac took one, and a look can take seconds
  /// on a loaded Mac. So the answers' own log says that none came back, and a touch counts only if it was
  /// over well before Open came: the answer is otherwise given again, to a new launch.
  @MainActor func testAnAcceptedAnswerStaysClosed() throws {
    for _ in 0..<5 {
      let app = launch(answer: "accept-only")
      waitForLiveAnswers(app)
      let before = changes(app).count
      let allow = button(app, "Allow once")
      tap(app, allow)
      wait("The card does not say it waits") { card(app, Self.approve).label.contains(Self.waiting) }
      // Past the second that any change holds the answers for.
      Thread.sleep(forTimeInterval: 1.5)
      if allow.exists { tap(app, allow) }
      let touched = uptime
      wait("The card does not offer Open") {
        changes(app).dropFirst(before).last { $0.title == "Open" }?.state == "enabled"
          || app.navigationBars.staticTexts[Self.approve].exists
      }
      let after = Array(changes(app).dropFirst(before))
      for title in ["Allow once", "Deny"] {
        XCTAssertEqual(
          after.filter { $0.title == title }.map(\.state), ["disabled", "gone"],
          "\(title) stayed closed: \(after)")
      }
      // A card under a thread is not drawn again, so without Open it was the touch that opened the thread.
      guard let open = after.first(where: { $0.title == "Open" })?.at else {
        return XCTFail("The thread was opened: \(after)")
      }
      for gone in after where gone.state == "gone" {
        XCTAssertEqual(gone.at, open, accuracy: 1, "Open took the place of \(gone.title): \(after)")
      }
      // The app may take a touch later than it was made.
      guard open - touched > 2 else { continue }
      assertThreadNotOpened(app)
      XCTAssertEqual(buttons(app).count, 1)
      XCTAssertTrue(isEnabled(button(app, "Open")))
      shot(app, "waiting-open")
      tap(app, button(app, "Open"))
      XCTAssertTrue(app.navigationBars.staticTexts[Self.approve].appears(within: 30), "Open did nothing")
      return
    }
    throw XCTSkip("Every touch came after the card offered Open")
  }

  @MainActor func testARefusalGivesTheButtonsBack() {
    let app = launch(answer: "refuse")
    waitForLiveAnswers(app)
    let before = changes(app).count
    tap(app, button(app, "Allow once"))
    wait("The refusal is not said") { card(app, Self.approve).label.contains("The agent is not running.") }
    waitForLiveAnswers(app)
    shot(app, "refused")
    for title in ["Allow once", "Deny"] { assertHeld(title, in: Array(changes(app).dropFirst(before))) }
    assertThreadNotOpened(app)
  }

  // MARK: The link

  @MainActor func testButtonsWaitForTheLink() {
    let app = launch(notice: "connecting")
    let connecting = app.descendants(matching: .any)["host-connecting"].firstMatch
    wait("The buttons are not shown") { buttons(app).count == 2 }
    let allow = button(app, "Allow once")
    XCTAssertFalse(isEnabled(allow) || isEnabled(button(app, "Deny")))
    waitForStillCards(app)
    let height = card(app, Self.approve).frame.height
    // The wait starts as the list is first drawn, when the log's first line is written. A look can take
    // seconds on a loaded Mac, so what counts is when one that sees the notice ends, and when one that does
    // not began: the notice is due at 5 s, and 2 s more are allowed for the app to draw it.
    let drawn = changes(app).first?.at ?? uptime
    while true {
      let began = uptime
      if connecting.exists { break }
      XCTAssertLessThan(began - drawn, 7, "The notice is not shown")
    }
    XCTAssertGreaterThan(uptime - drawn, 4.5, "The notice came before its 5 s")
    tap(app, allow)
    XCTAssertEqual(connecting.label, "Connecting to the hub…")
    shot(app, "connecting")
    assertThreadNotOpened(app)
    XCTAssertFalse(isEnabled(allow) || isEnabled(button(app, "Deny")))
    XCTAssertEqual(card(app, Self.approve).frame.height, height, accuracy: 0.5)
    // Open stands in their place until the thread's brief has been read.
    let answers = changes(app).filter { $0.title != "Open" }
    XCTAssertEqual(Set(answers.map(\.state)), ["disabled"], "\(answers)")

    let posted = uptime
    post("link-up")
    waitForLiveAnswers(app)
    let live = changes(app).last { $0.title == "Allow once" }?.at ?? .infinity
    // The notice going is a change, held for its second; the three more are for the link and a loaded Mac.
    XCTAssertLessThan(live - posted, 4, "The answers came alive late")
    XCTAssertTrue(connecting.disappears(within: 10), "The notice stays")
    XCTAssertEqual(card(app, Self.approve).frame.height, height, accuracy: 0.5, "The card changed its size")
    XCTAssertEqual(
      changes(app).filter { $0.title == "Allow once" }.suffix(2).map(\.state), ["disabled", "enabled"],
      "\(changes(app))")
  }

  @MainActor func testAnOfflineMacLeavesOpen() {
    let app = launch(notice: "host-offline")
    XCTAssertTrue(app.descendants(matching: .any)["host-notice"].firstMatch.appears(within: 20))
    wait("The card does not offer Open") { buttons(app).count == 1 && button(app, "Open").exists }
    XCTAssertTrue(isEnabled(button(app, "Open")))
    shot(app, "offline")
  }

  // MARK: A change under the thumb

  /// Accessibility walks run on the same main thread that must draw the enabled buttons.
  /// Leave it free during the hold. Only the button log below judges the order and duration.
  @MainActor private func postAndWaitForDeny(_ name: String) {
    let enabled = XCTDarwinNotificationExpectation(
      notificationName: "com.cacheplane.b4app.layout.deny-enabled")
    post(name)
    wait(for: [enabled], timeout: 10)
  }

  @MainActor func testAChangeHoldsTheAnswers() {
    let app = launch()
    waitForLiveAnswers(app)
    let before = changes(app).count
    postAndWaitForDeny("raise-approval")
    XCTAssertTrue(card(app, Self.working).appears(within: 10), "The second approval is not a card")
    waitForLiveAnswers(app)
    // Its card, and then what its brief says, are two changes: the second, soon after the first,
    // starts the hold again.
    let after = Array(changes(app).dropFirst(before))
    for title in ["Allow once", "Deny"] { assertHeld(title, in: after) }
  }

  /// The sync banner stands above the list, so its appearing moves every card. The buttons are laid out
  /// late, as on a slow Mac: the hold has its second from when it began, not from then.
  @MainActor func testTheSyncBannerHoldsTheAnswers() throws {
    let app = launch()
    waitForLiveAnswers(app)
    let top = card(app, Self.approve).frame.minY
    let before = changes(app).count
    let mark = uptime
    postAndWaitForDeny("sync-fails-drawn-late")
    XCTAssertTrue(app.descendants(matching: .any)["sync.banner"].firstMatch.appears(within: 10))
    XCTAssertGreaterThan(card(app, Self.approve).frame.minY, top + 20, "The banner moved no card")
    let after = changes(app, after: before, until: "Deny")
    for title in ["Allow once", "Deny"] { assertHeld(title, in: after) }
    // Written only when the first button laid out late was disabled then, so in the pass that moved the card.
    XCTAssertGreaterThan(
      try time("fixture.card-held-late", in: app), mark, "The buttons were not laid out late, or not disabled"
    )
  }

  /// At an accessibility size a longer title takes another line, which moves the buttons.
  @MainActor func testARenameHoldsTheAnswers() {
    let app = launch(textSize: "UICTContentSizeCategoryAccessibilityM")
    wait("Deny did not come alive") { isEnabled(button(app, "Deny")) }
    let height = card(app, Self.approve).frame.height
    let before = changes(app).count
    let mark = uptime
    postAndWaitForDeny("rename")
    wait("The title did not take another line") {
      card(app, Self.approve).frame.height > height + 15
    }
    assertHeld("Deny", in: changes(app, after: before, until: "Deny"))
    assertNoMoveUnderLiveAnswers(app, after: mark)
  }

  @MainActor func testANarrowerCardOffersReview() {
    let app = launch()
    waitForLiveAnswers(app)
    let before = changes(app).count
    let mark = uptime
    post("narrow")
    wait("The narrow card does not offer Review") { button(app, "Review").exists }
    wait("Deny does not come back") { isEnabled(button(app, "Deny")) }
    shot(app, "narrow")
    XCTAssertEqual(buttons(app).count, 2)
    // A row measured with the cards still set for the old width would keep that height.
    let screen = app.screenshot()
    let approval = drawnCard(screen, in: card(app, Self.approve).frame, lit: true)
    let question = drawnCard(screen, in: card(app, Self.ask).frame, lit: true)
    XCTAssertEqual(question.minY - approval.maxY, 10, accuracy: 1, "Two cards are 10 pt apart")
    XCTAssertEqual(motion(app, after: mark).heights.count, 2, "A new width gives a card its height at once")
    let after = Array(changes(app).dropFirst(before))
    XCTAssertEqual(
      after.filter { $0.title == "Allow once" }.map(\.state), ["gone"], "Allow once went and stayed away")
    assertHeld("Deny", in: after)
    assertNoMoveUnderLiveAnswers(app, after: mark)
  }

  // MARK: A card's height

  /// How the cards have moved since `mark`, read once the answers can be pressed again after it and the
  /// cards have been still since. None moves while an answer can be pressed, however late the app is.
  @MainActor private func motion(
    _ app: XCUIApplication, since mark: Double, file: StaticString = #filePath, line: UInt = #line
  ) -> CardMotion {
    wait("The answers were not held, or did not come back", file: file, line: line) {
      changes(app).last { $0.title == "Allow once" && $0.at > mark }?.state == "enabled"
    }
    waitForStillCards(app)
    let motion = motion(app, after: mark)
    XCTAssertEqual(
      motion.movesUnderLiveAnswers, [], "Cards moved under live answers", file: file, line: line)
    return motion
  }

  @MainActor private func motion(_ app: XCUIApplication, after mark: Double) -> CardMotion {
    let log = app.descendants(matching: .any)["fixture.card-motion"].firstMatch.value as? String ?? ""
    return CardMotion(log: log, after: mark)
  }

  /// Drive the inactive scene phase while the display link can still sample every frame.
  @MainActor func testInactiveApprovalUsesItsFullHeightImmediately() {
    let app = launch()
    waitForLiveAnswers(app)
    let marker = app.descendants(matching: .any)["fixture.switcher"].firstMatch
    post("switcher")
    XCTAssertTrue(marker.appears(within: 10))
    let mark = uptime
    post("grow-ask")
    wait("The new brief did not reach the inactive card") {
      card(app, Self.approve).label.contains("signed out")
    }
    waitForStillCards(app)
    let change = motion(app, after: mark)
    XCTAssertEqual(change.heights, [184, 224])
    XCTAssertEqual(change.space ?? 0, 10, accuracy: 1)
    post("resume-list")
    XCTAssertTrue(marker.disappears(within: 10))
    waitForLiveAnswers(app)
  }

  /// A `List` takes a row's new height in one frame, and what is under the card would jump by it.
  // Try the real animation first. On a slow Simulator a single frame can take longer than the whole
  // growth. Stretch only the growth on the next launch and judge each step against the slower curve.
  private let growthDurations = [CardMotion.duration, 3.2, 6.4]

  @MainActor func testACardGrowsSmoothly() throws {
    attempts: for duration in growthDurations {
      let app = launch(growthDuration: duration)
      waitForLiveAnswers(app)
      for (change, growth) in [("grow-ask", 40.0), ("shrink-ask", -40.0)] {
        let owed = owedGrowths(app)
        let mark = uptime
        post(change)
        let motion = motion(app, since: mark)
        XCTAssertGreaterThan(owedGrowths(app), owed, "\(change): the card was not to ease")
        for gap in motion.gaps { XCTAssertEqual(gap, 10, accuracy: 1, "\(change): the space under a card") }
        switch motion.look(growth: growth, duration: duration) {
        case .eased: break
        case .jumped(let how): return XCTFail("\(change): \(how)")
        case .unseen: continue attempts
        }
      }
      return
    }
    throw XCTSkip("The app drew too few frames to tell easing from a jump")
  }

  /// A new card's brief comes while the `List` still moves its rows, when it takes no height from one: the
  /// card grows after that.
  @MainActor func testANewCardGrowsOnceTheRowsHaveMoved() throws {
    try assertANewCardGrows(after: "raise-long-approval")
  }

  /// The same with the main thread stuck as the card is laid out: the `List` starts to move its rows that much
  /// later than it was given them, and the card waits for that too.
  @MainActor func testANewCardDrawnLateGrowsOnceTheRowsHaveMoved() throws {
    try assertANewCardGrows(after: "raise-drawn-late")
  }

  @MainActor private func assertANewCardGrows(after change: String) throws {
    // Each insertion needs a fresh launch. Stretch only an inconclusive sample as
    // in the existing-card test, and measure against the duration actually drawn.
    for duration in growthDurations {
      let app = launch(growthDuration: duration)
      waitForLiveAnswers(app)
      let mark = uptime
      post(change)
      let growth = motion(app, since: mark).fromChange(by: 98)
      XCTAssertEqual(growth.frames.last?.cards.count, 4)
      let look = growth.look(growth: 98, duration: duration)
      if case .jumped(let how) = look { return XCTFail(how) }
      for gap in growth.gaps { XCTAssertEqual(gap, 10, accuracy: 1, "The space under a card") }
      if look == .eased { return }
    }
    throw XCTSkip("The app drew too few frames to tell easing from a jump")
  }

  /// The same with the main thread stuck from before the growth may start until after the second a change
  /// holds the answers: they wait for the growth all the same.
  @MainActor func testALateGrowthHoldsTheAnswers() {
    let app = launch()
    waitForLiveAnswers(app)
    let mark = uptime
    post("raise-and-stall")
    let motion = motion(app, since: mark)
    XCTAssertEqual(motion.frames.last?.heights.map { $0.rounded() }, [224, 184, 126, 126])
    XCTAssertEqual(motion.space ?? 0, 10, accuracy: 1, "The space under the card")
  }

  /// The inserted card reached its place while the next row still had 9 pt to travel. That move is
  /// part of the insertion. A jump under the growing card after the insertion must still fail.
  func testTheInsertedCardCanSettleBeforeTheGrowingRow() {
    let log = """
      0 16 33 held 202:328 347:525 545:671 681:807
      80 16 33 held 202:328 338:517 527:653 663:789
      96 16 33 held 202:328 338:542 552:678 688:814
      """
    let rest = CardMotion(log: log, after: 0).afterTheRows
    XCTAssertEqual(rest.way(ofCard: 2), 25)
    guard case .jumped = rest.look(ofCard: 2, growth: 25) else {
      return XCTFail("The step after the rows settled was missed")
    }
  }

  /// A card goes and the main thread is stuck as the rest are laid out: the rows close up that much later, after
  /// the second that holds the answers. No card owes a growth, and the answers wait for the rows all the same.
  @MainActor func testRowsThatMoveLateHoldTheAnswers() throws {
    let app = launch()
    waitForLiveAnswers(app)
    var mark = uptime
    post("raise-approval")
    XCTAssertEqual(motion(app, since: mark).frames.last?.cards.count, 4, "The second approval is not a card")
    mark = uptime
    post("lower-drawn-late")
    let motion = motion(app, since: mark)
    XCTAssertEqual(motion.frames.last?.cards.count, 3, "The card did not go")
    // Without these two the rows would have moved within the second, and nothing would have been tested.
    let held = try time("fixture.card-held-late", in: app)
    XCTAssertGreaterThan(held, mark, "The main thread was not stuck in the pass that held the answers")
    XCTAssertGreaterThan(motion.end - held, 1, "The rows were still before the second was over")
  }

  /// A new card arrives while another grows: that one stays as it is until the rows have moved, when a
  /// `List` takes no height from it, then grows on.
  @MainActor func testACardThatIsGrowingWaitsForANewOne() throws {
    var details: [String] = []
    for duration in growthDurations {
      let app = launch(growthDuration: duration)
      waitForLiveAnswers(app)
      let mark = uptime
      post("grow-then-raise")
      let motion = motion(app, since: mark)
      XCTAssertEqual(motion.frames.last?.heights.map { $0.rounded() }, [126, 224, 126, 126])
      for gap in motion.gaps.suffix(3) { XCTAssertEqual(gap, 10, accuracy: 1, "The space under a card") }
      // Growing on while the rows move, it would be drawn over the next card, which would then jump.
      let rest = motion.afterTheRows
      let look = rest.look(ofCard: 2, growth: rest.way(ofCard: 2), duration: duration)
      if case .jumped(let how) = look {
        let trace = rest.frames.prefix(12).map { frame in
          "\(frame.since): \(frame.cards.map { Int($0.lowerBound) }) \(frame.heights.map(Int.init))"
        }
        return XCTFail("\(duration)s: \(how) \(trace)")
      }
      // With little left to grow there was no jump to see: a late frame let the new card in too late.
      details.append("\(duration)s: \(look), \(rest.way(ofCard: 2)) pt, \(rest.frames.count) frames")
      if look == .eased, rest.way(ofCard: 2) > 14 { return }
    }
    throw XCTSkip("The app drew too few frames, or let the new card in too late: \(details)")
  }

  /// A growth that waits for the rows and never comes leaves no answer held, and moves nothing under one
  /// that can be pressed: its card is covered, gone or off the screen, or Reduce Motion is turned on. The
  /// harness does that in the frame in which it sees the growth owed.
  @MainActor func testAGrowthGivenUpHoldsNothing() {
    for change in ["covered", "gone", "scrolled", "reduce-motion"] {
      let app = launch()
      waitForLiveAnswers(app)
      let mark = uptime
      post("raise-then-\(change)")
      if change == "covered" {
        XCTAssertTrue(
          app.navigationBars.staticTexts[Self.finished].appears(within: 30), "No growth was owed")
        XCTAssertTrue(
          app.buttons["sidebar-tile-needYou"].disappears(within: 10), "The list is still on screen")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(card(app, Self.approve).appears(within: 30))
      }
      let motion = motion(app, since: mark)
      let new = motion.frames.filter { $0.cards.count == 4 }
      XCTAssertFalse(new.isEmpty, "\(change): the new card was not drawn")
      switch change {
      case "gone":
        XCTAssertEqual(motion.frames.last?.cards.count, 3, change)
        XCTAssertLessThan(new.compactMap(\.height).max() ?? 224, 223, "It went before it had grown")
      case "reduce-motion":
        XCTAssertTrue(app.descendants(matching: .any)["fixture.reduce-motion"].firstMatch.exists)
        fallthrough
      default:
        XCTAssertEqual(new.last?.heights.map { $0.rounded() }, [224, 184, 126, 126], change)
        let left = motion.frames.drop { $0.cards.count != 4 }.contains { $0.cards.count < 4 }
        XCTAssertEqual(left, change != "reduce-motion", "\(change): whether the card left the screen")
      }
      XCTAssertTrue(isEnabled(button(app, "Allow once")), change)
      for gap in motion.gaps.suffix(2) { XCTAssertEqual(gap, 10, accuracy: 1, change) }
      app.terminate()
    }
  }

  /// A card scrolled away in the middle of its growth, and left there, holds nothing: the answers of the card
  /// after it come back.
  @MainActor func testACardScrolledAwayAsItGrowsHoldsNothing() throws {
    for _ in 0..<5 {
      let app = launch()
      waitForLiveAnswers(app)
      let mark = uptime
      post("grow-then-scroll")
      wait("The next card's answers were not held, or did not come back") {
        let next = changes(app, of: "thread-2").filter { $0.at > mark }
        return next.contains { $0.state == "disabled" } && next.last?.state == "enabled"
      }
      let own = changes(app).last { $0.title == "Allow once" }
      XCTAssertEqual(own?.state, "gone", "The card did not leave the screen, or came back")
      // A slow app can draw the growth's end before the frame that scrolls: the card then owed nothing any more.
      let left = motion(app, after: mark).frames.last { $0.cards.count == 3 }?.height ?? 224
      if left < 223 { return }
    }
    throw XCTSkip("The app drew no frame in the middle of the growth")
  }

  @MainActor func testACardGrowsAtOnceUnderReduceMotion() {
    let app = launch(reduceMotion: true)
    waitForLiveAnswers(app)
    let mark = uptime
    post("grow-ask")
    let motion = motion(app, since: mark)
    XCTAssertEqual(motion.heights, [184, 224])
    for gap in motion.gaps { XCTAssertEqual(gap, 10, accuracy: 1, "The space under a card") }
  }

  // MARK: Under a thread

  /// How many briefs the model has asked for.
  @MainActor private func reads(_ app: XCUIApplication) -> Int {
    Int(app.descendants(matching: .any)["fixture.brief-reads"].firstMatch.value as? String ?? "") ?? -1
  }

  /// No brief is read while a thread covers the list, and the list is right when Back shows it again.
  @MainActor func testACoveredListReadsNothing() {
    let app = launch()
    waitForLiveAnswers(app)
    row(app, Self.finished).tap()
    XCTAssertTrue(app.navigationBars.staticTexts[Self.finished].appears(within: 30), "No thread opened")
    // The list is told once the thread has slid over it.
    Thread.sleep(forTimeInterval: 1.5)
    let covered = reads(app)
    XCTAssertGreaterThan(covered, 0)
    post("raise-approval")
    Thread.sleep(forTimeInterval: 2)
    XCTAssertEqual(reads(app), covered, "A brief was read under the thread")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    let raised = card(app, Self.working)
    XCTAssertTrue(raised.appears(within: 30), "The approval raised meanwhile is a card")
    wait("The list did not catch up") {
      reads(app) > covered && raised.label.contains("Wants to run a command.")
    }
    waitForLiveAnswers(app)
    shot(app, "back-from-a-thread")
  }

  /// The same for a list hidden while the window was wide and then narrowed: it is right when the window
  /// is wide again, and when Back shows it.
  @MainActor func testAListHiddenBeforeTheWindowNarrowsReadsNothing() {
    let app = launch()
    waitForLiveAnswers(app)
    post("regular-width")
    XCTAssertTrue(app.buttons["Hide Sidebar"].firstMatch.appears(within: 10), "The window is not wide")
    row(app, Self.finished).tap()
    XCTAssertTrue(app.navigationBars.staticTexts[Self.finished].appears(within: 30), "No thread opened")
    // The thread's own is under the list; the list's is the one further to the right.
    let hide = app.buttons.matching(identifier: "Hide Sidebar").allElementsBoundByIndex
      .max { $0.frame.midX < $1.frame.midX }
    if let hide { tap(app, hide) }
    XCTAssertTrue(card(app, Self.approve).disappears(within: 10), "The list did not hide")
    post("compact-width")
    Thread.sleep(forTimeInterval: 1.5)
    shot(app, "narrowed")
    let covered = reads(app)
    XCTAssertGreaterThan(covered, 0)
    post("raise-approval")
    Thread.sleep(forTimeInterval: 2)
    XCTAssertEqual(reads(app), covered, "A brief was read under the thread")

    post("regular-width")
    wait("A list no longer covered did not catch up") { reads(app) > covered }
    post("compact-width")
    Thread.sleep(forTimeInterval: 1.5)
    let coveredAgain = reads(app)
    post("grow-ask")
    Thread.sleep(forTimeInterval: 2)
    XCTAssertEqual(reads(app), coveredAgain, "A brief was read under the thread, narrowed again")

    app.navigationBars.buttons.element(boundBy: 0).tap()
    let raised = card(app, Self.working)
    XCTAssertTrue(raised.appears(within: 30), "The approval raised meanwhile is a card")
    wait("The list did not catch up") {
      raised.label.contains("Wants to run a command.")
        && card(app, Self.approve).label.contains("signed out")
    }
    waitForLiveAnswers(app)
    shot(app, "back-after-narrowing")
  }

  // MARK: A thread opened at launch

  /// The app launched into `id`, as by a notification's tap: the list is made under the thread, and was
  /// never on screen.
  @MainActor private func launch(into id: String, titled title: String) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = [
      "LAYOUT_SCREEN": "states", "LAYOUT_NOTICE": "healthy", "LAYOUT_OPEN_AT_LAUNCH": id,
    ]
    app.launchQuietly()
    XCTAssertTrue(app.navigationBars.staticTexts[title].appears(within: 60), "No thread opened")
    Thread.sleep(forTimeInterval: 1.5)
    return app
  }

  /// Changes what the approval asks, to `long` or back, and checks that no brief is read for it.
  @MainActor private func assertRests(
    _ app: XCUIApplication, long: Bool, _ when: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let before = reads(app)
    XCTAssertGreaterThanOrEqual(before, 0, "The reads are not counted", file: file, line: line)
    post(long ? "grow-ask" : "shrink-ask")
    Thread.sleep(forTimeInterval: 2)
    XCTAssertEqual(reads(app), before, "A brief was read under the thread, \(when)", file: file, line: line)
  }

  /// Changes what the approval asks, to `long` or back, and checks that its card says so and can be
  /// answered: a list on screen that took itself for a covered one would do neither.
  @MainActor private func assertInFront(
    _ app: XCUIApplication, long: Bool, _ when: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    // Widening the harness's window can hold its main thread for 20 s on a loaded Mac.
    XCTAssertTrue(
      card(app, Self.approve).appears(within: 60), "The list is not shown, \(when)", file: file, line: line)
    post(long ? "grow-ask" : "shrink-ask")
    wait(within: 30, "The list on screen did not follow, \(when)", file: file, line: line) {
      let card = card(app, Self.approve)
      return card.exists && card.label.contains("signed out") == long
    }
    wait(within: 30, "The list on screen cannot be answered, \(when)", file: file, line: line) {
      let allow = button(app, "Allow once")
      return allow.exists && isEnabled(allow)
    }
  }

  @MainActor private func back(_ app: XCUIApplication) {
    app.navigationBars.buttons.element(boundBy: 0).tap()
  }

  /// Opens a thread from the list: one whose row is clear of the "New thread" field under it.
  @MainActor private func openAThread(_ app: XCUIApplication) {
    row(app, Self.working).tap()
    XCTAssertTrue(app.navigationBars.staticTexts[Self.working].appears(within: 30), "No thread opened")
    Thread.sleep(forTimeInterval: 1.5)
  }

  @MainActor func testAListUnderAThreadOpenedAtLaunchRests() {
    let app = launch(into: "thread-4", titled: Self.finished)
    assertRests(app, long: true, "after the launch")
    back(app)
    wait(within: 30, "The list did not catch up") {
      let card = card(app, Self.approve)
      return card.exists && card.label.contains("signed out")
    }
    waitForLiveAnswers(app)
    shot(app, "back-after-launch")
    // Held as it was once the threads were in: held as it was made, Back would show "No threads yet." first.
    let rows = app.descendants(matching: .any)["fixture.first-rows"].firstMatch.value as? String ?? ""
    XCTAssertGreaterThanOrEqual(Int(rows) ?? -1, 6, "Back showed a list without its threads")
    assertInFront(app, long: false, "after the first Back")

    openAThread(app)
    assertRests(app, long: true, "opened from the list")
    back(app)
    assertInFront(app, long: false, "after the second Back")
  }

  /// The window made wide, which shows the list beside the thread, and narrow again, before the first Back
  /// and after it.
  @MainActor func testAListIsInFrontWheneverItShowsAfterALaunchIntoAThread() {
    let app = launch(into: "thread-4", titled: Self.finished)
    post("regular-width")
    assertInFront(app, long: true, "widened over the thread")
    post("compact-width")
    XCTAssertTrue(card(app, Self.approve).disappears(within: 60), "The thread does not cover the list")
    Thread.sleep(forTimeInterval: 1.5)
    assertRests(app, long: false, "narrowed")
    back(app)
    assertInFront(app, long: true, "after Back from a narrowed window")

    post("regular-width")
    assertInFront(app, long: false, "widened from the list")
    post("compact-width")
    assertInFront(app, long: true, "narrowed to the list")
    openAThread(app)
    assertRests(app, long: false, "opened after the widths")
    back(app)
    assertInFront(app, long: true, "at the end")
  }

  /// Back by a swipe, the first one let go early: it shows the list for a moment and covers it again. On a
  /// loaded Mac the system may take that one for Back all the same, and then the list is in front.
  @MainActor func testSwipingBackAfterALaunchIntoAThread() {
    // The first tab, so a swipe is the system's Back.
    let app = launch(into: "thread-1", titled: Self.approve)
    let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 2, dy: 300))
    start.press(
      forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 110, dy: 0)), withVelocity: .slow,
      thenHoldForDuration: 0.5)
    Thread.sleep(forTimeInterval: 1.5)
    if app.navigationBars.staticTexts[Self.approve].exists {
      assertRests(app, long: true, "after a swipe let go")
      swipeBack(app, fromX: 2, y: 300)
    } else {
      assertInFront(app, long: true, "after a swipe let go")
    }
    assertInFront(app, long: false, "after a swipe back")
  }

  /// A time the harness gives in milliseconds.
  @MainActor private func time(_ mark: String, in app: XCUIApplication) throws -> TimeInterval {
    let value = app.descendants(matching: .any)[mark].firstMatch.value as? String ?? ""
    return try XCTUnwrap(Double(value), "\(mark) says no time") / 1000
  }

  /// How many times a card was to ease to another height, by the app and not by its frames.
  @MainActor private func owedGrowths(_ app: XCUIApplication) -> Int {
    Int(app.descendants(matching: .any)["fixture.owed-growths"].firstMatch.value as? String ?? "") ?? -1
  }

  /// A card that asks something longer when Back shows it again has its height at once. The list catches up for
  /// half a second after Back, and a hosted Mac draws the longer ask about a second after it: the harness makes
  /// that time long, and `CalloutEdgeTests` holds the app to the half second.
  @MainActor func testACardGrownUnderAThreadDoesNotEase() throws {
    let app = launch(catchUp: 120)
    waitForLiveAnswers(app)
    row(app, Self.finished).tap()
    XCTAssertTrue(app.navigationBars.staticTexts[Self.finished].appears(within: 30), "No thread opened")
    XCTAssertTrue(card(app, Self.approve).disappears(within: 30), "The thread does not cover the list")
    // Wait until the phone's row has the longer ask, without requiring a covered list to redraw.
    post("grow-ask")
    let count = app.descendants(matching: .any)["fixture.growth-count"].firstMatch
    wait("The longer ask did not reach the phone's row") { count.value as? String == "1" }
    let owed = owedGrowths(app)
    XCTAssertGreaterThanOrEqual(owed, 0, "The growths are not counted")
    let mark = uptime
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(card(app, Self.approve).appears(within: 30))
    wait("The card does not say the longer ask") { card(app, Self.approve).label.contains("signed out") }
    let motion = motion(app, since: mark)
    // A slow app can miss the frame that has the old height, but none has a height between the two.
    XCTAssertEqual(motion.heights.last, 224)
    XCTAssertEqual(motion.heights.filter { $0 != 184 && $0 != 224 }, [], "The card eased")
    XCTAssertEqual(motion.space ?? 0, 10, accuracy: 1, "The space under the card")
    let returned = try time("fixture.list-shown", in: app)
    XCTAssertGreaterThan(returned, mark, "The list did not come back")
    XCTAssertGreaterThan(
      try time("fixture.card-lowered", in: app), returned, "The longer ask was not laid out after Back")
    // A late frame shows an eased height as it shows one taken at once.
    XCTAssertEqual(owedGrowths(app), owed, "The card was to ease")
  }
}
