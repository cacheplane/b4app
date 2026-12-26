import XCTest

/// A thread's error stands over the message field, in the room between the thread's header and the field. On a
/// short iPhone at the largest text size it is taller than that room: it scrolls in it, and the field stays
/// where it is, over the keyboard.
final class ErrorNoticeTests: XCTestCase {
  /// `shorter` is how much shorter than this Simulator the phone is.
  @MainActor private func launch(_ size: String, shorter: Int, extra: [String: String]) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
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
  @MainActor private func failAPick(_ app: XCUIApplication, _ name: String) -> CGRect {
    XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60), name)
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

  /// Drags the notice up until `target` is wholly in `room`, and says whether it got there.
  @MainActor private func reach(_ target: XCUIElement, in room: CGRect, _ app: XCUIApplication) -> Bool {
    let middle = app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: room.midX, dy: room.midY))
    for _ in 0..<12 {
      let frame = settledFrame(target)
      if frame.minY >= room.minY - 0.5, frame.maxY <= room.maxY + 0.5 { return target.isHittable }
      let by = min(max(room.midY - frame.midY, -room.height * 0.45), room.height * 0.45)
      middle.press(
        forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: by)), withVelocity: .slow,
        thenHoldForDuration: 0.1)
    }
    return false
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
    let keyboard = app.keyboards.firstMatch.frame
    let notice = element(app, "error-banner").frame
    let screenshot = shot(app, "error-\(name)")
    XCTAssertEqual(field.maxY, before.maxY, accuracy: 0.5, "\(name): the field stays")
    XCTAssertLessThanOrEqual(app.buttons["send"].frame.maxY, keyboard.minY, "\(name): over the keyboard")
    XCTAssertLessThanOrEqual(notice.maxY, field.minY, "\(name): the notice is over the field")
    XCTAssertGreaterThanOrEqual(
      notice.minY, app.navigationBars.firstMatch.frame.maxY - 0.5, "\(name): under the bar")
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
    // Details open inside the same room.
    XCTAssertTrue(reach(controls[0], in: notice, app), "\(name): Details again")
    controls[0].tap()
    let code = app.staticTexts[remedy ? "endpoint_unavailable" : "not_found"].firstMatch
    XCTAssertTrue(code.appears(within: 10), "\(name): the details")
    XCTAssertTrue(reach(code, in: notice, app), "\(name): the details in \(notice)")
    XCTAssertEqual(
      element(app, "error-banner").frame.height, notice.height, accuracy: 0.5,
      "\(name): no taller with its details open")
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
    let notice = element(app, "error-banner").frame
    _ = shot(app, "error-\(name)-long-draft")
    XCTAssertEqual(field.maxY, bottom, accuracy: 0.5, "\(name): a long draft stays")
    XCTAssertLessThanOrEqual(notice.maxY, field.minY, "\(name): the notice is over a long draft")
    XCTAssertGreaterThanOrEqual(notice.height, 44, "\(name): a control still fits in it")
    XCTAssertTrue(
      reach(app.buttons["recovery-dismiss"], in: notice, app), "\(name): Dismiss over a long draft \(notice)")
  }

  @MainActor func testAnErrorOnAShortPhoneLeavesTheFieldOverTheKeyboard() {
    // 82 pt shorter than this Simulator leaves what a 667 pt phone has between its bar and its keyboard.
    check("AccessibilityXXXL", shorter: 82, remedy: false)
    check("AccessibilityXXXL", shorter: 82, remedy: true)
  }

  /// A new thread has no error notice of its own; the line that its Mac is offline is the one over its field.
  /// It scrolls in the room left, where the headline was, and moves neither the field nor its choices.
  @MainActor func testTheOfflineLineLeavesANewThreadsFieldOverTheKeyboard() {
    let app = launch(
      "AccessibilityXXXL", shorter: 82,
      extra: ["LAYOUT_SCREEN": "new-thread", "LAYOUT_NOTICE": "host-offline"])
    defer { app.terminate() }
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
    let field = settledFrame(element(app, "composer"))
    let keyboard = app.keyboards.firstMatch.frame
    let screenshot = shot(app, "new-thread-offline")
    XCTAssertLessThanOrEqual(
      app.buttons["picker-permission"].frame.maxY, keyboard.minY, "The choices are over the keyboard")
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
      app.buttons["picker-permission"].frame.maxY, keyboard.minY, "And over the keyboard")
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
