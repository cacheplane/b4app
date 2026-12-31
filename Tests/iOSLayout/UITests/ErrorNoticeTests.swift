import XCTest
import notify

/// A thread's error stands over the message field, in the room between the thread's header and the field. On a
/// short iPhone at the largest text size it is taller than that room: it scrolls in it, and the field stays
/// where it is, over the keyboard.
final class ErrorNoticeTests: XCTestCase {
  /// `shorter` is how much shorter than this Simulator the phone is.
  @MainActor private func launch(
    _ size: String, shorter: Int, extra: [String: String]
  ) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape {
      XCUIDevice.shared.orientation = .portrait
    }
    let app = XCUIApplication()
    app.launchEnvironment = [
      "LAYOUT_SCREEN": "detail", "LAYOUT_NOTICE": "healthy", "LAYOUT_WIDTH": "375",
      "LAYOUT_SHORTER": "\(shorter)",
    ].merging(extra) { $1 }
    app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory\(size)"]
    app.launchQuietly()
    return app
  }

  @MainActor private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any)[id].firstMatch
  }

  /// The top of what the keyboard covers: its own frame begins under the bar of suggestions.
  @MainActor private func keyboardTop(_ app: XCUIApplication) -> CGFloat {
    let suggestions = app.otherElements["SystemInputAssistantView"].firstMatch
    let keys = app.keyboards.firstMatch.frame.minY
    return suggestions.exists ? min(suggestions.frame.minY, keys) : keys
  }

  @MainActor private func shot(_ app: XCUIApplication, _ name: String) -> XCUIScreenshot {
    let screenshot = app.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    return screenshot
  }

  /// The keyboard over the open thread.
  @MainActor private func openKeyboard(
    _ app: XCUIApplication, _ name: String, title: String = "Fix the login bug"
  ) {
    XCTAssertTrue(app.navigationBars.staticTexts[title].appears(within: 60), name)
    let field = element(app, "composer")
    XCTAssertTrue(field.appears(within: 10), name)
    field.tap()
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "\(name): the keyboard")
  }

  /// Whether the last touch lifted within the second for which the change drawn before it holds the answers. One that
  /// came later, on a busy Mac, or before the change was drawn, was an ordinary press.
  @MainActor private func touchedInTheSecond(_ app: XCUIApplication, _ name: String) -> Bool {
    let after = element(app, "fixture.touch-after").value as? String ?? ""
    XCTContext.runActivity(named: "\(name): touched \(after) s after the change") { _ in }
    return Double(after) ?? 1 < 1
  }

  /// A change of a thread fails: its server did not answer, which has a remedy, or the thread is gone.
  @MainActor private func failAChange(_ app: XCUIApplication, _ name: String, remedy: Bool = true) {
    let signal = remedy ? "change-unanswered" : "change-refused"
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.\(signal)"), 0)
    XCTAssertTrue(element(app, "error-banner").appears(within: 10), "\(name): the notice")
  }

  /// Whether the button can be pressed within 30 s: a docked card's waits a second after a change.
  @MainActor private func isLive(_ button: XCUIElement) -> Bool {
    let deadline = Date.now.addingTimeInterval(30)
    repeat {
      let began = Date.now
      if button.isEnabled { return true }
      pause(afterLookStartedAt: began, atLeast: 0.1)
    } while Date.now < deadline
    return false
  }

  /// Fails a pick from the `/` list in the open thread, then closes the list with a letter. Gives the field's
  /// frame before it.
  @MainActor private func failAPick(_ app: XCUIApplication, _ name: String) -> CGRect {
    openKeyboard(app, name)
    let field = element(app, "composer")
    let before = settledFrame(field)
    // The list opens on a "/" alone in the field: with more after it, both could arrive as one change.
    field.typeText("/")
    XCTAssertTrue(element(app, "slash-completions").appears(within: 10), "\(name): the list")
    field.typeText("perm")
    XCTAssertTrue(app.buttons["slash-choose"].appears(within: 10), name)
    app.buttons["slash-choose"].tap()
    let readOnly = app.buttons.matching(
      NSPredicate(format: "identifier == 'slash-row' AND label BEGINSWITH 'Read only'")
    ).firstMatch
    XCTAssertTrue(readOnly.appears(within: 10), name)
    readOnly.tap()
    XCTAssertTrue(element(app, "error-banner").appears(within: 10), "\(name): the notice")
    field.typeText("a")
    XCTAssertTrue(element(app, "slash-completions").disappears(within: 10), "\(name): the list closes")
    return before
  }

  /// Drags the notice up until `target` is wholly in `room`, at its bottom edge if asked, and says whether it got
  /// there.
  @MainActor private func reach(
    _ target: XCUIElement, in room: CGRect, _ app: XCUIApplication, atTheEnd: Bool = false
  ) -> Bool {
    let middle = app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: room.midX, dy: room.midY))
    for _ in 0..<40 {
      let frame = settledFrame(target)
      if frame.minY >= room.minY - 0.5, frame.maxY <= room.maxY + 0.5,
        !atTheEnd || frame.maxY >= room.maxY - 16
      {
        return target.isHittable
      }
      let to = atTheEnd ? room.maxY - 4 - frame.maxY : room.midY - frame.midY
      // It begins in the room and may end outside it. The first 10 pt of a drag scroll nothing.
      let by = min(max(to + (to < 0 ? -10 : 10), 60 - room.midY), 160)
      middle.press(
        forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: by)), withVelocity: .slow,
        thenHoldForDuration: 0.1)
    }
    return false
  }

  /// Drags `room`'s middle by `distance` over and over, to scroll what is there.
  @MainActor private func drag(_ app: XCUIApplication, in room: CGRect, by distance: CGFloat, times: Int) {
    let start = app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: room.midX, dy: room.midY))
    for _ in 0..<times {
      start.press(
        forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .slow,
        thenHoldForDuration: 0.1)
    }
  }

  /// Drags the same way until `isThere`, and says whether it got there.
  @MainActor private func drag(
    _ app: XCUIApplication, in room: CGRect, by distance: CGFloat, until isThere: () -> Bool
  ) -> Bool {
    for _ in 0..<10 {
      if isThere() { return true }
      drag(app, in: room, by: distance, times: 1)
    }
    return isThere()
  }

  /// With what a thread's error of either kind shows. `before` is the field's frame without it.
  @MainActor private func check(_ app: XCUIApplication, _ name: String, remedy: Bool, before: CGRect) {
    let field = settledFrame(element(app, "composer"))
    let keyboard = keyboardTop(app)
    let notice = shown(app, under: app.navigationBars.firstMatch.frame.maxY)
    let screenshot = shot(app, "error-\(name)")
    XCTAssertEqual(field.maxY, before.maxY, accuracy: 0.5, "\(name): the field stays")
    XCTAssertLessThanOrEqual(app.buttons["send"].frame.maxY, keyboard, "\(name): over the keyboard")
    XCTAssertGreaterThan(notice.height, 100, "\(name): a control and a line of its words")
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: notice)), 0.02, "\(name): its words are drawn")
    // Everything in it can be reached.
    let message = element(app, "recovery-message")
    XCTAssertTrue(message.exists, name)
    let details = app.buttons["Details"].firstMatch
    let controls = [remedy ? app.buttons["remediation"] : details, app.buttons["recovery-dismiss"]]
    for control in controls {
      XCTAssertTrue(control.exists, "\(name): \(control)")
      XCTAssertGreaterThanOrEqual(control.frame.height, 44, "\(name): \(control.label)")
      XCTAssertTrue(
        reach(control, in: notice, app), "\(name): \(control.label) \(control.frame) in \(notice)")
    }
    _ = shot(app, "error-\(name)-end")
    if remedy {
      checkLongDraft(app, bottom: field.maxY, name)
    } else {
      // Details open inside the same room, from its bottom edge, where nothing under them is in view.
      XCTAssertTrue(reach(details, in: notice, app, atTheEnd: true), "\(name): Details again")
      _ = shot(app, "error-\(name)-before-details")
      details.tap()
      let code = app.staticTexts["not_found"].firstMatch
      XCTAssertTrue(code.appears(within: 10), "\(name): the details")
      let opened = settledFrame(code)
      XCTAssertTrue(
        opened.minY >= notice.minY - 0.5 && min(opened.maxY, opened.minY + 44) <= notice.maxY + 0.5,
        "\(name): the details' first line, \(opened), comes into view in \(notice)")
      _ = shot(app, "error-\(name)-details")
      XCTAssertTrue(reach(app.buttons["recovery-dismiss"], in: notice, app), "\(name): Dismiss again")
    }
    app.buttons["recovery-dismiss"].tap()
    XCTAssertTrue(element(app, "error-banner").disappears(within: 10), "\(name): dismissed")
    XCTAssertEqual(settledFrame(element(app, "composer")).maxY, field.maxY, accuracy: 0.5, name)
  }

  /// A draft of more lines than there is room for scrolls: it covers neither the notice nor the keyboard.
  @MainActor private func checkLongDraft(_ app: XCUIApplication, bottom: CGFloat, _ name: String) {
    element(app, "composer").typeText(" draft of several lines at any size")
    let field = settledFrame(element(app, "composer"))
    let notice = shown(app, under: app.navigationBars.firstMatch.frame.maxY)
    _ = shot(app, "error-\(name)-long-draft")
    XCTAssertEqual(field.maxY, bottom, accuracy: 0.5, "\(name): a long draft stays")
    XCTAssertGreaterThan(notice.height, 60, "\(name): a control still fits in it")
    XCTAssertTrue(
      reach(app.buttons["recovery-dismiss"], in: notice, app), "\(name): Dismiss over a long draft \(notice)")
  }

  @MainActor func testAnErrorOnAShortPhoneLeavesTheFieldOverTheKeyboard() {
    // 82 pt shorter than this Simulator leaves what a 667 pt phone has between its bar and its keyboard.
    let app = launch(
      "AccessibilityXXXL", shorter: 82,
      extra: ["LAYOUT_UPDATES_THREAD": "that was removed on another device a while ago"])
    defer { app.terminate() }
    let before = failAPick(app, "gone")
    check(app, "gone", remedy: false, before: before)
    failAChange(app, "unanswered")
    check(app, "unanswered", remedy: true, before: before)
  }

  /// With no error a long draft at the largest size is as tall as it was before the field came first.
  @MainActor func testALongDraftAloneIsAsTallAsItWas() {
    let app = launch("AccessibilityXXXL", shorter: 82, extra: [:])
    defer { app.terminate() }
    openKeyboard(app, "draft-alone")
    let composer = element(app, "composer")
    let empty = settledFrame(composer)
    composer.typeText("a draft of several lines at any size, and then some more of it")
    for shorter in [82, 0] {
      let name = "draft-alone-\(shorter)"
      if shorter == 0 {
        let bar = app.navigationBars.firstMatch
        let top = bar.frame.minY
        XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.full-height"), 0)
        let deadline = Date.now.addingTimeInterval(10)
        while bar.frame.minY > top - 80, Date.now < deadline { pause(afterLookStartedAt: .now, atLeast: 0.1) }
        XCTAssertLessThan(settledFrame(bar).minY, top - 80, "\(name): the shell is taller")
      }
      let field = settledFrame(composer)
      _ = shot(app, name)
      XCTAssertEqual(field.height, 179.7, accuracy: 0.5, "\(name): three lines, as on main at 76f00091")
      XCTAssertEqual(field.maxY, empty.maxY, accuracy: 0.5, "\(name): it grows upward")
      XCTAssertLessThanOrEqual(app.buttons["send"].frame.maxY, keyboardTop(app), "\(name): over the keyboard")
    }
  }

  /// What the notice has of the room between `top` and the field, as drawn.
  @MainActor private func shown(_ app: XCUIApplication, under top: CGFloat) -> CGRect {
    let banner = element(app, "error-banner").frame
    let field = element(app, "composer").frame
    let bottom = min(banner.maxY, field.minY - 8)
    return CGRect(
      x: banner.minX, y: max(banner.minY, top), width: banner.width,
      height: max(0, bottom - max(banner.minY, top)))
  }

  /// A turn's line stands between the notice and the field: neither the field nor the error is lost to it.
  @MainActor func testARunningTurnsLineLeavesTheErrorAndTheField() {
    let name = "running-turn"
    let app = launch(
      "AccessibilityXXXL", shorter: 82,
      extra: ["LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-5"])
    defer { app.terminate() }
    openKeyboard(app, name, title: "Draft the release notes")
    failAChange(app, name)
    _ = settledFrame(element(app, "composer"))
    let screenshot = shot(app, "error-\(name)")
    XCTAssertLessThanOrEqual(
      app.buttons["send"].frame.maxY, keyboardTop(app), "\(name): over the keyboard")
    let room = shown(app, under: app.navigationBars.firstMatch.frame.maxY)
    XCTAssertGreaterThan(room.height, 100, "\(name): a control and a line of its words")
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: room)), 0.02, "\(name): its words are drawn")
    let line = app.staticTexts["A turn is running. What you send joins it."]
    XCTAssertTrue(reach(app.buttons["recovery-dismiss"], in: room, app), "\(name): Dismiss in \(room)")
    XCTAssertTrue(
      drag(app, in: room, by: -200) { line.frame.maxY <= room.maxY + 0.5 },
      "\(name): the end of the turn's line, \(line.frame) in \(room)")
    _ = shot(app, "error-\(name)-end")
  }

  /// The place over the field, as drawn: below the thread's header and above the field.
  @MainActor private func overField(_ app: XCUIApplication, _ name: String) -> CGRect {
    _ = settledFrame(element(app, "composer"))
    XCTAssertLessThanOrEqual(
      app.buttons["send"].frame.maxY, keyboardTop(app), "\(name): over the keyboard")
    let frame = settledFrame(element(app, "over-field"))
    XCTAssertGreaterThanOrEqual(
      frame.minY, app.navigationBars.firstMatch.frame.maxY - 0.5, "\(name): under the bar")
    XCTAssertLessThanOrEqual(frame.maxY, element(app, "composer").frame.minY + 0.5, "\(name): over the field")
    XCTAssertGreaterThan(frame.height, 70, "\(name): a control and a line of words")
    return frame
  }

  /// At the largest size an approval and the line of the turn that waits for it need more than the room, each at its
  /// least: they are in one scroll, the approval first, and so is an error that comes, which is seen from the end of
  /// the approval, its owner at Allow once.
  @MainActor func testAnApprovalAtTheLargestSizeLeavesTheField() {
    let name = "largest-approval"
    let app = launch(
      "AccessibilityXXXL", shorter: 82,
      extra: ["LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-1"])
    defer { app.terminate() }
    openKeyboard(app, name)
    _ = shot(app, "error-\(name)-alone")
    let room = overField(app, name)
    let title = app.staticTexts["The agent wants to run a command"]
    XCTAssertEqual(title.frame.minY, room.minY, accuracy: 60, "\(name): the approval's first words first")
    XCTAssertTrue(reach(app.buttons["allow-once"], in: room, app), "\(name): Allow once in \(room)")
    failAChange(app, name)
    let both = overField(app, "\(name) and an error")
    let screenshot = shot(app, "error-\(name)")
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: both)), 0.02, "\(name): the error is seen")
    XCTAssertTrue(reach(app.buttons["recovery-dismiss"], in: both, app), "\(name): Dismiss in \(both)")
    XCTAssertLessThan(
      title.frame.maxY, app.buttons["recovery-dismiss"].frame.minY, "\(name): the approval is first")
  }

  /// A phone on its side leaves less than a least height over the field (looked at once there, 104 pt between the
  /// thread's header and the keyboard): the field stays all the same.
  @MainActor func testAnApprovalLeavesTheFieldInTheRoomOfAPhoneOnItsSide() {
    let app = launch(
      "L", shorter: 283,
      extra: [
        "LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-1",
        "LAYOUT_WIDTH": "",
      ])
    defer { app.terminate() }
    openKeyboard(app, "approval-least-room")
    _ = settledFrame(element(app, "composer"))
    _ = shot(app, "approval-least-room")
    XCTAssertLessThanOrEqual(
      app.buttons["send"].frame.maxY, keyboardTop(app), "The field is over the keyboard")
    let room = element(app, "over-field").frame
    // Less than Allow once is tall: what does not fit is scrolled to.
    XCTAssertGreaterThan(room.height, 20, "Some of the approval")
    let allow = app.buttons["allow-once"]
    let before = allow.frame.minY
    drag(app, in: room, by: -40, times: 3)
    XCTAssertLessThan(allow.frame.minY, before - 40, "It scrolls")
  }

  /// Codex's question card has a heading of its own: with an error it needs more than the room at the default size.
  @MainActor func testAQuestionAndAnErrorLeaveTheField() {
    let name = "question"
    let app = launch(
      "L", shorter: 82,
      extra: ["LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-2"])
    defer { app.terminate() }
    openKeyboard(app, name, title: "Plan the schema migration")
    failAChange(app, name)
    let room = overField(app, name)
    let screenshot = shot(app, "error-\(name)")
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: room)), 0.005, "\(name): the error is seen")
    XCTAssertTrue(reach(app.buttons["recovery-dismiss"], in: room, app), "\(name): Dismiss in \(room)")
    XCTAssertTrue(reach(app.buttons["async-question-send"], in: room, app), "\(name): Send in \(room)")
    _ = shot(app, "error-\(name)-send")
    XCTAssertTrue(reach(app.buttons["async-question-hide"], in: room, app), "\(name): Hide in \(room)")
  }

  /// Two approvals wait over an error in a small room: both keep some of it, and all of each can be scrolled to. (One
  /// approval has the same room as two.) Then the first is answered at the end of its card. The second is seen from
  /// its top, and touches still on the same point answer nothing, in the second it is held for or after. The other
  /// ways a place is taken are in `DockedAnswerHoldTests`, with the real cards on the Mac.
  @MainActor func testTheNextApprovalIsReadBeforeItCanBeAnswered() {
    let name = "two-approvals"
    let app = launch(
      "L", shorter: 82,
      extra: [
        "LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-1", "LAYOUT_MORE_ASKS": "1",
        "LAYOUT_ANSWER": "accept-on-signal",
      ])
    defer { app.terminate() }
    openKeyboard(app, name)
    failAChange(app, name)
    _ = settledFrame(element(app, "composer"))
    let screenshot = shot(app, "error-\(name)")
    XCTAssertLessThanOrEqual(
      app.buttons["send"].frame.maxY, keyboardTop(app), "\(name): over the keyboard")
    let list = element(app, "runtime-requests").frame
    XCTAssertGreaterThanOrEqual(
      list.minY, app.navigationBars.firstMatch.frame.maxY - 0.5, "\(name): the approvals are under the bar")
    XCTAssertGreaterThan(list.height, 70, "\(name): the approvals keep some of the room")
    let room = shown(app, under: list.maxY)
    XCTAssertGreaterThan(room.height, 70, "\(name): a control and a line of its words")
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: room)), 0.005, "\(name): its words are drawn")
    XCTAssertTrue(reach(app.buttons["recovery-dismiss"], in: room, app), "\(name): Dismiss in \(room)")
    let command = app.staticTexts["swift test --filter LoginTests"]
    XCTAssertTrue(reach(command, in: list, app), "\(name): the first's command in \(list)")
    let allow = app.buttons.matching(identifier: "allow-once").firstMatch
    XCTAssertTrue(reach(allow, in: list, app), "\(name): its Allow once in \(list)")
    XCTAssertTrue(isLive(allow), "\(name): it can be answered")
    let button = settledFrame(allow)
    let point = app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: button.midX, dy: button.midY))
    _ = shot(app, "\(name)-before")
    point.tap()
    let waiting = app.descendants(matching: .any).matching(identifier: "answer-state").firstMatch
    XCTAssertTrue(waiting.appears(within: 10), "\(name): it is answered")
    let next = app.staticTexts["git push --force origin main"]
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.sync-answer"), 0)
    XCTAssertTrue(command.disappears(within: 10), "\(name): it is gone")
    for _ in 0..<3 { point.tap() }
    _ = shot(app, "\(name)-after")
    XCTAssertTrue(next.exists, "\(name): the next still waits")
    XCTAssertFalse(waiting.exists, "\(name): the next is not answered by the same touch")
    // The hold is over: the same point still answers nothing.
    XCTAssertTrue(isLive(allow), "\(name): the next can be answered")
    point.tap()
    XCTAssertFalse(waiting.appears(within: 2), "\(name): nor by one after the hold")
    XCTAssertTrue(next.exists, "\(name): the next still waits")
    let title = app.staticTexts["The agent wants to run a command"].firstMatch.frame
    wordsAreOverTheButtons(app, in: list, name)
    XCTAssertGreaterThanOrEqual(title.minY, list.minY - 0.5, "\(name): the next is at its top in \(list)")
    XCTAssertLessThan(title.minY, list.midY, "\(name): the next is at its top in \(list)")
    XCTAssertLessThanOrEqual(
      next.frame.maxY, list.maxY, "\(name): the whole command, \(next.frame), is seen in \(list)")
    XCTAssertTrue(reach(allow, in: list, app), "\(name): it is reached")
    allow.tap()
    XCTAssertTrue(waiting.appears(within: 10) || !next.exists, "\(name): and answered then")
  }

  /// An approval and a question are in the one scroll, the owner at Send answer, and another approval comes between
  /// them: touches on the point of Send answer nothing in the second the answers are held for, and what can be
  /// answered then has its words in view.
  @MainActor func testAnApprovalOverAQuestionIsReadBeforeItCanBeAnswered() {
    let name = "over-question"
    let app = launch(
      "L", shorter: 82,
      extra: [
        "LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-2", "LAYOUT_ASK_WITH_QUESTION": "1",
        "LAYOUT_ANSWER": "accept-only",
      ])
    defer { app.terminate() }
    openKeyboard(app, name, title: "Plan the schema migration")
    let room = overField(app, name)
    XCTAssertGreaterThan(
      element(app, "runtime-requests").frame.height, 120,
      "\(name): the approval is whole, in the one scroll")
    let send = app.buttons["async-question-send"]
    XCTAssertTrue(reach(send, in: room, app), "\(name): Send answer in \(room)")
    XCTAssertTrue(isLive(send), "\(name): it can be answered")
    let button = settledFrame(send)
    let point = app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: button.midX, dy: button.midY))
    _ = shot(app, "\(name)-before")
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.ask-over-question"), 0)
    // At once: a look first would take most of the second.
    point.tap()
    let next = app.staticTexts["git push --force origin main"]
    XCTAssertTrue(next.appears(within: 30), "\(name): the next approval")
    wordsAreOverTheButtons(app, in: settledFrame(element(app, "over-field")), name)
    _ = shot(app, "\(name)-after")
    guard touchedInTheSecond(app, name) else { return }
    XCTAssertFalse(element(app, "answer-state").exists, "\(name): the touch answered nothing")
    let allow = app.buttons.matching(identifier: "allow-once").element(boundBy: 1)
    XCTAssertTrue(isLive(allow), "\(name): it can be answered")
    XCTAssertTrue(reach(allow, in: room, app), "\(name): it is reached")
    allow.tap()
    XCTAssertTrue(element(app, "answer-state").appears(within: 30), "\(name): and answered then")
  }

  /// The owner is at the second approval's Allow once when the running turn's line under it goes. The list gets that
  /// much more, ends sooner and goes to the first one's top, whose Allow once may be under the same finger: it is
  /// held for a second from then.
  @MainActor func testALineThatGoesPutsNoLiveAnswerUnderTheFinger() {
    let name = "line-goes"
    let app = launch(
      "L", shorter: 82,
      extra: [
        "LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-1", "LAYOUT_MORE_ASKS": "1",
        "LAYOUT_ANSWER": "accept-only",
      ])
    defer { app.terminate() }
    openKeyboard(app, name)
    _ = settledFrame(element(app, "composer"))
    let list = settledFrame(element(app, "runtime-requests"))
    let allows = app.buttons.matching(identifier: "allow-once")
    let (first, second) = (allows.element(boundBy: 0), allows.element(boundBy: 1))
    XCTAssertTrue(reach(second, in: list, app), "\(name): the second's Allow once in \(list)")
    drag(app, in: list, by: -200, times: 1)
    XCTAssertTrue(isLive(second), "\(name): it can be answered")
    let button = settledFrame(second)
    let point = app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: button.midX, dy: button.midY))
    _ = shot(app, "\(name)-before")
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.end-turn"), 0)
    // At once: a look first would take most of the second.
    point.tap()
    let after = settledFrame(first)
    XCTContext.runActivity(named: "\(name): \(after) for \(button)") { _ in }
    _ = shot(app, "\(name)-after")
    XCTAssertGreaterThanOrEqual(after.minY, list.minY - 30, "\(name): the first is seen")
    guard touchedInTheSecond(app, name) else { return }
    XCTAssertFalse(element(app, "answer-state").exists, "\(name): the touch answered nothing")
    XCTAssertTrue(isLive(first), "\(name): then live")
  }

  /// Two approvals and a question are in the one scroll, the first in view, when an error comes under them all. The
  /// question was not in view: the way to the error stops at its top, with the error one scroll away.
  @MainActor func testAnErrorShowsNoButtonsWithoutTheirWords() {
    let name = "error-under-three"
    let app = launch(
      "L", shorter: 82,
      extra: [
        "LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-2", "LAYOUT_ASK_WITH_QUESTION": "1",
      ])
    defer { app.terminate() }
    XCTAssertTrue(app.navigationBars.staticTexts["Plan the schema migration"].appears(within: 60), name)
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.ask-over-question"), 0)
    XCTAssertTrue(app.staticTexts["git push --force origin main"].appears(within: 30), "\(name): the second")
    openKeyboard(app, name, title: "Plan the schema migration")
    failAChange(app, name)
    let room = overField(app, name)
    _ = shot(app, name)
    wordsAreOverTheButtons(app, in: room, name)
    XCTAssertTrue(reach(app.buttons["recovery-dismiss"], in: room, app), "\(name): Dismiss in \(room)")
  }

  /// No button of a request is in `room` with its first words over its edge.
  @MainActor private func wordsAreOverTheButtons(_ app: XCUIApplication, in room: CGRect, _ name: String) {
    let title = NSPredicate(format: "label == 'The agent wants to run a command'")
    let titles = app.staticTexts.matching(title)
    let allows = app.buttons.matching(identifier: "allow-once")
    var requests = (0..<allows.count).map {
      (titles.element(boundBy: $0).frame, allows.element(boundBy: $0).frame)
    }
    let send = app.buttons["async-question-send"]
    if send.exists { requests.append((app.staticTexts["Keep the old column?"].frame, send.frame)) }
    for (words, button) in requests where button.maxY > room.minY + 1 && button.minY < room.maxY - 1 {
      XCTAssertGreaterThanOrEqual(
        words.minY, room.minY - 0.5, "\(name): \(button) in \(room) and its first words, \(words), are not")
    }
  }

  /// With room for it the notice is whole, the card it always was, right over the field.
  @MainActor func testNothingChangesWhereThereIsRoom() {
    let app = launch("L", shorter: 0, extra: [:])
    defer { app.terminate() }
    openKeyboard(app, "room")
    let before = settledFrame(element(app, "composer"))
    for remedy in [false, true] {
      let name = "room\(remedy ? "-remedy" : "")"
      failAChange(app, name, remedy: remedy)
      let field = settledFrame(element(app, "composer"))
      _ = shot(app, "error-\(name)")
      let notice = element(app, "error-banner").frame
      let words = element(app, "recovery-message").frame
      let dismiss = app.buttons["recovery-dismiss"].frame
      XCTContext.runActivity(named: "FRAMES \(name) notice \(notice) words \(words) dismiss \(dismiss)") {
        _ in
      }
      XCTAssertEqual(field.minY, before.minY, accuracy: 0.5, "\(name): the field stays")
      XCTAssertEqual(field.maxY, before.maxY, accuracy: 0.5, "\(name): the field stays")
      // The + is as tall as the field's capsule.
      XCTAssertEqual(
        element(app, "composer-plus").frame.minY - notice.maxY, 8, accuracy: 0.5,
        "\(name): right over the field")
      XCTAssertEqual(words.minY, notice.minY + 12, accuracy: 0.5, "\(name): its first line")
      XCTAssertEqual(dismiss.maxY, notice.maxY - 12, accuracy: 0.5, "\(name): its last control")
      // Details take a touch 44 pt tall, up to what stands over and under them.
      let details = app.buttons["Details"].firstMatch.frame
      app.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: details.midX, dy: details.midY - 20)).tap()
      XCTAssertTrue(
        app.staticTexts[remedy ? "endpoint_unavailable" : "not_found"].firstMatch.appears(within: 10),
        "\(name): the details, by a touch at the edge")
      _ = shot(app, "error-\(name)-details")
      app.buttons["recovery-dismiss"].tap()
      XCTAssertTrue(element(app, "error-banner").disappears(within: 10), "\(name): dismissed")
    }
  }

  /// Opens "Start in" and picks the project on the new-thread screen.
  @MainActor private func pickTheProject(_ app: XCUIApplication) {
    XCTAssertTrue(app.navigationBars["New thread"].appears(within: 60))
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is up")
    // A letter typed and taken back starts the page. (A tap in a field that has the cursor also opens iOS's own
    // paste menu, which the next touch only closes.)
    let composer = element(app, "composer")
    composer.typeText("a")
    composer.typeText(XCUIKeyboardKey.delete.rawValue)
    XCTAssertTrue(app.buttons["picker-place"].appears(within: 10), "The choices are in the field")
    _ = settledFrame(app.buttons["picker-place"])
    app.buttons["picker-place"].tap()
    let environment = app.buttons["place-row-project-1"]
    XCTAssertTrue(environment.appears(within: 10))
    environment.tap()
    XCTAssertTrue(environment.disappears(within: 10))
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is back")
  }

  /// The same with its Mac offline from the start, which the line over the field says.
  @MainActor private func pickTheOfflineProject(_ app: XCUIApplication) -> XCUIElement {
    pickTheProject(app)
    let notice = element(app, "host-notice")
    XCTAssertTrue(notice.appears(within: 10), "The line")
    return notice
  }

  /// The greeting is the screen's title at a larger size too, whole in the bar: only the offline line is over the
  /// field.
  @MainActor func testTheGreetingIsTheTitle() {
    let app = launch(
      "AccessibilityM", shorter: 0, extra: ["LAYOUT_SCREEN": "new-thread", "LAYOUT_NOTICE": "host-offline"])
    defer { app.terminate() }
    let notice = pickTheOfflineProject(app)
    let field = settledFrame(element(app, "composer"))
    _ = shot(app, "new-thread-offline-room")
    let greeting = app.navigationBars.staticTexts["new-thread-greeting"]
    XCTAssertTrue(greeting.exists, "The greeting")
    let bar = app.navigationBars.firstMatch.frame
    XCTAssertTrue(bar.contains(greeting.frame), "\(greeting.frame) in \(bar)")
    XCTAssertGreaterThanOrEqual(greeting.frame.minX, app.navigationBars.buttons.firstMatch.frame.maxX)
    XCTAssertLessThanOrEqual(notice.frame.maxY, field.minY)
  }

  /// A phone on its side leaves about this much room (by arithmetic): the default size is short of it too, and
  /// the offline line keeps its words over the field.
  @MainActor func testTheOfflineLineIsReadInTheLeastRoomAtTheDefaultSize() {
    let app = launch(
      "L", shorter: 280,
      extra: ["LAYOUT_SCREEN": "new-thread", "LAYOUT_NOTICE": "host-offline", "LAYOUT_WIDTH": ""])
    defer { app.terminate() }
    let notice = pickTheOfflineProject(app)
    let field = settledFrame(element(app, "composer"))
    let screenshot = shot(app, "new-thread-offline-least")
    XCTAssertLessThanOrEqual(
      app.buttons["picker-permission"].frame.maxY, keyboardTop(app),
      "The choices are over the keyboard")
    // The line's own frame goes on up under the bar: its words are in the last of it, after its dot.
    let line = notice.frame
    let words = CGRect(x: line.minX + 26, y: line.maxY - 34, width: 200, height: 30)
    XCTAssertLessThanOrEqual(line.maxY, field.minY, "The line is over the field")
    XCTAssertGreaterThan(foregroundFraction(cropped(screenshot, to: words)), 0.05, "Its words are drawn")
  }

  /// Why a start did not go through stands under the choices, next to the keyboard: it can be read there. Then its Mac
  /// goes offline: the reason, the field and its choices stay, and the Mac's line has the rest.
  @MainActor func testARefusedStartIsReadOverTheKeyboard() {
    let app = launch(
      "AccessibilityXXXL", shorter: 82, extra: ["LAYOUT_SCREEN": "new-thread", "LAYOUT_ANSWER": "refuse"])
    defer { app.terminate() }
    pickTheProject(app)
    let composer = element(app, "composer")
    composer.typeText("Hi")
    _ = settledFrame(composer)
    app.buttons["send"].tap()
    let status = element(app, "new-thread-status")
    XCTAssertTrue(
      app.descendants(matching: .any).matching(
        NSPredicate(format: "identifier == 'new-thread-status' AND label CONTAINS 'not running'")
      ).firstMatch.appears(within: 20), "The reason")
    /// The room it has under the choices.
    func check(_ name: String) -> CGRect {
      let field = settledFrame(composer)
      let screenshot = shot(app, name)
      let keyboard = keyboardTop(app)
      let choices = max(app.buttons["picker-permission"].frame.maxY, app.buttons["send"].frame.maxY)
      XCTAssertGreaterThanOrEqual(
        field.minY, app.navigationBars.firstMatch.frame.maxY, "\(name): the field is under the bar")
      XCTAssertLessThanOrEqual(app.buttons["send"].frame.maxY, keyboard, "\(name): over the keyboard")
      let room = CGRect(x: field.minX, y: choices, width: field.width, height: keyboard - choices)
      XCTAssertGreaterThan(room.height, 60, "\(name): room for a line of it")
      XCTAssertGreaterThan(redFraction(cropped(screenshot, to: room)), 0.02, "\(name): its words are drawn")
      XCTAssertGreaterThan(status.frame.height, 90, "\(name): all its words, on two lines or more, none cut")
      return room
    }
    let room = check("new-thread-refused")
    drag(app, in: room, by: -200, times: 2)
    XCTAssertLessThanOrEqual(status.frame.maxY, keyboardTop(app), "Its end can be scrolled to")
    _ = shot(app, "new-thread-refused-end")
    drag(app, in: room, by: 200, times: 2)
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.mac-offline"), 0)
    XCTAssertTrue(element(app, "host-notice").appears(within: 10), "The line")
    _ = check("new-thread-refused-offline")
    XCTAssertLessThanOrEqual(status.frame.maxY, keyboardTop(app), "All its words are over the keyboard")
  }

  /// On a new thread the line over the field is the one that its Mac is offline.
  /// It scrolls in the room left and moves neither the field nor its choices.
  @MainActor func testTheOfflineLineLeavesANewThreadsFieldOverTheKeyboard() {
    let app = launch(
      "AccessibilityXXXL", shorter: 82,
      extra: ["LAYOUT_SCREEN": "new-thread", "LAYOUT_NOTICE": "host-offline"])
    defer { app.terminate() }
    let notice = pickTheOfflineProject(app)
    let field = settledFrame(element(app, "composer"))
    let keyboard = keyboardTop(app)
    let screenshot = shot(app, "new-thread-offline")
    XCTAssertLessThanOrEqual(
      app.buttons["picker-permission"].frame.maxY, keyboard, "The choices are over the keyboard")
    let bar = app.navigationBars.firstMatch.frame.maxY
    let room = CGRect(x: field.minX, y: bar, width: field.width, height: field.minY - bar)
    XCTAssertGreaterThan(room.height, 70, "Room for a line of it and more")
    XCTAssertGreaterThan(foregroundFraction(cropped(screenshot, to: room)), 0.02, "Its words are drawn")
    /// The glass holds a line of the draft and the choices, under the notice.
    func checkGlass(_ step: String) {
      // The notice's own frame is all its words, scrolled or not.
      let shown = app.scrollViews.containing(.any, identifier: "host-notice").firstMatch.frame
      XCTAssertGreaterThanOrEqual(element(app, "composer").frame.minY, shown.maxY - 0.5, step)
      XCTAssertLessThanOrEqual(
        app.buttons["picker-permission"].frame.maxY, app.buttons["send"].frame.maxY + 0.5, step)
    }
    checkGlass("An empty draft")
    element(app, "composer").typeText("A draft of several lines at any size")
    _ = settledFrame(app.buttons["send"])
    let draft = settledFrame(element(app, "composer"))
    XCTAssertGreaterThanOrEqual(draft.minY - bar, 70, "The line keeps its room over it")
    XCTAssertLessThanOrEqual(
      draft.maxY, app.buttons["picker-place"].frame.minY + 1, "The choices are under it")
    XCTAssertLessThanOrEqual(
      app.buttons["picker-permission"].frame.maxY, keyboard, "And over the keyboard")
    _ = shot(app, "new-thread-offline-long-draft")
    checkGlass("A long draft")
    element(app, "composer").typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
    _ = settledFrame(element(app, "composer"))
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: room.midX, dy: bar + 30)).tap()
    XCTAssertTrue(app.keyboards.firstMatch.disappears(within: 10), "A tap on it puts the keyboard away")
    _ = settledFrame(element(app, "composer"))
    _ = shot(app, "new-thread-offline-keyboard-down")
    XCTAssertLessThanOrEqual(notice.frame.maxY, element(app, "composer").frame.minY)
  }
}
