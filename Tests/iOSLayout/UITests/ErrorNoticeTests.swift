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
    app.launch()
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

  /// Fails a pick from the `/` list in the open thread, then closes the list with a letter. Gives the field's
  /// frame before it.
  @MainActor private func failAPick(
    _ app: XCUIApplication, _ name: String, title: String = "Fix the login bug"
  ) -> CGRect {
    XCTAssertTrue(app.navigationBars.staticTexts[title].appears(within: 60), name)
    let field = element(app, "composer")
    XCTAssertTrue(field.appears(within: 10), name)
    field.tap()
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "\(name): the keyboard")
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
      // A long way down goes in long drags, which may end outside the room.
      let far = to < -2 * room.height ? max(to, -240) : -room.height * 0.45
      let by = min(max(to, far), room.height * 0.45)
      middle.press(
        forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: by)), withVelocity: .slow,
        thenHoldForDuration: 0.1)
    }
    return false
  }

  /// Drags `room`'s middle by `distance` over and over, to scroll what is there.
  @MainActor private func drag(_ app: XCUIApplication, in room: CGRect, by distance: CGFloat, times: Int) {
    // It starts inside, however low the room is.
    let from = min(max(room.midY - distance / 2, room.minY + 6), room.maxY - 6)
    let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: room.midX, dy: from))
    for _ in 0..<times {
      start.press(
        forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .slow,
        thenHoldForDuration: 0.1)
    }
  }

  @MainActor private func check(_ size: String, shorter: Int, remedy: Bool) {
    let name = "\(size)-\(shorter)"
    let app = launch(
      size, shorter: shorter,
      extra: remedy
        ? ["LAYOUT_UPDATES_FAIL": "1"]
        : ["LAYOUT_UPDATES_THREAD": "that was removed on another device a while ago"])
    defer { app.terminate() }
    let before = failAPick(app, name)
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
    var controls = [app.buttons["Details"].firstMatch]
    if remedy { controls.append(app.buttons["remediation"]) }
    controls.append(app.buttons["recovery-dismiss"])
    for control in controls {
      XCTAssertTrue(control.exists, "\(name): \(control)")
      XCTAssertGreaterThanOrEqual(control.frame.height, 44, "\(name): \(control.label)")
      XCTAssertTrue(
        reach(control, in: notice, app), "\(name): \(control.label) \(control.frame) in \(notice)")
    }
    _ = shot(app, "error-\(name)-end")
    // Details open inside the same room, from its bottom edge, where nothing under them is in view.
    XCTAssertTrue(reach(controls[0], in: notice, app, atTheEnd: true), "\(name): Details again")
    _ = shot(app, "error-\(name)-before-details")
    controls[0].tap()
    let code = app.staticTexts[remedy ? "endpoint_unavailable" : "not_found"].firstMatch
    XCTAssertTrue(code.appears(within: 10), "\(name): the details")
    let opened = settledFrame(code)
    XCTAssertTrue(
      opened.minY >= notice.minY - 0.5 && min(opened.maxY, opened.minY + 44) <= notice.maxY + 0.5,
      "\(name): the details' first line, \(opened), comes into view in \(notice)")
    _ = shot(app, "error-\(name)-details")
    checkLongDraft(app, bottom: field.maxY, name)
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
    check("AccessibilityXXXL", shorter: 82, remedy: false)
    check("AccessibilityXXXL", shorter: 82, remedy: true)
  }

  /// With no error a long draft at the largest size is as tall as it was before the field came first.
  @MainActor func testALongDraftAloneIsAsTallAsItWas() {
    for shorter in [82, 0] {
      let name = "draft-alone-\(shorter)"
      let app = launch("AccessibilityXXXL", shorter: shorter, extra: [:])
      XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60), name)
      let composer = element(app, "composer")
      composer.tap()
      XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "\(name): the keyboard")
      let empty = settledFrame(composer)
      composer.typeText("a draft of several lines at any size, and then some more of it")
      let field = settledFrame(composer)
      _ = shot(app, name)
      XCTAssertEqual(field.height, 179.7, accuracy: 0.5, "\(name): three lines, as on main at 76f00091")
      XCTAssertEqual(field.maxY, empty.maxY, accuracy: 0.5, "\(name): it grows upward")
      XCTAssertLessThanOrEqual(app.buttons["send"].frame.maxY, keyboardTop(app), "\(name): over the keyboard")
      app.terminate()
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
      extra: ["LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-5", "LAYOUT_UPDATES_FAIL": "1"])
    defer { app.terminate() }
    _ = failAPick(app, name, title: "Draft the release notes")
    _ = settledFrame(element(app, "composer"))
    let screenshot = shot(app, "error-\(name)")
    XCTAssertLessThanOrEqual(
      app.buttons["send"].frame.maxY, keyboardTop(app), "\(name): over the keyboard")
    let room = shown(app, under: app.navigationBars.firstMatch.frame.maxY)
    XCTAssertGreaterThan(room.height, 100, "\(name): a control and a line of its words")
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: room)), 0.02, "\(name): its words are drawn")
    let line = app.staticTexts["A turn is running. What you send joins it."]
    XCTAssertTrue(reach(app.buttons["recovery-dismiss"], in: room, app), "\(name): Dismiss in \(room)")
    drag(app, in: room, by: -room.height * 0.45, times: 6)
    XCTAssertLessThanOrEqual(line.frame.maxY, room.maxY + 0.5, "\(name): the end of the turn's line")
    _ = shot(app, "error-\(name)-end")
  }

  /// An approval waits over the notice: both keep some of the room, and all of each can be scrolled to.
  @MainActor func testAPendingApprovalLeavesTheErrorAndTheField() {
    let name = "approval"
    let app = launch(
      "L", shorter: 82,
      extra: ["LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-1", "LAYOUT_UPDATES_FAIL": "1"])
    defer { app.terminate() }
    _ = failAPick(app, name)
    _ = settledFrame(element(app, "composer"))
    let screenshot = shot(app, "error-\(name)")
    XCTAssertLessThanOrEqual(
      app.buttons["send"].frame.maxY, keyboardTop(app), "\(name): over the keyboard")
    let requests = element(app, "runtime-requests").frame
    XCTAssertGreaterThanOrEqual(
      requests.minY, app.navigationBars.firstMatch.frame.maxY - 0.5, "\(name): the approval is under the bar")
    XCTAssertGreaterThan(requests.height, 70, "\(name): the approval keeps some of the room")
    let room = shown(app, under: requests.maxY)
    XCTAssertGreaterThan(room.height, 70, "\(name): a control and a line of its words")
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: room)), 0.005, "\(name): its words are drawn")
    XCTAssertTrue(reach(app.buttons["recovery-dismiss"], in: room, app), "\(name): Dismiss in \(room)")
    XCTAssertTrue(reach(app.buttons["allow-once"], in: requests, app), "\(name): Allow once in \(requests)")
    _ = shot(app, "error-\(name)-end")
    let command = app.staticTexts["swift test --filter LoginTests"]
    XCTAssertTrue(reach(command, in: requests, app), "\(name): its command in the same list")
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
  /// least: they are in one scroll, the approval first, and so is an error that comes.
  @MainActor func testAnApprovalAtTheLargestSizeLeavesTheField() {
    let name = "largest-approval"
    let app = launch(
      "AccessibilityXXXL", shorter: 82,
      extra: ["LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-1", "LAYOUT_UPDATES_FAIL": "1"])
    defer { app.terminate() }
    XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60), name)
    element(app, "composer").tap()
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "\(name): the keyboard")
    _ = settledFrame(element(app, "composer"))
    _ = shot(app, "error-\(name)-alone")
    let room = overField(app, name)
    let title = app.staticTexts["The agent wants to run a command"]
    XCTAssertEqual(title.frame.minY, room.minY, accuracy: 60, "\(name): the approval's first words first")
    XCTAssertTrue(reach(app.buttons["allow-once"], in: room, app), "\(name): Allow once in \(room)")
    let command = app.staticTexts["swift test --filter LoginTests"]
    drag(app, in: room, by: room.height * 0.45, times: 8)
    XCTAssertLessThan(command.frame.minY, room.maxY, "\(name): the command in \(room)")
    _ = failAPick(app, name)
    let both = overField(app, "\(name) and an error")
    let screenshot = shot(app, "error-\(name)")
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: both)), 0.02, "\(name): the error is seen")
    XCTAssertTrue(reach(app.buttons["recovery-dismiss"], in: both, app), "\(name): Dismiss in \(both)")
    XCTAssertLessThan(
      title.frame.maxY, app.buttons["recovery-dismiss"].frame.minY, "\(name): the approval is first")
    XCTAssertTrue(reach(app.buttons["allow-once"], in: both, app), "\(name): Allow once in \(both)")
    _ = shot(app, "error-\(name)-top")
  }

  /// A phone on its side leaves less than a least height over the field (looked at once there, 104 pt between the
  /// thread's header and the keyboard): the field stays all the same.
  @MainActor func testAnApprovalLeavesTheFieldInTheRoomOfAPhoneOnItsSide() {
    let app = launch(
      "L", shorter: 283,
      extra: [
        "LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-1", "LAYOUT_UPDATES_FAIL": "1",
        "LAYOUT_WIDTH": "",
      ])
    defer { app.terminate() }
    XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60))
    element(app, "composer").tap()
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard")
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
      extra: ["LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-2", "LAYOUT_UPDATES_FAIL": "1"])
    defer { app.terminate() }
    _ = failAPick(app, name, title: "Plan the schema migration")
    let room = overField(app, name)
    let screenshot = shot(app, "error-\(name)")
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: room)), 0.005, "\(name): the error is seen")
    XCTAssertTrue(reach(app.buttons["recovery-dismiss"], in: room, app), "\(name): Dismiss in \(room)")
    XCTAssertTrue(reach(app.buttons["async-question-send"], in: room, app), "\(name): Send in \(room)")
    _ = shot(app, "error-\(name)-send")
    XCTAssertTrue(reach(app.buttons["async-question-hide"], in: room, app), "\(name): Hide in \(room)")
  }

  /// Two approvals in a small room, the first answered at the end of its card.
  @MainActor func testTheNextApprovalIsReadBeforeItCanBeAnswered() {
    answer(0, with: ["swift test --filter LoginTests", "git push --force origin main"], "two-approvals")
  }

  /// Three, the second answered: the first stays where it is, over what is in view.
  @MainActor func testTheApprovalAfterALaterOneIsReadBeforeItCanBeAnswered() {
    answer(
      1,
      with: [
        "swift test --filter LoginTests", "git push --force origin main", "rm -rf ~/Documents/reports",
      ], "three-approvals")
  }

  /// Three, the third answered, with none after it: the list cannot stay there, and the second is read before its
  /// buttons come under the same finger.
  @MainActor func testTheApprovalBeforeTheLastIsReadBeforeItCanBeAnswered() {
    answer(
      2,
      with: [
        "swift test --filter LoginTests", "git push --force origin main", "rm -rf ~/Documents/reports",
      ], "last-of-three")
  }

  /// The third is answered and the owner has gone back to the first when it leaves: nothing moves.
  @MainActor func testTheOwnerStaysWithAnApprovalWhenTheLastOneGoes() {
    let app = launch(
      "L", shorter: 82,
      extra: [
        "LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-1", "LAYOUT_UPDATES_FAIL": "1",
        "LAYOUT_MORE_ASKS": "2", "LAYOUT_ANSWER": "accept-on-signal",
      ])
    defer { app.terminate() }
    _ = failAPick(app, "stays")
    let list = settledFrame(element(app, "runtime-requests"))
    let allows = app.buttons.matching(identifier: "allow-once")
    let last = allows.element(boundBy: 2)
    XCTAssertTrue(reach(last, in: list, app), "The third's Allow once in \(list)")
    wait(
      for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: last)], timeout: 10)
    last.tap()
    XCTAssertTrue(
      app.descendants(matching: .any).matching(identifier: "answer-state").firstMatch.appears(within: 10))
    XCTAssertTrue(reach(allows.element(boundBy: 0), in: list, app), "The first's Allow once in \(list)")
    let first = settledFrame(allows.element(boundBy: 0))
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.sync-answer"), 0)
    XCTAssertTrue(app.staticTexts["rm -rf ~/Documents/reports"].disappears(within: 10))
    XCTAssertEqual(settledFrame(allows.element(boundBy: 0)), first)
    _ = shot(app, "last-of-three-stays")
  }

  /// An approval comes over the question at whose Send answer the owner is, which still waits.
  @MainActor func testAnApprovalOverAQuestionIsReadBeforeItCanBeAnswered() {
    approvalOverAQuestion("ask-over-question", "over-question")
  }

  /// It comes in the same update in which the question goes.
  @MainActor func testAnApprovalForAQuestionIsReadBeforeItCanBeAnswered() {
    approvalOverAQuestion("ask-for-question", "for-question")
  }

  /// An approval and a question are in the one scroll, and another approval comes between them: touches on the point
  /// of Send answer nothing in the second the answers are held for, and what can be answered then has its words in
  /// view.
  @MainActor private func approvalOverAQuestion(_ signal: String, _ prefix: String) {
    for size in ["L", "AccessibilityXXXL"] {
      let name = "\(prefix)-\(size)"
      let app = launch(
        size, shorter: 82,
        extra: [
          "LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-2", "LAYOUT_ASK_WITH_QUESTION": "1",
          "LAYOUT_ANSWER": "accept-only",
        ])
      defer { app.terminate() }
      XCTAssertTrue(app.navigationBars.staticTexts["Plan the schema migration"].appears(within: 60), name)
      element(app, "composer").tap()
      XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "\(name): the keyboard")
      let room = overField(app, name)
      XCTAssertGreaterThan(
        element(app, "runtime-requests").frame.height, 120,
        "\(name): the approval is whole, in the one scroll")
      let send = app.buttons["async-question-send"]
      XCTAssertTrue(reach(send, in: room, app), "\(name): Send answer in \(room)")
      let live = NSPredicate(format: "isEnabled == true")
      wait(for: [expectation(for: live, evaluatedWith: send)], timeout: 30)
      let button = settledFrame(send)
      let point = app.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: button.midX, dy: button.midY))
      _ = shot(app, "\(name)-before")
      XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.\(signal)"), 0)
      let next = app.staticTexts["git push --force origin main"]
      XCTAssertTrue(next.appears(within: 30), "\(name): the next approval")
      point.tap()
      let allow = app.buttons.matching(identifier: "allow-once").element(boundBy: 1)
      wait(for: [expectation(for: live, evaluatedWith: allow)], timeout: 30)
      _ = shot(app, "\(name)-after")
      XCTAssertTrue(next.exists, "\(name): it still waits")
      XCTAssertFalse(element(app, "answer-state").exists, "\(name): the touch answered nothing")
      wordsAreOverTheButtons(app, in: settledFrame(element(app, "over-field")), name)
      XCTAssertTrue(reach(allow, in: room, app), "\(name): it is reached")
      allow.tap()
      XCTAssertTrue(element(app, "answer-state").appears(within: 30), "\(name): and answered then")
    }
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
    XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60), name)
    element(app, "composer").tap()
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "\(name): the keyboard")
    _ = settledFrame(element(app, "composer"))
    let list = settledFrame(element(app, "runtime-requests"))
    let allows = app.buttons.matching(identifier: "allow-once")
    let (first, second) = (allows.element(boundBy: 0), allows.element(boundBy: 1))
    XCTAssertTrue(reach(second, in: list, app), "\(name): the second's Allow once in \(list)")
    drag(app, in: list, by: -list.height * 0.45, times: 2)
    wait(
      for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: second)], timeout: 30)
    let button = settledFrame(second)
    let point = app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: button.midX, dy: button.midY))
    _ = shot(app, "\(name)-before")
    let posted = Date.now
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.end-turn"), 0)
    while Date.now.timeIntervalSince(posted) < 10, first.frame.minY < list.minY {}
    let live = first.isEnabled
    let read = Date.now.timeIntervalSince(posted)
    point.tap()
    let tapped = Date.now.timeIntervalSince(posted)
    XCTContext.runActivity(
      named:
        "\(name): \(first.frame) for \(button), \(live ? "live" : "held") \(read) s after, tapped by \(tapped) s"
    ) { _ in }
    _ = shot(app, "\(name)-after")
    XCTAssertGreaterThanOrEqual(first.frame.minY, list.minY - 30, "\(name): the first is seen")
    // A second from the move, which came after the post.
    if read < 1 { XCTAssertFalse(live, "\(name): held") }
    if tapped < 1 {
      XCTAssertFalse(element(app, "answer-state").exists, "\(name): the touch answered nothing")
    }
    wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: first)], timeout: 30)
  }

  /// Two approvals and a question are in the one scroll, the first in view, when an error comes under them all. The
  /// question was not in view: the way to the error stops at its top, with the error one scroll away.
  @MainActor func testAnErrorShowsNoButtonsWithoutTheirWords() {
    let name = "error-under-three"
    let app = launch(
      "L", shorter: 82,
      extra: [
        "LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-2", "LAYOUT_ASK_WITH_QUESTION": "1",
        "LAYOUT_UPDATES_FAIL": "1",
      ])
    defer { app.terminate() }
    XCTAssertTrue(app.navigationBars.staticTexts["Plan the schema migration"].appears(within: 60), name)
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.ask-over-question"), 0)
    XCTAssertTrue(app.staticTexts["git push --force origin main"].appears(within: 30), "\(name): the second")
    _ = failAPick(app, name, title: "Plan the schema migration")
    let room = overField(app, name)
    _ = shot(app, name)
    wordsAreOverTheButtons(app, in: room, name)
    XCTAssertTrue(reach(app.buttons["recovery-dismiss"], in: room, app), "\(name): Dismiss in \(room)")
  }

  /// The owner is at the end of the one approval when an error comes under it: it is seen.
  @MainActor func testAnErrorIsSeenFromTheEndOfTheOnlyApproval() {
    let name = "error-from-the-end"
    let app = launch(
      "AccessibilityXXXL", shorter: 82,
      extra: ["LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-1", "LAYOUT_UPDATES_FAIL": "1"])
    defer { app.terminate() }
    XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60), name)
    element(app, "composer").tap()
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "\(name): the keyboard")
    let room = overField(app, name)
    XCTAssertTrue(reach(app.buttons["allow-once"], in: room, app), "\(name): Allow once in \(room)")
    _ = failAPick(app, name)
    let after = overField(app, name)
    let screenshot = shot(app, name)
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: after)), 0.02, "\(name): the error is seen")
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

  /// Answers the approval at `index`, and the next one, or the one before it where that was the last, is seen from
  /// its top. Touches still on the same point answer nothing, in the second it is held for or after. In a list of
  /// their own beside an error, and in the one scroll of the largest size.
  @MainActor private func answer(_ index: Int, with commands: [String], _ prefix: String) {
    // Among those that are left.
    let nextIndex = min(index, commands.count - 2)
    for (size, id) in [("L", "runtime-requests"), ("AccessibilityXXXL", "over-field")] {
      let name = "\(prefix)-\(size)"
      let app = launch(
        size, shorter: 82,
        extra: [
          "LAYOUT_SCREEN": "states", "LAYOUT_OPEN_AT_LAUNCH": "thread-1", "LAYOUT_UPDATES_FAIL": "1",
          "LAYOUT_MORE_ASKS": "\(commands.count - 1)", "LAYOUT_ANSWER": "accept-on-signal",
        ])
      defer { app.terminate() }
      if size == "L" {
        _ = failAPick(app, name)
      } else {
        XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60), name)
        element(app, "composer").tap()
        XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "\(name): the keyboard")
        _ = settledFrame(element(app, "composer"))
      }
      let list = settledFrame(element(app, id))
      var allow = app.buttons.matching(identifier: "allow-once").element(boundBy: index)
      XCTAssertTrue(reach(allow, in: list, app), "\(name): its Allow once in \(list)")
      let live = NSPredicate(format: "isEnabled == true")
      wait(for: [expectation(for: live, evaluatedWith: allow)], timeout: 30)
      let button = settledFrame(allow)
      let point = app.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: button.midX, dy: button.midY))
      _ = shot(app, "\(name)-before")
      point.tap()
      let waiting = app.descendants(matching: .any).matching(identifier: "answer-state").firstMatch
      XCTAssertTrue(waiting.appears(within: 10), "\(name): it is answered")
      let answered = app.staticTexts[commands[index]]
      let next = app.staticTexts[commands[index + 1 < commands.count ? index + 1 : nextIndex]]
      XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.sync-answer"), 0)
      XCTAssertTrue(answered.disappears(within: 10), "\(name): it is gone")
      for _ in 0..<3 { point.tap() }
      _ = shot(app, "\(name)-after")
      XCTAssertTrue(next.exists, "\(name): the next still waits")
      XCTAssertFalse(waiting.exists, "\(name): the next is not answered by the same touch")
      allow = app.buttons.matching(identifier: "allow-once").element(boundBy: nextIndex)
      // The hold is over: the same point still answers nothing.
      wait(for: [expectation(for: live, evaluatedWith: allow)], timeout: 30)
      point.tap()
      XCTAssertFalse(waiting.appears(within: 2), "\(name): nor by one after the hold")
      XCTAssertTrue(next.exists, "\(name): the next still waits")
      let title = app.staticTexts.matching(
        NSPredicate(format: "label == 'The agent wants to run a command'")
      ).element(boundBy: nextIndex).frame
      wordsAreOverTheButtons(app, in: list, name)
      if size == "L" {
        XCTAssertGreaterThanOrEqual(title.minY, list.minY - 0.5, "\(name): the next is at its top in \(list)")
        XCTAssertLessThan(title.minY, list.midY, "\(name): the next is at its top in \(list)")
        XCTAssertLessThanOrEqual(
          next.frame.maxY, list.maxY, "\(name): the whole command, \(next.frame), is seen in \(list)")
      }
      XCTAssertTrue(reach(allow, in: list, app), "\(name): it is reached")
      allow.tap()
      XCTAssertTrue(waiting.appears(within: 10) || !next.exists, "\(name): and answered then")
    }
  }

  /// With room for it the notice is whole, the card it always was, right over the field.
  @MainActor func testNothingChangesWhereThereIsRoom() {
    for remedy in [false, true] {
      let name = "room\(remedy ? "-remedy" : "")"
      let app = launch(
        "L", shorter: 0,
        extra: remedy
          ? ["LAYOUT_UPDATES_FAIL": "1"]
          : ["LAYOUT_UPDATES_THREAD": "that was removed on another device a while ago"])
      defer { app.terminate() }
      let before = failAPick(app, name)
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
    }
  }

  /// Opens "Start in" and picks the project, whose Mac is offline, on the new-thread screen.
  @MainActor private func pickTheProject(_ app: XCUIApplication) -> XCUIElement {
    XCTAssertTrue(app.navigationBars.staticTexts["New thread"].appears(within: 60))
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is up")
    _ = settledFrame(app.buttons["picker-place"])
    app.buttons["picker-place"].tap()
    let environment = app.buttons["place-row-project-1"]
    XCTAssertTrue(environment.appears(within: 10))
    environment.tap()
    XCTAssertTrue(environment.disappears(within: 10))
    let notice = element(app, "host-notice")
    XCTAssertTrue(notice.appears(within: 10), "The line")
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is back")
    return notice
  }

  /// A larger size alone takes nothing away: with room for the offline line and the headline, both are there.
  @MainActor func testTheHeadlineStaysWhereThereIsRoom() {
    let app = launch(
      "AccessibilityM", shorter: 0, extra: ["LAYOUT_SCREEN": "new-thread", "LAYOUT_NOTICE": "host-offline"])
    defer { app.terminate() }
    let notice = pickTheProject(app)
    let field = settledFrame(element(app, "composer"))
    _ = shot(app, "new-thread-offline-room")
    let headline = app.staticTexts["Let's get started"]
    XCTAssertTrue(headline.exists, "The headline")
    XCTAssertLessThanOrEqual(notice.frame.maxY, headline.frame.minY)
    XCTAssertLessThanOrEqual(headline.frame.maxY, field.minY)
  }

  /// A phone on its side leaves about this much room (by arithmetic): the default size is short of it too, and
  /// the offline line keeps its words over the field.
  @MainActor func testTheOfflineLineIsReadInTheLeastRoomAtTheDefaultSize() {
    let app = launch(
      "L", shorter: 280,
      extra: ["LAYOUT_SCREEN": "new-thread", "LAYOUT_NOTICE": "host-offline", "LAYOUT_WIDTH": ""])
    defer { app.terminate() }
    let notice = pickTheProject(app)
    let field = settledFrame(element(app, "composer"))
    let screenshot = shot(app, "new-thread-offline-least")
    XCTAssertFalse(app.staticTexts["Let's get started"].exists, "There is no room for the headline")
    XCTAssertLessThanOrEqual(
      app.buttons["picker-permission"].frame.maxY, keyboardTop(app),
      "The choices are over the keyboard")
    // The line's own frame goes on up under the bar: its words are in the last of it, after its dot.
    let line = notice.frame
    let words = CGRect(x: line.minX + 26, y: line.maxY - 34, width: 200, height: 30)
    XCTAssertLessThanOrEqual(line.maxY, field.minY, "The line is over the field")
    XCTAssertGreaterThan(foregroundFraction(cropped(screenshot, to: words)), 0.05, "Its words are drawn")
  }

  /// Why a start did not go through stands under the choices, next to the keyboard: it can be read there.
  @MainActor func testARefusedStartIsReadOverTheKeyboard() {
    let app = launch(
      "AccessibilityXXXL", shorter: 82, extra: ["LAYOUT_SCREEN": "new-thread", "LAYOUT_ANSWER": "refuse"])
    defer { app.terminate() }
    XCTAssertTrue(app.navigationBars.staticTexts["New thread"].appears(within: 60))
    let composer = element(app, "composer")
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is up")
    composer.typeText("Hi")
    _ = settledFrame(composer)
    app.buttons["send"].tap()
    let status = element(app, "new-thread-status")
    XCTAssertTrue(
      app.descendants(matching: .any).matching(
        NSPredicate(format: "identifier == 'new-thread-status' AND label CONTAINS 'not running'")
      ).firstMatch.appears(within: 20), "The reason")
    let field = settledFrame(composer)
    let screenshot = shot(app, "new-thread-refused")
    let keyboard = keyboardTop(app)
    let choices = app.buttons["picker-permission"].frame.maxY
    XCTAssertGreaterThanOrEqual(
      field.minY, app.navigationBars.firstMatch.frame.maxY, "The field is under the bar")
    XCTAssertLessThanOrEqual(app.buttons["send"].frame.maxY, keyboard, "The field is over the keyboard")
    let room = CGRect(x: field.minX, y: choices, width: field.width, height: keyboard - choices)
    XCTAssertGreaterThan(room.height, 60, "Room for a line of it")
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: room)), 0.02, "Its words are drawn")
    XCTAssertGreaterThan(status.frame.height, 90, "All its words, on two lines or more, none cut")
    drag(app, in: room, by: -room.height * 0.45, times: 6)
    XCTAssertLessThanOrEqual(status.frame.maxY, keyboard, "Its end can be scrolled to")
    _ = shot(app, "new-thread-refused-end")
  }

  /// The Mac goes offline as a start fails: the reason, the field and its choices stay, and its line has the rest.
  @MainActor func testARefusedStartOnAMacThatWentOfflineLeavesTheField() {
    let app = launch(
      "AccessibilityXXXL", shorter: 82, extra: ["LAYOUT_SCREEN": "new-thread", "LAYOUT_ANSWER": "refuse"])
    defer { app.terminate() }
    XCTAssertTrue(app.navigationBars.staticTexts["New thread"].appears(within: 60))
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is up")
    _ = settledFrame(app.buttons["picker-place"])
    app.buttons["picker-place"].tap()
    let environment = app.buttons["place-row-project-1"]
    XCTAssertTrue(environment.appears(within: 10))
    environment.tap()
    XCTAssertTrue(environment.disappears(within: 10))
    XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is back")
    let composer = element(app, "composer")
    composer.typeText("Hi")
    _ = settledFrame(composer)
    app.buttons["send"].tap()
    let status = element(app, "new-thread-status")
    XCTAssertTrue(status.appears(within: 20), "The reason")
    _ = settledFrame(composer)
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.mac-offline"), 0)
    XCTAssertTrue(element(app, "host-notice").appears(within: 10), "The line")
    let field = settledFrame(composer)
    let screenshot = shot(app, "new-thread-refused-offline")
    let keyboard = keyboardTop(app)
    let choices = app.buttons["picker-permission"].frame.maxY
    XCTAssertGreaterThanOrEqual(
      field.minY, app.navigationBars.firstMatch.frame.maxY, "The field is under the bar")
    XCTAssertGreaterThan(keyboard - choices, 60, "Room for a line of the reason")
    let room = CGRect(x: field.minX, y: choices, width: field.width, height: keyboard - choices)
    XCTAssertGreaterThan(redFraction(cropped(screenshot, to: room)), 0.02, "Its words are drawn")
    XCTAssertGreaterThan(status.frame.height, 90, "None cut")
    XCTAssertLessThanOrEqual(status.frame.maxY, keyboard, "All its words are over the keyboard")
  }

  /// On a new thread the line over the field is the one that its Mac is offline.
  /// It scrolls in the room left, where the headline was, and moves neither the field nor its choices.
  @MainActor func testTheOfflineLineLeavesANewThreadsFieldOverTheKeyboard() {
    let app = launch(
      "AccessibilityXXXL", shorter: 82,
      extra: ["LAYOUT_SCREEN": "new-thread", "LAYOUT_NOTICE": "host-offline"])
    defer { app.terminate() }
    let notice = pickTheProject(app)
    let field = settledFrame(element(app, "composer"))
    let keyboard = keyboardTop(app)
    let screenshot = shot(app, "new-thread-offline")
    XCTAssertLessThanOrEqual(
      app.buttons["picker-permission"].frame.maxY, keyboard, "The choices are over the keyboard")
    let bar = app.navigationBars.firstMatch.frame.maxY
    let room = CGRect(x: field.minX, y: bar, width: field.width, height: field.minY - bar)
    XCTAssertGreaterThan(room.height, 70, "Room for a line of it and more")
    XCTAssertGreaterThan(foregroundFraction(cropped(screenshot, to: room)), 0.02, "Its words are drawn")
    element(app, "composer").typeText("A draft of several lines at any size")
    _ = settledFrame(app.buttons["send"])
    let draft = settledFrame(element(app, "composer"))
    XCTAssertGreaterThanOrEqual(draft.minY - bar, 70, "The line keeps its room over it")
    XCTAssertLessThanOrEqual(draft.maxY, app.buttons["picker-place"].frame.minY, "The choices are under it")
    XCTAssertLessThanOrEqual(
      app.buttons["picker-permission"].frame.maxY, keyboard, "And over the keyboard")
    _ = shot(app, "new-thread-offline-long-draft")
    element(app, "composer").typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
    _ = settledFrame(element(app, "composer"))
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: room.midX, dy: bar + 30)).tap()
    XCTAssertTrue(app.keyboards.firstMatch.disappears(within: 10), "A tap on it puts the keyboard away")
    _ = settledFrame(element(app, "composer"))
    _ = shot(app, "new-thread-offline-keyboard-down")
    XCTAssertTrue(app.staticTexts["Let's get started"].exists, "The headline is back")
    XCTAssertLessThanOrEqual(notice.frame.maxY, app.staticTexts["Let's get started"].frame.minY)
  }
}
