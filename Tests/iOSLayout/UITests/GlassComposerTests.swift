import XCTest

/// The iPhone's composer is a Liquid Glass cluster (D-288): a glass ＋ and a glass capsule holding the
/// draft and its round control. The pickers that sat in a row under the field are in the ＋ menu.
final class GlassComposerTests: XCTestCase {
  @MainActor private func launch(_ screen: String, largestText: Bool = false) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": screen, "LAYOUT_NOTICE": "healthy"]
    if largestText {
      app.launchArguments += [
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
      ]
    }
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

  @MainActor func testNewThreadComposerIsAGlassCluster() {
    let app = launch("new-thread")
    XCTAssertTrue(app.navigationBars.staticTexts["New thread"].appears(within: 60))
    let plus = app.buttons["composer-plus"]
    XCTAssertTrue(plus.appears(within: 10))
    XCTAssertTrue(hittable(plus))
    XCTAssertTrue(editor(app).exists)
    XCTAssertFalse(app.descendants(matching: .any)["picker-place"].exists)
    plus.tap()
    let place = app.buttons["menu-place"]
    XCTAssertTrue(place.appears(within: 5), "＋ holds the place")
    XCTAssertEqual(
      place.label, "Environment, No folder",
      "VoiceOver names the item as the row's place, by the draft's choice")
    XCTAssertTrue(item(app, "Permissions").exists)
    XCTAssertTrue(item(app, "Runtime").exists)
    shot(app, "new-thread-menu")
    // Choosing the place (the "Start in" sheet) is `BannerLayoutTests.checkPlaceSheet`'s.
    app.terminate()
  }

  @MainActor func testModelPickerSwitchesBetweenMirroredRuntimes() {
    let app = launch("model-picker")
    defer { app.terminate() }
    XCTAssertTrue(app.navigationBars.staticTexts["New thread"].appears(within: 60))
    let plus = app.buttons["composer-plus"]
    let menu = app.buttons["menu-runtime"]
    XCTAssertTrue(hittable(plus))
    plus.tap()
    for name in ["Fable", "GPT-6.3-Astra"] {
      XCTAssertTrue(hittable(menu))
      menu.tap()
      let option = item(app, name)
      XCTAssertTrue(hittable(option))
      shot(app, "models-\(name)")
      option.tap()
      XCTAssertTrue(hittable(plus))
      plus.tap()
      XCTAssertTrue(menu.appears(within: 5))
      XCTAssertTrue(menu.label.contains(name), menu.label)
    }
  }

  @MainActor func testLargestTextKeepsControlsHittable() {
    let app = launch("detail", largestText: true)
    // The thread, not the new-thread composer that shows while it opens.
    XCTAssertTrue(app.navigationBars.staticTexts["Fix the login bug"].appears(within: 60))
    XCTAssertTrue(app.buttons["composer-plus"].appears(within: 10))
    shot(app, "thread-composer-ax")
    XCTAssertTrue(hittable(app.buttons["composer-plus"]))
    XCTAssertTrue(hittable(app.buttons["send"]))
    app.terminate()
  }
}
