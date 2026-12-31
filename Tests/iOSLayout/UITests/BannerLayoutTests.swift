import UIKit
import XCTest

final class BannerLayoutTests: XCTestCase {
  /// The app the test launched last, whose accessibility tree goes with any failure.
  @MainActor private var launched: XCUIApplication?

  /// Every failure carries the app's accessibility tree as it was then. Each check used to attach the
  /// tree whether or not anything failed, one more full snapshot of the app per check. Reading the
  /// tree can fail in turn (a stalled Simulator); that failure is recorded without a tree.
  override func record(_ issue: XCTIssue) {
    var issue = issue
    // XCTest records an assertion's failure on the thread that made it: the main thread here.
    nonisolated(unsafe) let test = self
    let tree = Thread.isMainThread ? MainActor.assumeIsolated { test.treeForFailure() } : nil
    if let tree {
      let attachment = XCTAttachment(string: tree)
      attachment.name = "accessibility-at-failure"
      attachment.lifetime = .keepAlways
      issue.add(attachment)
    }
    super.record(issue)
  }
  @MainActor private var readingTree = false

  @MainActor private func treeForFailure() -> String? {
    guard !readingTree, let launched, launched.state == .runningForeground else { return nil }
    readingTree = true
    defer { readingTree = false }
    return launched.debugDescription
  }

  @MainActor
  func launch(_ screen: String, notice: String = "sync", holdThreadOpen: Bool = false) -> XCUIApplication {
    continueAfterFailure = false
    // Only from landscape, where the landscape journey can leave it. Asking for the orientation the
    // device has waits for a change that may never be confirmed (main acef750, run 43534874181, the
    // run's first launch straight after the Simulator booted), and a fresh Simulator is upright.
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": screen, "LAYOUT_NOTICE": notice]
    if holdThreadOpen { app.launchEnvironment["LAYOUT_HOLD_THREAD_OPEN"] = "1" }
    app.launchQuietly()
    launched = app
    return app
  }

  /// `scrolled` is a list whose counts have gone up under the bar.
  @MainActor
  func checkLayout(
    _ app: XCUIApplication, screen: String, hasBanner: Bool = true, scrolled: Bool = false
  ) {
    // Settle on the screen before judging its banner. A detail launch shows the list and then pushes
    // the thread, and mid-push a banner exists in accessibility before it is hittable; one snapshot
    // taken then misreads the settled screen. The list draws no title: its counts say it is there, and
    // once they are scrolled away the "New thread" field does.
    let isList = !["detail", "new-thread"].contains(screen)
    let title = screen == "detail" ? "Fix the login bug" : screen == "new-thread" ? "New thread" : "The list"
    let heading =
      !isList
      ? app.navigationBars.staticTexts[title].firstMatch
      : app.descendants(matching: .any)[scrolled ? "new-thread-dock" : "sidebar-tile-needYou"].firstMatch
    // Slow CI app/Simulator startup can stall accessibility queries beyond ten seconds while the
    // requested detail is still opening. Wait for that screen before judging layout; every
    // rendered-title, banner and control assertion below remains required.
    XCTAssertTrue(heading.appears(within: 60), "\(title) is not shown")
    let banners = app.descendants(matching: .any).matching(identifier: "sync.banner")
    let banner = hasBanner ? waitForVisible(banners) : visible(banners)
    XCTAssertEqual(
      banner != nil, hasBanner,
      "BANNERS:\n"
        + banners.allElementsBoundByIndex.map {
          "\($0.elementType) \($0.frame) hittable=\($0.isHittable) \($0.label)"
        }
        .joined(separator: "\n"))
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = screen
    shot.lifetime = .keepAlways
    add(shot)
    // Compare every control against the same banner after this transition settles.
    let bounds = banner.map { contentFrame($0) }
    let titleFrame = heading.frame
    XCTAssertGreaterThan(titleFrame.height, 0)
    if isList {
      if let bounds, !scrolled {
        XCTAssertLessThanOrEqual(bounds.maxY, titleFrame.minY, "Banner covers the counts")
      }
      XCTAssertTrue(app.buttons["sidebar-more"].isHittable)
      XCTAssertTrue(app.buttons["list-search"].isHittable)
      XCTAssertTrue(app.buttons["profile-button"].isHittable)
      XCTAssertTrue(app.buttons["new-thread-dock"].exists)
    } else {
      let titleImage = heading.screenshot()
      let titleShot = XCTAttachment(screenshot: titleImage)
      titleShot.name = "\(screen)-title"
      titleShot.lifetime = .keepAlways
      add(titleShot)
      XCTAssertGreaterThan(
        foregroundFraction(titleImage.image), 0.01,
        "The navigation title exists in accessibility but its text is not drawn")
      if let bounds {
        XCTAssertLessThanOrEqual(
          titleFrame.maxY, bounds.minY, "Banner covers \(title)")
      }
    }
    if let bounds {
      for button in app.navigationBars.buttons.allElementsBoundByIndex {
        XCTAssertFalse(
          button.frame.intersects(bounds), "Banner covers \(button.identifier)")
      }
    }
  }

