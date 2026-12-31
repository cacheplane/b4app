import XCTest
import notify

/// The iPhone's tab strip (D-288, amended by the Codex async questions design): a glass strip of the
/// open threads under the composer, the one on screen an expanded glass pill (`tab-current`); a tap switches to
/// a tab, a long press closes one, and the strip goes while the keyboard is up.
final class TabStripTests: XCTestCase {
  private let first = ("thread-1", "Fix the login bug")
  private let second = ("thread-2", "Layout thread 02")
  private let third = ("thread-3", "Layout thread 03")

  @MainActor private func launch(largestText: Bool = false, dark: Bool = false) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": "tabs", "LAYOUT_NOTICE": "healthy"]
    if dark { app.launchEnvironment["LAYOUT_DARK"] = "1" }
    if largestText {
      app.launchArguments += [
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
      ]
    }
    app.launchQuietly()
    return app
  }

  @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// Opens a thread from the list, scrolling to its row first, and waits for its title.
  @MainActor private func open(_ app: XCUIApplication, _ thread: (String, String)) {
    let row = app.buttons.matching(identifier: "thread-row")
      .matching(NSPredicate(format: "label CONTAINS %@", thread.1)).firstMatch
    XCTAssertTrue(row.appears(within: 60), "The list shows \(thread.1)")
    // At the largest text the stacked counts leave room for two rows, and a list has rows ready beyond the
    // screen, which a tap would send to the bar or the "New thread" field drawn over them.
    let bar = app.navigationBars.firstMatch
    let field = app.buttons["new-thread-dock"]
    for _ in 0..<6 {
      if row.frame.midY > field.frame.minY {
        app.swipeUp(velocity: .slow)
      } else if row.frame.midY < bar.frame.maxY {
        app.swipeDown(velocity: .slow)
      } else {
        break
      }
    }
    row.tap()
    XCTAssertTrue(app.navigationBars.staticTexts[thread.1].appears(within: 30), "\(thread.1) did not open")
  }

  @MainActor private func back(_ app: XCUIApplication) {
    tapBack(app)
    XCTAssertTrue(app.buttons["new-thread-dock"].appears(within: 30), "Back returns to the list")
  }

  @MainActor private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: id).firstMatch
  }

  @MainActor func testArchivedPageAndNewProtocolApprovalStayAligned() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": "protocol-tabs", "LAYOUT_NOTICE": "healthy"]
    app.launchArguments += [
      "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    app.launchQuietly()
    defer { app.terminate() }
    let title = app.navigationBars.staticTexts[first.1]
    XCTAssertTrue(title.appears(within: 60))
    element(app, "fixture.finish-sync").tap()
    let tab = element(app, "tab-thread-2")
    XCTAssertTrue(tab.appears(within: 10))
    XCTAssertTrue(title.exists)
    tab.tap()
    XCTAssertTrue(app.navigationBars.staticTexts["Review maple"].appears(within: 10))
    let deny = element(app, "deny")
    let warning = app.staticTexts["Saved request. Your Mac must verify access before you can respond."]
    let help = app.staticTexts["Declining answers this request. Stop ends the whole turn."]
    XCTAssertTrue(warning.appears(within: 10))
    let reason = element(app, "runtime-unavailable-reason")
    XCTAssertEqual(reason.label, "Connection inactive.")
    XCTAssertLessThanOrEqual(reason.frame.maxY, app.buttons["composer-plus"].frame.minY + 8)
    XCTAssertTrue(app.buttons["composer-plus"].isHittable)
    XCTAssertTrue(deny.exists && !deny.isEnabled)
    XCTAssertTrue(help.exists)
    XCTAssertLessThanOrEqual(deny.frame.maxY, warning.frame.minY)
    XCTAssertLessThanOrEqual(warning.frame.maxY, help.frame.minY)
  }

  @MainActor func testLargeTabOpensAtLatestAndCanShowEarlier() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment = [
      "LAYOUT_SCREEN": "tab-alert", "LAYOUT_NOTICE": "healthy", "LAYOUT_TAB_LARGE": "1",
      "LAYOUT_TABS": "thread-11,thread-12", "LAYOUT_TAB_DRAFTS": "multiline",
    ]
    app.launchQuietly()
    XCTAssertTrue(element(app, "fixture.tabs-open").appears(within: 60))
    element(app, "tab-thread-11").tap()
    XCTAssertTrue(element(app, "tab-current").wait(for: \.label, toEqual: "Polish", timeout: 10))
    let latest = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Step 99 in thread 11'"))
      .firstMatch
    XCTAssertTrue(latest.appears(within: 10))
    XCTAssertTrue(latest.isHittable)
    XCTAssertTrue(app.navigationBars.staticTexts["Polish"].appears(within: 10))
    let composer = element(app, "composer")
    XCTAssertEqual(composer.value as? String, "Draft 11\nSecond line\nThird line")
    let multilineHeight = composer.frame.height
    XCTAssertTrue(composer.isHittable)
    XCTAssertTrue(app.buttons["send"].isHittable)
    // Offscreen pages can have the same transcript identifier. Drag the visible
    // page and only tap a button in the viewport.
    let earlier = app.buttons.matching(identifier: "show-earlier")
    let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
    let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
    for _ in 0..<6 {
      if earlier.allElementsBoundByIndex.contains(where: { $0.isHittable }) { break }
      from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
    }
    guard let button = earlier.allElementsBoundByIndex.first(where: { $0.isHittable }) else {
      return XCTFail("Show earlier never reached the viewport")
    }
    button.tap()
    XCTAssertTrue(
      app.staticTexts.matching(NSPredicate(format: "label == 'Explain step 70.'")).firstMatch.appears(
        within: 10))
    element(app, "tab-thread-12").tap()
    let last = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Step 99 in thread 12'"))
      .firstMatch
    XCTAssertTrue(last.appears(within: 10))
    XCTAssertTrue(last.isHittable)
    XCTAssertTrue(app.navigationBars.staticTexts["Restore the last draft"].appears(within: 10))
    XCTAssertEqual(composer.value as? String, "Draft 12")
    XCTAssertLessThan(composer.frame.height, multilineHeight)
    XCTAssertTrue(composer.isHittable)
  }

  @MainActor func testNotificationRevealsLeadingAlert() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment = [
      "LAYOUT_SCREEN": "tab-alert", "LAYOUT_NOTICE": "healthy", "LAYOUT_OPEN_ALERT": "1",
    ]
    app.launchQuietly()
    XCTAssertTrue(element(app, "fixture.tabs-open").appears(within: 60))
    let alert = element(app, "tab-current")
    XCTAssertTrue(alert.isSelected)
    XCTAssertEqual(alert.label, "Restore the last draft")
    let short = element(app, "tab-thread-11")
    let long = element(app, "tab-thread-10")
    XCTAssertEqual(short.label, "Polish")
    XCTAssertEqual(long.label, "Investigate slow startup")
    XCTAssertGreaterThanOrEqual(short.frame.width, 80)
    XCTAssertLessThan(short.frame.width, long.frame.width)
    XCTAssertLessThanOrEqual(long.frame.width, 96)
    XCTAssertLessThanOrEqual(alert.frame.width, 164)
    XCTAssertLessThan(element(app, "tab-thread-1").frame.maxX, 0)
    app.buttons["fixture.open-notification"].tap()
    XCTAssertTrue(app.navigationBars.staticTexts[first.1].appears(within: 10))
    XCTAssertTrue(alert.wait(for: \.label, toEqual: first.1, timeout: 5))
    XCTAssertTrue(alert.isHittable)
    XCTAssertGreaterThanOrEqual(alert.frame.minX, 0)
    XCTAssertLessThan(alert.frame.minX, element(app, "tab-thread-2").frame.minX)
    shot(app, "tab-alert-selected")

    // Browsing keeps the approval active. A second notification reveals the same tab again.
    let y = alert.frame.midY / app.frame.height
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: y))
    start.press(
      forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: y)),
      withVelocity: .slow, thenHoldForDuration: 0.2)
    XCTAssertLessThan(alert.frame.maxX, 0)
    XCTAssertTrue(alert.isSelected)
    XCTAssertTrue(app.navigationBars.staticTexts[first.1].exists)
    app.buttons["fixture.open-notification"].tap()
    XCTAssertTrue(alert.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertTrue(alert.isSelected)
    app.terminate()
  }

  @MainActor func testHiddenQuestionLeadsTheStrip() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment = [
      "LAYOUT_SCREEN": "tab-alert", "LAYOUT_NOTICE": "healthy", "LAYOUT_TABS": "thread-3,thread-2",
    ]
    app.launchQuietly()
    XCTAssertTrue(element(app, "fixture.tabs-open").appears(within: 60))
    let hide = app.buttons["async-question-hide"]
    XCTAssertTrue(hide.appears(within: 10))
    hide.tap()
    let alert = app.buttons["tab-alert-question"]
    XCTAssertTrue(alert.appears(within: 10))
    XCTAssertTrue(alert.isHittable)
    XCTAssertLessThan(alert.frame.minX, element(app, "tab-thread-1").frame.minX)
    alert.tap()
    XCTAssertTrue(hide.appears(within: 10))
    XCTAssertTrue(alert.disappears(within: 5))
    app.terminate()
  }

  @MainActor func testStripExpandsTheSelectedTab() {
    let app = launch()
    open(app, first)
    back(app)
    open(app, second)
    back(app)
    open(app, third)

    let strip = element(app, "tab-strip")
    XCTAssertTrue(strip.appears(within: 10), "The strip shows under the composer")
    XCTAssertTrue(element(app, "tab-\(first.0)").exists)
    XCTAssertTrue(element(app, "tab-\(second.0)").exists)
    XCTAssertFalse(element(app, "tab-\(third.0)").exists, "The thread on screen is not a plain tab")
    XCTAssertTrue(element(app, "tab-current").exists, "The thread on screen is the strip's current tab")
    let active = element(app, "tab-current")
    XCTAssertTrue(active.isSelected)
    XCTAssertGreaterThan(active.frame.width, element(app, "tab-\(second.0)").frame.width)
    XCTAssertGreaterThanOrEqual(active.frame.height, 44)
    shot(app, "tab-strip")

    // A tap switches to the tab.
    element(app, "tab-\(first.0)").tap()
    XCTAssertTrue(app.navigationBars.staticTexts[first.1].appears(within: 30), "The tap opens the tab")
    XCTAssertTrue(element(app, "tab-\(third.0)").appears(within: 10), "The thread left is in the strip")
    XCTAssertFalse(element(app, "tab-\(first.0)").exists)

    // A long press offers Close tab.
    element(app, "tab-\(second.0)").press(forDuration: 1)
    let close = app.buttons["Close tab"]
    XCTAssertTrue(close.appears(within: 5), "The long press offers Close tab")
    XCTAssertTrue(app.buttons["Close other tabs"].exists)
    shot(app, "tab-menu")
    close.tap()
    XCTAssertTrue(element(app, "tab-\(second.0)").disappears(within: 10), "The closed tab leaves")
    XCTAssertTrue(element(app, "tab-\(third.0)").exists)

    // Writing hides the strip.
    let editor = app.descendants(matching: .any).matching(
      NSPredicate(
        format: "identifier == 'composer' AND (elementType == %d OR elementType == %d)",
        XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)
    ).firstMatch
    editor.tap()
    XCTAssertTrue(strip.disappears(within: 10), "The strip goes while the keyboard is up")
    shot(app, "tab-strip-keyboard")

    // Dragging the transcript down puts the keyboard away, and the strip comes back.
    let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
    top.press(
      forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)))
    XCTAssertTrue(strip.appears(within: 10), "The strip is back once the keyboard is down")

    // A tap on the thread does the same, with nothing to drag.
    editor.tap()
    XCTAssertTrue(strip.disappears(within: 10), "The strip goes again while the keyboard is up")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
    XCTAssertTrue(strip.appears(within: 10), "A tap on the thread puts the keyboard away")

    // Close other tabs keeps only the pressed tab, on screen: the strip keeps just that tab.
    element(app, "tab-\(third.0)").press(forDuration: 1)
    let closeOthers = app.buttons["Close other tabs"]
    XCTAssertTrue(closeOthers.appears(within: 5), "The long press offers Close other tabs")
    closeOthers.tap()
    XCTAssertTrue(app.navigationBars.staticTexts[third.1].appears(within: 30), "The pressed tab is on screen")
    XCTAssertTrue(element(app, "tab-\(first.0)").disappears(within: 10), "No other tab is left")
    XCTAssertTrue(strip.exists, "The strip stays, with the current tab alone")
    XCTAssertTrue(element(app, "tab-current").exists)
    shot(app, "tab-close-others")
    // The only tab: a swipe left stays, and a swipe right is the system's Back (it is the first tab).
    let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4))
    let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4))
    right.press(forDuration: 0.05, thenDragTo: left, withVelocity: .fast, thenHoldForDuration: 0)
    pause(afterLookStartedAt: .now, atLeast: 1.5)
    XCTAssertTrue(app.navigationBars.staticTexts[third.1].exists, "No tab is right of it")
    swipeBack(app, fromX: app.frame.width * 0.15, y: app.frame.height * 0.4)
    XCTAssertTrue(app.buttons["new-thread-dock"].appears(within: 10), "No tab is left of it")
    app.terminate()
  }

  /// On a new thread the open tabs are under the field and its choices, once the keyboard is down, and what became
  /// of the start is between them.
  @MainActor func testNewThreadShowsTheTabsUnderTheChoices() {
    for dark in [false, true] {
      let app = launch(dark: dark)
      open(app, first)
      back(app)
      app.buttons["new-thread-dock"].tap()
      let permission = app.buttons["picker-permission"]
      let strip = element(app, "tab-strip")
      XCTAssertTrue(app.keyboards.firstMatch.appears(within: 30), "The keyboard is up")
      // A letter typed and taken back starts the page. (A tap in a field that has the cursor also opens iOS's own
      // paste menu, which the next touch only closes.)
      element(app, "composer").typeText("a")
      element(app, "composer").typeText(XCUIKeyboardKey.delete.rawValue)
      XCTAssertTrue(permission.appears(within: 10), "The choices show")
      XCTAssertFalse(strip.exists, "No strip while the keyboard is up")
      notify_post("com.cacheplane.b4app.layout.hide-keyboard")
      XCTAssertTrue(strip.appears(within: 10), "The strip shows once the keyboard is down")
      XCTAssertTrue(app.keyboards.firstMatch.disappears(within: 10))
      XCTAssertTrue(element(app, "tab-\(first.0)").exists)
      for id in ["picker-place", "picker-runtime", "picker-permission"] {
        XCTAssertTrue(app.buttons[id].isHittable, id)
        XCTAssertLessThanOrEqual(app.buttons[id].frame.maxY, strip.frame.minY, id)
      }
      shot(app, dark ? "new-thread-tabs-dark" : "new-thread-tabs-light")
      // The fixture's Mac never answers a start, so it stays "Starting…".
      let editor = element(app, "composer")
      editor.tap()
      editor.typeText("Hello")
      app.buttons["send"].tap()
      let status = element(app, "new-thread-status")
      XCTAssertTrue(status.appears(within: 10), "The start's status shows")
      notify_post("com.cacheplane.b4app.layout.hide-keyboard")
      XCTAssertTrue(strip.appears(within: 10))
      XCTAssertLessThanOrEqual(permission.frame.maxY, status.frame.minY, "The status is under the choices")
      XCTAssertLessThanOrEqual(status.frame.maxY, strip.frame.minY, "and over the tabs")
      shot(app, dark ? "new-thread-starting-dark" : "new-thread-starting-light")
      app.terminate()
    }
  }

  /// A single open thread still shows the strip, with itself as the current tab (so the owner sees
  /// where they are).
  @MainActor func testCurrentTabIsDrawn() {
    let app = launch()
    open(app, first)
    XCTAssertTrue(element(app, "tab-strip").appears(within: 10), "The strip shows with one tab")
    XCTAssertTrue(element(app, "tab-current").exists, "The thread on screen is drawn as the current tab")
    shot(app, "tab-strip-current")
    app.terminate()
  }

  /// A choice in a tab's menu is taken whenever it comes. The strip rests 2.5 s after the finger leaves it,
  /// and dimming under its own open menu it cancelled the touch on the menu's item: nothing happened, and
  /// the menu stayed. The finger here is on the item from before that moment until after it.
  @MainActor func testATabsMenuKeepsATouchAsTheStripWouldRest() {
    let app = launch()
    open(app, first)
    back(app)
    open(app, third)
    element(app, "tab-\(first.0)").press(forDuration: 1)
    let close = app.buttons["Close tab"]
    XCTAssertTrue(close.appears(within: 5), "The long press offers Close tab")
    close.press(forDuration: 2.5)
    XCTAssertTrue(close.disappears(within: 5), "The menu took the choice")
    XCTAssertTrue(element(app, "tab-\(first.0)").disappears(within: 10), "The closed tab leaves")
    app.terminate()
  }

  /// The other way to use the menu: hold the tab, slide to an item without lifting, and let go there. The
  /// finger rests on the item from before SwiftUI's own menu drew itself again, about 1.75 s after the tab
  /// was touched, until after it: a finger down then was dropped, and the menu stayed. Only a menu opened
  /// for the first time since the launch dropped a slide here, so the item is measured in a launch before.
  @MainActor func testSlidingToATabsMenuItemTakesIt() {
    var item = CGRect.null
    for slides in [false, true] {
      let app = launch()
      open(app, first)
      back(app)
      open(app, third)
      let tab = element(app, "tab-\(first.0)")
      let close = app.buttons["Close tab"]
      if slides {
        let end = app.coordinate(withNormalizedOffset: .zero)
          .withOffset(CGVector(dx: item.midX, dy: item.midY))
        tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
          .press(forDuration: 1, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 1.5)
        XCTAssertTrue(close.disappears(within: 5), "The menu took the choice")
        XCTAssertTrue(tab.disappears(within: 10), "The closed tab leaves")
        XCTAssertEqual(
          element(app, "tab-current").label, third.1, "Close tab was taken, not one of the items beside it")
      } else {
        tab.press(forDuration: 1)
        XCTAssertTrue(close.appears(within: 5), "The long press offers Close tab")
        item = settledFrame(close)
      }
      app.terminate()
    }
  }

  /// Closing a tab left of the one on screen leaves that thread's page on screen, and a swipe right
  /// still reaches the tab now on its left.
  @MainActor func testClosingATabToTheLeftKeepsThePage() {
    let app = launch()
    open(app, first)
    back(app)
    open(app, second)
    back(app)
    open(app, third)
    let answer = app.staticTexts.matching(
      NSPredicate(format: "label BEGINSWITH 'Long answer, paragraph 24:'")
    )
    .firstMatch
    XCTAssertTrue(answer.appears(within: 10), "The third thread's transcript shows")

    element(app, "tab-\(first.0)").press(forDuration: 1)
    let close = app.buttons["Close tab"]
    XCTAssertTrue(close.appears(within: 5), "The long press offers Close tab")
    pause(afterLookStartedAt: .now, atLeast: 1)
    close.tap()
    XCTAssertTrue(element(app, "tab-\(first.0)").disappears(within: 10), "The closed tab leaves")
    pause(afterLookStartedAt: .now, atLeast: 1)
    XCTAssertTrue(app.navigationBars.staticTexts[third.1].exists, "The third thread stays on screen")
    XCTAssertTrue(answer.isHittable, "The third thread's page is the one on screen")
    shot(app, "tab-closed-left")

    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.4))
    start.press(
      forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4)),
      withVelocity: .fast, thenHoldForDuration: 0)
    XCTAssertTrue(
      app.navigationBars.staticTexts[second.1].appears(within: 10), "A swipe right reaches the second tab")
    app.terminate()
  }

  /// Over a long transcript the composer and the strip stay where they are and stay pressable while
  /// the text scrolls under them, light and dark; the captures show the soft scroll edge behind them.
  @MainActor func testGlassOverALongTranscript() {
    for dark in [false, true] {
      let app = launch(dark: dark)
      open(app, first)
      back(app)
      open(app, third)
      let latest = app.staticTexts.matching(
        NSPredicate(format: "label BEGINSWITH 'Long answer, paragraph 24:'")
      )
      .firstMatch
      XCTAssertTrue(latest.appears(within: 10), "The long transcript shows")
      let composer = element(app, "composer-plus").frame
      let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
      from.press(
        forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)),
        withVelocity: .slow, thenHoldForDuration: 0.2)
      pause(afterLookStartedAt: .now, atLeast: 1)
      shot(app, dark ? "long-dark" : "long-light")
      XCTAssertEqual(element(app, "composer-plus").frame, composer, "The composer stays put")
      let tab = element(app, "tab-\(first.0)")
      XCTAssertTrue(tab.isHittable, "The strip's tab is pressable over the transcript")
      tab.tap()
      XCTAssertTrue(app.navigationBars.staticTexts[first.1].appears(within: 10), "The tab opens")
      app.terminate()
    }
  }

  /// At the largest text size the strip's text stops growing at the composer's cap, and a tab is wide
  /// enough to read and can be tapped.
  @MainActor func testStripAtTheLargestText() {
    let app = launch(largestText: true)
    open(app, first)
    back(app)
    open(app, second)
    back(app)
    open(app, third)
    let strip = element(app, "tab-strip")
    XCTAssertTrue(strip.appears(within: 10), "The strip shows")
    let nearest = element(app, "tab-\(second.0)")
    XCTAssertTrue(nearest.exists)
    XCTAssertTrue(nearest.isHittable, "The tab beside the current tab can be tapped")
    XCTAssertGreaterThan(nearest.frame.width, 150, "The tab's title has room to be read")
    XCTAssertLessThan(
      nearest.frame.width, strip.frame.width - 60,
      "A tab leaves room in the strip: its width follows the strip's capped text size")
    let current = element(app, "tab-current")
    XCTAssertTrue(current.exists)
    XCTAssertGreaterThanOrEqual(current.frame.minX, strip.frame.minX, "The current tab is inside the strip")
    XCTAssertLessThanOrEqual(current.frame.maxX, strip.frame.maxX, "The current tab shows whole")
    shot(app, "tab-strip-largest-text")
    nearest.tap()
    XCTAssertTrue(app.navigationBars.staticTexts[second.1].appears(within: 30), "The tap opens the tab")
    let other = element(app, "tab-\(first.0)")
    // The title changes before the strip is drawn again for the new thread: a look 0.1 s after the
    // title found no first tab (run 49438235684), so the strip is waited for, not looked at once.
    XCTAssertTrue(other.appears(within: 10), "The strip holds the first tab")
    XCTAssertTrue(element(app, "tab-current").isSelected)
    XCTAssertGreaterThan(other.frame.width, 150, "The first tab's title has room to be read")
    shot(app, "tab-strip-largest-text-middle")
    app.terminate()
  }
}
