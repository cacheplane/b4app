import XCTest
import notify

/// The iPhone's Background page: the capsule that leads the thread's ⋯ menu and pushes it, its tiles
/// in two columns, Stop and Stop all, Back to the thread from any tab, and a task notification's open.
/// The `background` screen opens thread-1 (tabs thread-1, thread-2, thread-3) with three task rows: two
/// running, one failed.
final class BackgroundPageTests: XCTestCase {
  /// Thread-1, whose id on these screens is as long as a real one (`LayoutApp.backgroundThread`).
  private let first = ("4F6B1C52-8D3E-4A97-B0C5-2E71D9A6F384", "Fix the login bug")
  private let second = ("thread-2", "Layout thread 02")
  private let third = ("thread-3", "Layout thread 03")

  @MainActor private func launch(
    screen: String = "background", notice: String = "healthy", tabs: String? = nil,
    largestText: Bool = false, reduceMotion: Bool = false
  ) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": screen, "LAYOUT_NOTICE": notice]
    if let tabs { app.launchEnvironment["LAYOUT_TABS"] = tabs }
    if reduceMotion { app.launchEnvironment["LAYOUT_REDUCE_MOTION"] = "1" }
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

  @MainActor private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
    app.descendants(matching: .any).matching(identifier: id).firstMatch
  }

  @MainActor private func title(_ app: XCUIApplication, _ thread: (String, String)) -> XCUIElement {
    app.navigationBars.staticTexts[thread.1]
  }

  @MainActor private func pageTitle(_ app: XCUIApplication) -> XCUIElement {
    app.navigationBars.staticTexts["Background"]
  }

  @MainActor private func capsule(_ app: XCUIApplication) -> XCUIElement {
    element(app, "background-capsule")
  }

  /// The page's tiles, in the page's order: the running ones by start, then the ended.
  @MainActor private func tiles(_ app: XCUIApplication) -> [XCUIElement] {
    app.descendants(matching: .any).matching(identifier: "background-task-tile").allElementsBoundByIndex
  }

  /// Waits for the screen's tabs to be open, then for thread-1 on screen with its rows read (its
  /// capsule shows).
  @MainActor private func waitForThread(_ app: XCUIApplication) {
    XCTAssertTrue(element(app, "fixture.tabs-open").appears(within: 60), "The fixture's tabs are open")
    XCTAssertTrue(title(app, first).appears(within: 60), "Thread-1 is open")
    XCTAssertTrue(capsule(app).appears(within: 30), "Thread-1's capsule shows")
  }

  /// Taps the capsule and waits for the page.
  @MainActor private func push(_ app: XCUIApplication) {
    XCTAssertTrue(capsule(app).appears(within: 30))
    capsule(app).tap()
    XCTAssertTrue(pageTitle(app).appears(within: 10), "The capsule pushes the Background page")
    XCTAssertTrue(element(app, "background-page").appears(within: 10), "The page's tiles show")
  }

  @MainActor private func tapBack(_ app: XCUIApplication) {
    // The bar on screen: the page's, or the thread's under it; never a hidden outer bar.
    let bar = pageTitle(app).exists ? app.navigationBars["Background"] : app.navigationBars[first.1]
    WorkspaceLayoutTests.tapBack(app, bar.buttons["BackButton"].firstMatch)
  }

  /// Back from the page lands on thread-1, not the list or another tab.
  @MainActor private func onThread(_ app: XCUIApplication, _ message: String) {
    XCTAssertTrue(title(app, first).appears(within: 10), message)
    XCTAssertTrue(pageTitle(app).disappears(within: 10), "The page is gone")
    XCTAssertFalse(title(app, second).exists, "Not the neighbouring tab")
    XCTAssertFalse(app.buttons["new-thread-dock"].exists, "Not the list")
  }

  /// Whether the element's accessibility value is `value` within `timeout`.
  @MainActor private func value(
    of element: XCUIElement, is value: String, within timeout: TimeInterval = 10
  ) -> Bool {
    let deadline = Date.now.addingTimeInterval(timeout)
    repeat {
      let began = Date.now
      if element.exists, element.value as? String == value { return true }
      pause(afterLookStartedAt: began, atLeast: 0.1)
    } while Date.now < deadline
    return element.exists && element.value as? String == value
  }

  /// Taps a running tile's Stop: the tile is one accessibility element (Stop is its action), so the
  /// tap lands on the middle of Stop's 44 pt iOS target in its top trailing corner. The card's
  /// `LLA.Metrics.tilePadding` (12) less the target's `padding(-7)` puts the target 5 pt inside the
  /// card's edges (`BackgroundTaskTile.stopControl`), so its middle is 5 + 22 = 27 pt in.
  @MainActor private func tapStop(on tile: XCUIElement) {
    tile.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: tile.frame.width - 27, dy: 27))
      .tap()
  }

  /// The page's title is drawn (its own pixels, not only an accessibility frame: an obscured title is
  /// still exposed), and its subtitle names the thread in the page's bar. The title is inline (D-310),
  /// so there is no large row to check.
  @MainActor private func assertPageTitle(_ app: XCUIApplication, _ name: String) {
    let heading = pageTitle(app)
    XCTAssertTrue(heading.appears(within: 10))
    let image = heading.screenshot()
    let attachment = XCTAttachment(screenshot: image)
    attachment.name = "\(name)-title"
    attachment.lifetime = .keepAlways
    add(attachment)
    XCTAssertGreaterThan(foregroundFraction(image.image), 0.01, "The title is drawn")
    let bar = app.navigationBars["Background"]
    let subtitle = bar.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", first.1)).firstMatch
    XCTAssertTrue(subtitle.exists, "The subtitle names the thread in the page's bar")
  }

  @MainActor func testCapsuleLeadsTheMenuAndPushesThePage() {
    let app = launch()
    waitForThread(app)
    let capsule = capsule(app)
    let menu = element(app, "thread-actions")
    XCTAssertTrue(capsule.isHittable, "The capsule can be hit")
    XCTAssertTrue(menu.exists)
    XCTAssertLessThanOrEqual(capsule.frame.maxX, menu.frame.minX, "The capsule leads the ⋯ menu")
    XCTAssertTrue(value(of: capsule, is: "A task failed"), "A failure comes first")
    shot(app, "background-capsule")

    capsule.tap()
    XCTAssertTrue(pageTitle(app).appears(within: 10), "The capsule pushes the Background page")
    XCTAssertTrue(element(app, "background-page").appears(within: 10))
    XCTAssertFalse(app.buttons["composer-plus"].exists, "The page has no composer")
    shot(app, "background-page")
    assertPageTitle(app, "background-page")
    app.terminate()
  }

  @MainActor func testNoCapsuleOnAThreadWithoutTasks() {
    let app = launch()
    waitForThread(app)
    let tab = element(app, "tab-\(second.0)")
    XCTAssertTrue(tab.appears(within: 10), "Thread-2 is in the strip")
    tab.tap()
    XCTAssertTrue(title(app, second).appears(within: 30), "The strip opens thread-2")
    XCTAssertTrue(capsule(app).disappears(within: 10), "Thread-2 has no tasks, so no capsule")
    pause(afterLookStartedAt: .now, atLeast: 1.5)
    XCTAssertFalse(capsule(app).exists, "No capsule once thread-2 is read")
    app.terminate()
  }

  @MainActor func testTilesAreTwoColumnsInsideTheMargins() {
    let app = launch()
    waitForThread(app)
    push(app)
    let all = tiles(app)
    XCTAssertEqual(all.count, 3, "Two running tiles and the failed one")
    guard all.count == 3 else { return }
    let running = all.prefix(2).sorted { $0.frame.minX < $1.frame.minX }
    let (left, right) = (running[0].frame, running[1].frame)
    let width = app.frame.width
    XCTAssertEqual(left.minX, 16, accuracy: 1, "The first tile is on the page's margin")
    XCTAssertEqual(right.maxX, width - 16, accuracy: 1, "The second tile ends on the page's margin")
    XCTAssertEqual(right.minX - left.maxX, 8, accuracy: 1, "An 8 pt gap between the columns")
    XCTAssertEqual(left.width, right.width, accuracy: 1, "The columns are equal")
    XCTAssertEqual(left.width, left.height, accuracy: 1, "A tile is square")
    XCTAssertEqual(left.minY, right.minY, accuracy: 1, "The running tiles share a row")
    let ended = element(app, "background-ended")
    XCTAssertTrue(ended.exists, "The Ended header shows")
    XCTAssertGreaterThanOrEqual(ended.frame.minY, max(left.maxY, right.maxY), "Ended is below the running")
    XCTAssertGreaterThanOrEqual(all[2].frame.minY, ended.frame.maxY, "The failed tile is under Ended")
    shot(app, "background-tiles")
    app.terminate()
  }

  @MainActor func testBackReturnsToTheThreadFromTheFirstTab() {
    let app = launch()
    waitForThread(app)
    push(app)
    tapBack(app)
    onThread(app, "Back returns to thread-1")
    XCTAssertTrue(element(app, "tab-strip").appears(within: 10), "The strip is back")
    let current = element(app, "tab-current")
    XCTAssertTrue(current.isSelected)
    XCTAssertEqual(current.label, first.1)
    shot(app, "background-back-first")
    element(app, "tab-\(second.0)").tap()
    XCTAssertTrue(title(app, second).appears(within: 10), "The strip still switches threads")
    app.terminate()
  }

  @MainActor func testBackReturnsToTheThreadFromTheSecondTab() {
    // Tabs thread-2, thread-1, thread-3, with thread-3 on screen; the strip opens thread-1, the second.
    let app = launch(tabs: "thread-2,\(first.0),thread-3")
    XCTAssertTrue(element(app, "fixture.tabs-open").appears(within: 60), "The fixture's tabs are open")
    XCTAssertTrue(title(app, third).appears(within: 30), "Thread-3 is open")
    let tab = element(app, "tab-\(first.0)")
    XCTAssertTrue(tab.appears(within: 10))
    tab.tap()
    waitForThread(app)
    push(app)

    // From the left edge, slowly, as Back is swiped: the page goes, not the thread's tab.
    swipeBack(app, fromX: 2, y: app.frame.height * 0.5)
    onThread(app, "A swipe from the edge returns to thread-1")
    shot(app, "background-back-second-swipe")

    push(app)
    tapBack(app)
    onThread(app, "Back returns to thread-1")
    app.terminate()
  }

  @MainActor func testASwipeOnThePageDoesNotPageTabs() {
    let app = launch()
    waitForThread(app)
    push(app)
    let page = element(app, "background-page")
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.6))
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.6))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    pause(afterLookStartedAt: .now, atLeast: 1.5)
    XCTAssertTrue(pageTitle(app).exists, "A swipe left on the page stays on it")
    XCTAssertTrue(page.exists)
    tapBack(app)
    onThread(app, "Back returns to thread-1, not its neighbour")
    app.terminate()
  }

  @MainActor func testStopAllAsksFirst() {
    let app = launch()
    waitForThread(app)
    push(app)
    let stopAll = app.buttons["background-stop-all"]
    XCTAssertTrue(stopAll.appears(within: 10))
    stopAll.tap()
    let alert = app.alerts["Stop 2 background tasks?"]
    XCTAssertTrue(alert.appears(within: 10), "Stop all asks first")
    XCTAssertTrue(alert.buttons["Stop all"].exists)
    XCTAssertTrue(alert.buttons["Cancel"].exists)
    shot(app, "background-stop-all-alert")
    alert.buttons["Cancel"].tap()
    XCTAssertTrue(alert.disappears(within: 10))
    let running = Array(tiles(app).prefix(2))
    for tile in running { XCTAssertTrue(value(of: tile, is: "running"), "Cancel stops nothing") }

    stopAll.tap()
    XCTAssertTrue(alert.appears(within: 10))
    alert.buttons["Stop all"].tap()
    for tile in running { XCTAssertTrue(value(of: tile, is: "stopping"), "Stop all stops both") }
    shot(app, "background-stopping")
    app.terminate()
  }

  @MainActor func testStopOnATileShowsStopping() {
    let app = launch()
    waitForThread(app)
    push(app)
    let tile = tiles(app)[0]
    XCTAssertTrue(value(of: tile, is: "running"))
    tapStop(on: tile)
    XCTAssertTrue(value(of: tile, is: "stopping"), "The tile's Stop shows it stopping")
    XCTAssertTrue(value(of: tiles(app)[1], is: "running"), "The other tile keeps running")
    app.terminate()
  }

  /// Holding a tile, sliding to an item of its menu without lifting, and letting go there takes the item.
  /// The finger rests on it from before SwiftUI's own menu drew itself again, about 1.75 s after the tile was
  /// touched, until after it: a finger down then was dropped, and the menu stayed (D-431). The item is
  /// measured in a launch before, since only the first menu after a launch is sure to have dropped it.
  @MainActor func testSlidingToATilesMenuItemTakesIt() {
    var item = CGRect.null
    for slides in [false, true] {
      let app = launch()
      waitForThread(app)
      push(app)
      let tile = tiles(app)[0]
      // Not the round Stop on the tiles themselves.
      let stop = app.collectionViews.buttons["Stop"].firstMatch
      let middle = tile.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      if slides {
        let end = app.coordinate(withNormalizedOffset: .zero)
          .withOffset(CGVector(dx: item.midX, dy: item.midY))
        middle.press(forDuration: 1, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 1.5)
        XCTAssertTrue(stop.disappears(within: 5), "The menu took the choice")
        XCTAssertTrue(value(of: tile, is: "stopping"), "Stop was taken")
      } else {
        middle.press(forDuration: 1)
        XCTAssertTrue(stop.appears(within: 5), "The long press offers Stop")
        item = settledFrame(stop)
        shot(app, "background-tile-menu")
      }
      app.terminate()
    }
  }

  @MainActor func testStopIsDisabledWhileTheMacIsOffline() {
    let app = launch(notice: "host-offline")
    waitForThread(app)
    push(app)
    XCTAssertTrue(element(app, "host-notice").appears(within: 10), "The page says the Mac is offline")
    let stopAll = app.buttons["background-stop-all"]
    XCTAssertTrue(stopAll.appears(within: 10))
    XCTAssertFalse(stopAll.isEnabled, "Stop all waits for the Mac")
    XCTAssertEqual(tiles(app).count, 3, "The tiles still show")
    shot(app, "background-offline")
    assertPageTitle(app, "background-offline")
    app.terminate()
  }

  /// The app's sync notice is drawn on the pushed page too, under its bar.
  @MainActor func testSyncBannerShowsOnThePage() {
    let app = launch(notice: "sync")
    waitForThread(app)
    push(app)
    let banner = element(app, "sync.banner")
    XCTAssertTrue(banner.appears(within: 10), "The sync notice shows on the page")
    // The banner's own text and buttons: its frame can reach the top of the screen (BannerLayoutTests).
    let contents =
      banner.descendants(matching: .staticText).allElementsBoundByIndex
      + banner.descendants(matching: .button).allElementsBoundByIndex
    let frames = contents.filter { $0.isHittable && $0.frame.height > 0 }.map(\.frame)
    XCTAssertFalse(frames.isEmpty, "The notice's text is drawn")
    let notice = frames.reduce(CGRect.null) { $0.union($1) }
    for button in app.navigationBars["Background"].buttons.allElementsBoundByIndex
    where button.frame.height > 0 {
      XCTAssertFalse(button.frame.intersects(notice), "The notice covers \(button.identifier)")
    }
    XCTAssertLessThanOrEqual(pageTitle(app).frame.maxY, notice.minY, "The notice is under the title")
    shot(app, "background-sync-banner")
    assertPageTitle(app, "background-sync-banner")
    app.terminate()
  }

  @MainActor func testOpeningThePageClearsTheFailureMarker() {
    let app = launch()
    waitForThread(app)
    XCTAssertTrue(value(of: capsule(app), is: "A task failed"))
    push(app)
    tapBack(app)
    onThread(app, "Back returns to thread-1")
    XCTAssertTrue(value(of: capsule(app), is: "2 running"), "The page marked the failure seen")
    app.terminate()
  }

  @MainActor func testTaskNotificationOpensThePage() {
    let app = launch(screen: "background-notification")
    XCTAssertTrue(app.buttons["new-thread-dock"].appears(within: 60), "The app is at the list")
    let open = app.buttons["fixture.open-task-notification"]
    XCTAssertTrue(open.appears(within: 30))
    XCTAssertTrue(app.buttons["fixture.open-notification"].exists)
    open.tap()
    XCTAssertTrue(pageTitle(app).appears(within: 30), "The notification opens the Background page")
    XCTAssertTrue(element(app, "background-page").appears(within: 10))
    shot(app, "background-notification")
    tapBack(app)
    XCTAssertTrue(title(app, first).appears(within: 10), "Back returns to the thread")
    XCTAssertTrue(pageTitle(app).disappears(within: 10))
    tapBack(app)
    XCTAssertTrue(app.buttons["new-thread-dock"].appears(within: 30), "Back again returns to the list")
    app.terminate()
  }

  // MARK: The thread in front, after a launch into it

  /// The app launched into thread-1 with its Background page on top, as a failed task's notification does
  /// when its tap starts the app.
  @MainActor private func launchIntoThePage(
    reduceMotion: Bool = false, countLayouts: Bool = false
  ) -> XCUIApplication {
    continueAfterFailure = false
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = [
      "LAYOUT_SCREEN": "background-notification", "LAYOUT_NOTICE": "healthy",
      "LAYOUT_OPEN_AT_LAUNCH": first.0, "LAYOUT_OPEN_PAGE_AT_LAUNCH": "1",
    ]
    if countLayouts { app.launchEnvironment["LAYOUT_COUNT_LAYOUTS"] = "1" }
    if reduceMotion { app.launchEnvironment["LAYOUT_REDUCE_MOTION"] = "1" }
    app.launchQuietly()
    XCTAssertTrue(pageTitle(app).appears(within: 60), "The launch opens the Background page")
    XCTAssertTrue(element(app, "background-page").appears(within: 10))
    return app
  }

  /// Whether the thread counts as in front of the owner, once the screen has settled.
  @MainActor private func assertInFront(
    _ app: XCUIApplication, _ inFront: Bool, _ when: String, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    pause(afterLookStartedAt: .now, atLeast: 1.5)
    XCTAssertTrue(
      value(of: element(app, "fixture.thread-in-front"), is: inFront ? "yes" : "no"),
      "The thread \(inFront ? "does not count" : "counts") as in front, \(when)", file: file, line: line)
  }

  @MainActor private func post(_ name: String) {
    XCTAssertEqual(notify_post("com.cacheplane.b4app.layout.\(name)"), 0)
  }

  /// Posts what the harness does in the middle of the next slide, once the screen titled `title` stands alone:
  /// on a busy Mac its title is there before the slide that brings it has begun, or while it still slides in,
  /// and Back does nothing yet.
  @MainActor private func armForTheNextSlide(_ app: XCUIApplication, from title: String, _ name: String) {
    let drawn = element(app, "fixture.drawn-screens")
    let deadline = Date.now.addingTimeInterval(30)
    var seen = screens(drawn)
    while Date.now < deadline, seen.last != title {
      pause(afterLookStartedAt: .now, atLeast: 0.1)
      seen = screens(drawn)
    }
    XCTAssertEqual(seen.last, title, "\(title) does not come to stand alone: \(seen)")
    post(name)
    pause(afterLookStartedAt: .now, atLeast: 0.5)
  }

  /// Every screen the app drew, in order (`DrawnScreens`).
  @MainActor private func screens(_ drawn: XCUIElement) -> [String] {
    (drawn.value as? String ?? "").components(separatedBy: "\n")
  }

  @MainActor private func openFirstFromTheList(_ app: XCUIApplication) {
    let row = app.buttons.matching(
      NSPredicate(format: "identifier IN {'thread-row', 'thread-card'} AND label CONTAINS %@", first.1)
    ).firstMatch
    XCTAssertTrue(row.appears(within: 30), "The list has thread-1")
    row.tap()
    XCTAssertTrue(title(app, first).appears(within: 30), "Thread-1 opens from the list")
  }

  /// The page pushed as the app launches, then by hand, never has the navigation stack ask for layout
  /// after layout. A count of what it asked for, so a slow Mac does not change it: 3, and 59 to 153 while
  /// the page was a destination SwiftUI could not find equal to its last value.
  @MainActor func testPushingThePageSettles() throws {
    let app = launchIntoThePage(countLayouts: true)
    tapBack(app)
    onThread(app, "Back returns to thread-1")
    push(app)
    tapBack(app)
    onThread(app, "Back returns to thread-1 again")
    let value = try XCTUnwrap(element(app, "fixture.navigation-layouts").value as? String)
    let counts = value.components(separatedBy: " of ").compactMap(Int.init)
    XCTAssertEqual(counts.count, 2, "The layouts are counted: \(value)")
    XCTAssertGreaterThan(counts[1], 0, "The pushes themselves are not seen, so nothing is measured")
    XCTAssertLessThan(counts[0], 20, "The stack asked for layouts while the main queue waited: \(value)")
  }

  @MainActor func testTheThreadIsInFrontAfterALaunchIntoItsPage() {
    let app = launchIntoThePage()
    assertInFront(app, false, "under its page")
    tapBack(app)
    onThread(app, "Back returns to thread-1")
    assertInFront(app, true, "after Back from its page")
    shot(app, "in-front-after-launch")
    push(app)
    assertInFront(app, false, "under its page again")
    tapBack(app)
    onThread(app, "Back returns to thread-1")
    assertInFront(app, true, "after a second Back from its page")
    tapBack(app)
    XCTAssertTrue(app.buttons["new-thread-dock"].appears(within: 30), "Back again returns to the list")
    assertInFront(app, false, "at the list")
    openFirstFromTheList(app)
    assertInFront(app, true, "opened from the list")
  }

  @MainActor func testTheThreadIsInFrontAfterASwipeBackFromThePageItLaunchedInto() {
    let app = launchIntoThePage()
    swipeBack(app, fromX: 2, y: app.frame.height * 0.5)
    onThread(app, "A swipe returns to thread-1")
    assertInFront(app, true, "after a swipe back from its page")
    swipeBack(app, fromX: 2, y: app.frame.height * 0.5)
    XCTAssertTrue(app.buttons["new-thread-dock"].appears(within: 30), "A second swipe returns to the list")
    assertInFront(app, false, "at the list")
  }

  /// Makes the window wide, where the thread is always in front.
  @MainActor private func widen(_ app: XCUIApplication, _ when: String) {
    post("regular-width")
    // Widening the harness's window can hold its main thread for 20 s on a loaded Mac.
    XCTAssertTrue(app.buttons["Hide Sidebar"].firstMatch.appears(within: 60), "The window is not wide")
    assertInFront(app, true, when)
  }

  /// The window made wide and narrow again, with the list beside the thread and with it hidden.
  @MainActor func testTheThreadIsInFrontAsTheWindowChangesWidthAfterALaunchIntoItsPage() {
    let app = launchIntoThePage()
    let list = app.buttons["new-thread-dock"]
    tapBack(app)
    onThread(app, "Back returns to thread-1")
    assertInFront(app, true, "after Back from its page")
    widen(app, "in a wide window")
    post("compact-width")
    XCTAssertTrue(app.buttons["Hide Sidebar"].firstMatch.disappears(within: 60), "The window is not narrow")
    // Back from the page leaves the list as the column a narrow window prefers.
    XCTAssertTrue(list.appears(within: 30), "The narrowed window shows the list")
    assertInFront(app, false, "narrowed to the list")

    openFirstFromTheList(app)
    assertInFront(app, true, "opened from the list")
    widen(app, "in a wide window again")
    post("compact-width")
    XCTAssertTrue(list.disappears(within: 60), "The thread does not cover the list")
    assertInFront(app, true, "narrowed to the thread")
    tapBack(app)
    XCTAssertTrue(list.appears(within: 30), "Back returns to the list")
    assertInFront(app, false, "at the list, after a narrowed window")
    shot(app, "list-after-narrowing")

    openFirstFromTheList(app)
    widen(app, "in a wide window, a third time")
    // The thread's own is under the list; the list's is the one further to the right.
    let hide = app.buttons.matching(identifier: "Hide Sidebar").allElementsBoundByIndex
      .max { $0.frame.midX < $1.frame.midX }
    hide?.tap()
    XCTAssertTrue(list.disappears(within: 60), "The list did not hide")
    post("compact-width")
    assertInFront(app, true, "narrowed with its list hidden")
    XCTAssertFalse(list.exists, "The thread is on screen")
  }

  /// Deletes the thread on screen as another device does, and checks that the list came back with no
  /// new-thread screen drawn on the way, not even one that slid off.
  @MainActor private func assertDeletingGoesToTheList(
    _ app: XCUIApplication, _ name: String, _ when: String, line: UInt = #line
  ) {
    post(name)
    let screens = assertTheList(app, when, line: line)
    XCTAssertGreaterThan(screens.count, 1, "The screens on the way are not seen, \(when)", line: line)
    XCTAssertFalse(
      screens.contains { $0.contains("New thread") }, "A new thread was drawn, \(when): \(screens)",
      line: line)
  }

  /// The list, alone on screen. Returns the screens drawn since the last `delete-`, or the launch.
  @discardableResult @MainActor private func assertTheList(
    _ app: XCUIApplication, _ when: String, line: UInt = #line
  ) -> [String] {
    XCTAssertTrue(
      app.buttons["new-thread-dock"].appears(within: 30), "The list does not come back, \(when)", line: line)
    let drawn = element(app, "fixture.drawn-screens")
    let deadline = Date.now.addingTimeInterval(10)
    var screens: [String] = []
    repeat {
      let began = Date.now
      screens = (drawn.value as? String ?? "").components(separatedBy: "\n")
      if screens.last == "Threads" { break }
      pause(afterLookStartedAt: began, atLeast: 0.1)
    } while Date.now < deadline
    XCTAssertEqual(screens.last, "Threads", "The list is not alone on screen, \(when)", line: line)
    return screens
  }

  /// The deletion came while two screens slid past each other, by what the app drew.
  @MainActor private func assertDeletedMidSlide(_ screens: [String], line: UInt = #line) {
    XCTAssertTrue(
      screens.contains { $0.hasPrefix("deleted over ") && $0.contains(" + ") },
      "Not deleted during the slide: \(screens)", line: line)
  }

  /// Leaves the page as the owner does, by the button or from the edge.
  @MainActor private func leaveThePage(_ app: XCUIApplication, swiping: Bool) {
    if swiping { swipeBack(app, fromX: 2, y: app.frame.height * 0.5) } else { tapBack(app) }
    onThread(app, "Back returns to thread-1")
  }

  /// Begins the swipe from the edge and lets go before it is Back.
  @MainActor private func swipeBackHalfway(_ app: XCUIApplication) {
    let origin = app.coordinate(withNormalizedOffset: .zero)
    let y = app.frame.height * 0.5
    origin.withOffset(CGVector(dx: 2, dy: y)).press(
      forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: app.frame.width * 0.25, dy: y)),
      withVelocity: .slow, thenHoldForDuration: 1)
  }

  @MainActor private func assertOneBackToTheList(
    _ app: XCUIApplication, from title: String, _ when: String, line: UInt = #line
  ) {
    let bar = app.navigationBars[title]
    XCTAssertTrue(bar.appears(within: 30), "\(title) is not in front, \(when)", line: line)
    WorkspaceLayoutTests.tapBack(app, bar.buttons["BackButton"].firstMatch, line: line)
    assertTheList(app, when, line: line)
  }

  /// Back from the page leaves the split view preferring the list with the thread in front. What opens
  /// then takes the thread's place: one Back goes to the list.
  @MainActor func testWhatOpensAfterBackFromThePageIsPushedOnce() {
    for swiping in [false, true] {
      let app = launchIntoThePage()
      leaveThePage(app, swiping: swiping)
      post("open-third")
      assertOneBackToTheList(app, from: third.1, "after a notification, swiping \(swiping)")
      openFirstFromTheList(app)
      push(app)
      leaveThePage(app, swiping: swiping)
      post("new-thread")
      assertOneBackToTheList(app, from: "New thread", "after a new thread, swiping \(swiping)")
      app.terminate()
    }
  }

  @MainActor func testAThreadDeletedOnceAnotherOpenedAfterBackFromThePage() {
    let app = launchIntoThePage()
    leaveThePage(app, swiping: false)
    post("open-third")
    XCTAssertTrue(title(app, third).appears(within: 30), "The notification opens thread-3")
    post("delete-third")
    XCTAssertTrue(title(app, first).appears(within: 30), "Its neighbour takes its place")
    assertDeletingGoesToTheList(app, "delete-first", "after its neighbour went")
    app.terminate()

    let again = launchIntoThePage()
    leaveThePage(again, swiping: false)
    post("new-thread")
    XCTAssertTrue(again.navigationBars["New thread"].appears(within: 30), "A new thread opens")
    post("delete-first")
    pause(afterLookStartedAt: .now, atLeast: 1.5)
    assertOneBackToTheList(again, from: "New thread", "after the thread before it went")
  }

  /// Deleted while a slide is under way: the owner's Back from the page, one let go of early, and one
  /// from the thread to the list let go of early. No slide is over until the app has the deletion
  /// and its shell is asked for the list (`DrawnScreens.holdNextSlide`), however slow the Mac is.
  @MainActor func testAThreadDeletedInTheMiddleOfASlideGoesToTheList() {
    let tapped = launchIntoThePage()
    armForTheNextSlide(tapped, from: "Background", "delete-first-mid-slide")
    tapBack(tapped)
    assertDeletedMidSlide(assertTheList(tapped, "as its page slid away"))
    tapped.terminate()

    let onThePage = launchIntoThePage()
    armForTheNextSlide(onThePage, from: "Background", "delete-first-mid-slide")
    swipeBackHalfway(onThePage)
    assertDeletedMidSlide(assertTheList(onThePage, "in a swipe on its page let go of early"))
    onThePage.terminate()

    let onTheThread = launchIntoThePage()
    leaveThePage(onTheThread, swiping: false)
    armForTheNextSlide(onTheThread, from: first.1, "delete-first-mid-slide")
    swipeBackHalfway(onTheThread)
    assertDeletedMidSlide(assertTheList(onTheThread, "in a swipe to the list let go of early"))
  }

  /// The thread goes as Back slides to the list, and before that slide ends another is chosen in the list:
  /// it stays. The harness presses the row, since a test's touch waits for the slide to end, and the slide
  /// is not over until it has (`DrawnScreens.holdNextSlide`): a busy Mac takes longer than a slide to draw
  /// the empty column.
  @MainActor func testAThreadOpenedAsTheListSlidesInStaysOpen() {
    let app = launchIntoThePage()
    leaveThePage(app, swiping: false)
    armForTheNextSlide(app, from: first.1, "delete-first-open-second-mid-slide")
    tapBack(app)
    let drawn = element(app, "fixture.drawn-screens")
    let deadline = Date.now.addingTimeInterval(30)
    while Date.now < deadline, screens(drawn).last != second.1 {
      pause(afterLookStartedAt: .now, atLeast: 0.1)
    }
    // A request that still waited would run now that the slides are over.
    pause(afterLookStartedAt: .now, atLeast: 1.5)
    let seen = screens(drawn)
    XCTAssertTrue(
      seen.contains("chosen over Threads + untitled"), "Not chosen during the slide: \(seen)")
    XCTAssertTrue(seen.contains { $0.contains(second.1) }, "Thread-2 does not open: \(seen)")
    XCTAssertEqual(seen.last, second.1, "The thread chosen is not in front: \(seen)")
  }

  /// With another tab open the thread's neighbour takes the screen, not the list.
  @MainActor func testAThreadDeletedUnderItsPageGivesWayToItsNeighbour() {
    let app = launch()
    waitForThread(app)
    push(app)
    post("delete-first")
    XCTAssertTrue(title(app, second).appears(within: 30), "Its neighbour takes its place")
    XCTAssertTrue(pageTitle(app).disappears(within: 10), "The page is gone")
    let screens = element(app, "fixture.drawn-screens").value as? String ?? ""
    XCTAssertFalse(screens.contains("New thread"), "A new thread was drawn: \(screens)")
    assertOneBackToTheList(app, from: second.1, "from the neighbour")
  }

  @MainActor func testAThreadDeletedUnderItsPageGoesToTheList() {
    for reduceMotion in [false, true] {
      let app = launchIntoThePage(reduceMotion: reduceMotion)
      if reduceMotion {
        // The page a second time, after Back from it.
        tapBack(app)
        onThread(app, "Back returns to thread-1")
        push(app)
      }
      assertDeletingGoesToTheList(app, "delete-first", "under its page, Reduce Motion \(reduceMotion)")
      shot(app, "deleted-under-its-page")
      app.buttons["new-thread-dock"].tap()
      XCTAssertTrue(app.navigationBars["New thread"].appears(within: 30), "A new thread still opens")
      app.terminate()
    }
  }

  /// With no page over it: once after Back from its page, and once never under one. After that Back,
  /// closing the thread's only tab goes to the list too.
  @MainActor func testAThreadDeletedInFrontGoesToTheList() {
    let app = launchIntoThePage()
    tapBack(app)
    onThread(app, "Back returns to thread-1")
    element(app, "thread-actions").tap()
    XCTAssertTrue(app.buttons["close-tab"].appears(within: 10))
    app.buttons["close-tab"].tap()
    XCTAssertTrue(app.buttons["new-thread-dock"].appears(within: 30), "Closing the only tab shows the list")
    openFirstFromTheList(app)
    push(app)
    tapBack(app)
    onThread(app, "Back returns to thread-1 again")
    assertDeletingGoesToTheList(app, "delete-first", "after Back from its page")
    let row = app.buttons.matching(
      NSPredicate(format: "identifier IN {'thread-row', 'thread-card'} AND label CONTAINS %@", second.1)
    ).firstMatch
    XCTAssertTrue(row.appears(within: 30), "The list has thread-2")
    row.tap()
    XCTAssertTrue(title(app, second).appears(within: 30), "Another thread opens straight after")
    assertDeletingGoesToTheList(app, "delete-second", "opened from the list")
  }

  /// A reply's notification for the thread under its page shows the transcript: a plain open drops the
  /// page.
  @MainActor func testAPlainNotificationOverThePageShowsTheTranscript() {
    let app = launch(screen: "background-notification")
    XCTAssertTrue(app.buttons["new-thread-dock"].appears(within: 60), "The app is at the list")
    let task = app.buttons["fixture.open-task-notification"]
    XCTAssertTrue(task.appears(within: 30))
    task.tap()
    XCTAssertTrue(pageTitle(app).appears(within: 30), "The task notification opens the page")
    let plain = app.buttons["fixture.open-notification"]
    XCTAssertTrue(plain.appears(within: 10), "The reply's notification can still be opened")
    plain.tap()
    XCTAssertTrue(pageTitle(app).disappears(within: 10), "A plain open drops the page")
    XCTAssertTrue(title(app, first).appears(within: 10), "Thread-1's transcript shows")
    XCTAssertTrue(app.buttons["composer-plus"].appears(within: 10), "The transcript's composer shows")
    shot(app, "background-plain-notification")
    app.terminate()
  }

  /// From the second tab, a swipe right from mid-screen pops the page, not the column or a tab.
  @MainActor func testASwipeFromMidScreenReturnsToTheThreadFromTheSecondTab() {
    let app = launch(tabs: "thread-2,\(first.0),thread-3")
    XCTAssertTrue(element(app, "fixture.tabs-open").appears(within: 60), "The fixture's tabs are open")
    XCTAssertTrue(title(app, third).appears(within: 30), "Thread-3 is open")
    let tab = element(app, "tab-\(first.0)")
    XCTAssertTrue(tab.appears(within: 10))
    tab.tap()
    waitForThread(app)
    push(app)
    // Under the tiles: on one, a finger that a slow Mac leaves at rest for half a second opens its menu,
    // which takes the swipe.
    let start = CGPoint(x: app.frame.width * 0.3, y: app.frame.height * 0.8)
    XCTAssertFalse(tiles(app).contains { $0.frame.contains(start) }, "The swipe starts on no tile")
    swipeBack(app, fromX: start.x, y: start.y)
    onThread(app, "A swipe from mid-screen returns to thread-1")
    XCTAssertFalse(title(app, third).exists, "Not the other neighbour")
    shot(app, "background-back-second-mid")
    app.terminate()
  }

  @MainActor func testPageAtTheLargestTextSize() {
    let app = launch(largestText: true)
    waitForThread(app)
    push(app)
    let stopAll = app.buttons["background-stop-all"]
    XCTAssertTrue(stopAll.appears(within: 10))
    XCTAssertTrue(stopAll.isHittable, "Stop all can be hit")
    let heading = pageTitle(app)
    XCTAssertGreaterThan(heading.frame.height, 0)
    let titleImage = heading.screenshot()
    let titleShot = XCTAttachment(screenshot: titleImage)
    titleShot.name = "background-largest-title"
    titleShot.lifetime = .keepAlways
    add(titleShot)
    XCTAssertGreaterThan(foregroundFraction(titleImage.image), 0.01, "The title is drawn")
    shot(app, "background-largest")

    let running = Array(tiles(app).prefix(2))
    XCTAssertEqual(running.count, 2)
    guard running.count == 2 else { return }
    XCTAssertEqual(running[0].frame.minX, 16, accuracy: 1, "One column, on the margin")
    XCTAssertEqual(running[0].frame.maxX, app.frame.width - 16, accuracy: 1, "One column, full width")
    XCTAssertGreaterThanOrEqual(running[1].frame.minY, running[0].frame.maxY, "One tile under the other")
    // Each Stop can be hit: tapping it, scrolled into view, stops its tile.
    let page = element(app, "background-page")
    for tile in running {
      var swipes = 0
      while !tile.isHittable, swipes < 4 {
        page.swipeUp(velocity: .slow)
        swipes += 1
      }
      XCTAssertTrue(tile.isHittable, "The tile scrolls into view")
      tapStop(on: tile)
      XCTAssertTrue(value(of: tile, is: "stopping"), "The tile's Stop can be hit")
    }
    app.terminate()
  }

  @MainActor func testPageUnderReduceMotion() {
    let app = launch(reduceMotion: true)
    XCTAssertTrue(
      app.descendants(matching: .any)["fixture.reduce-motion"].appears(within: 30), "Reduce Motion is on")
    waitForThread(app)
    push(app)
    tapBack(app)
    onThread(app, "Back returns to thread-1")
    app.terminate()
  }
}