  /// The first element of `query` that is drawn and hittable, waiting up to `timeout` for one.
  /// Existence alone does not show that a navigation transition has finished.
  @MainActor
  func waitForVisible(_ query: XCUIElementQuery, timeout: TimeInterval = 10) -> XCUIElement? {
    let deadline = Date.now.addingTimeInterval(timeout)
    repeat {
      let began = Date.now
      if let shown = visible(query) { return shown }
      pause(afterLookStartedAt: began, atLeast: 0.25)
    } while Date.now < deadline
    // One look after the deadline. A look is a snapshot of the app, and on a stalled runner one took
    // 18 s and reported the app as it was when the look began: the wait ended after two looks with
    // the element on screen (main c15be6d, run 43563885132). The element must still be drawn and
    // hittable; a slow look no longer ends the wait on its own.
    return visible(query)
  }

  @MainActor
  func visible(_ query: XCUIElementQuery) -> XCUIElement? {
    query.allElementsBoundByIndex.first { $0.exists && $0.frame.height > 0 && $0.isHittable }
  }

  // A safe-area background's combined accessibility frame may extend all the way to y=0, even
  // though its text and controls are below the navigation bar. Judge those actual contents.
  @MainActor
  func contentFrame(_ element: XCUIElement) -> CGRect {
    let contents =
      element.descendants(matching: .staticText).allElementsBoundByIndex
      + element.descendants(matching: .button).allElementsBoundByIndex
    let frames = contents.filter { $0.isHittable }.map(\.frame).filter { $0.height > 0 }
    return frames.isEmpty ? element.frame : frames.reduce(CGRect.null) { $0.union($1) }
  }

  /// The composer's glass: in a thread the ＋ at the page's 16 pt gutter and the capsule after it, with no
  /// row of choices; on a new thread no ＋, the capsule at the gutter, and once started the choices in it. Either way
  /// the draft is 16 pt into the capsule and Send at its trailing end.
  @MainActor
  func checkComposerAlignment(_ app: XCUIApplication, plus hasPlus: Bool) {
    let editor = app.textFields["composer"]
    XCTAssertTrue(editor.appears(within: 5))
    let plus = app.buttons["composer-plus"]
    let place = app.buttons["picker-place"]
    if hasPlus {
      XCTAssertTrue(plus.isHittable)
      XCTAssertEqual(plus.frame.minX, 16, accuracy: 0.5, "The ＋ uses the page gutter")
      XCTAssertEqual(
        editor.frame.minX, plus.frame.maxX + 8 + 16, accuracy: 0.5, "Draft text is 16 pt into the capsule")
      XCTAssertFalse(place.exists)
    } else {
      XCTAssertFalse(plus.exists, "The choices have no ＋")
      // A new thread takes the cursor as it opens, and the keyboard carries the choices up. XCTest fails a
      // test that asks whether a moving element can be hit, so they are at rest first.
      XCTAssertTrue(app.keyboards.firstMatch.appears(within: 10), "The keyboard is up")
      // A letter typed and taken back starts the page. (A tap in a field that has the cursor also opens iOS's own
      // paste menu, which the next touch only closes.)
      editor.typeText("a")
      editor.typeText(XCUIKeyboardKey.delete.rawValue)
      XCTAssertTrue(place.appears(within: 10), "The choices are in the field")
      _ = settledFrame(place)
      XCTAssertEqual(editor.frame.minX, 32, accuracy: 0.5, "Draft text is 16 pt into the capsule")
      XCTAssertTrue(place.isHittable)
      // The target reaches 8 pt past its icon, which starts under the draft's text.
      XCTAssertEqual(place.frame.minX, 24, accuracy: 0.5, "The folder starts under the draft's text")
      XCTAssertLessThanOrEqual(
        app.buttons["picker-permission"].frame.maxX, app.buttons["send"].frame.minX + 0.5,
        "The permission ends before Send")
    }
    // Send's frame is its 44 pt target, which reaches the capsule's edge: the circle is 6 pt inside it.
    let send = app.buttons["send"]
    XCTAssertEqual(app.frame.maxX - send.frame.maxX, 16, accuracy: 0.5, "Send ends at the capsule's edge")
  }

  /// The folder opens the "Start in" sheet (D-209): the environment, then "No folder" (checked, the
  /// fresh default), and no "Choose folder…". Choosing the environment closes it and names it in the row.
  @MainActor
  func checkPlaceSheet(_ app: XCUIApplication) {
    let place = app.buttons["picker-place"]
    XCTAssertEqual(place.label, "Folder")
    XCTAssertEqual(place.value as? String, "No folder")
    place.tap()
    let sheet = app.descendants(matching: .any).matching(identifier: "place-sheet").firstMatch
    XCTAssertTrue(sheet.appears(within: 5), "The folder opens the Start in sheet")
    XCTAssertTrue(app.navigationBars["Start in"].exists)
    let environment = app.buttons["place-row-project-1"]
    XCTAssertTrue(environment.exists)
    XCTAssertTrue(app.buttons["no-folder"].isSelected)
    XCTAssertFalse(app.buttons["choose-folder"].exists)
    environment.tap()
    XCTAssertTrue(sheet.disappears(within: 5), "Choosing closes the sheet")
    XCTAssertTrue(place.appears(within: 5))
    XCTAssertEqual(place.value as? String, "Layout environment")
  }
}
