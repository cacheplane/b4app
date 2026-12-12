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
  func launch(_ screen: String, notice: String = "sync") -> XCUIApplication {
    continueAfterFailure = false
    // Only from landscape, where the landscape journey can leave it. Asking for the orientation the
    // device has waits for a change that may never be confirmed (main acef750, run 43534874181, the
    // run's first launch straight after the Simulator booted), and a fresh Simulator is upright.
    if XCUIDevice.shared.orientation.isLandscape { XCUIDevice.shared.orientation = .portrait }
    let app = XCUIApplication()
    app.launchEnvironment = ["LAYOUT_SCREEN": screen, "LAYOUT_NOTICE": notice]
    app.launch()
    launched = app
    return app
  }

  @MainActor
  func checkLayout(_ app: XCUIApplication, screen: String, hasBanner: Bool = true) {
    // Settle on the screen before judging its banner. A detail launch shows the list and then pushes
    // the thread, and mid-push a banner exists in accessibility before it is hittable; one snapshot
    // taken then misreads the settled screen.
    let title =
      screen == "detail"
      ? "Fix the login bug"
      : screen == "new-thread" ? "New thread" : "Threads"
    let heading = app.navigationBars.staticTexts[title].firstMatch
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
    do {
      XCTAssertGreaterThan(heading.frame.height, 0)
      let titleImage = heading.screenshot()
      let titleShot = XCTAttachment(screenshot: titleImage)
      titleShot.name = "\(screen)-title"
      titleShot.lifetime = .keepAlways
      add(titleShot)
      XCTAssertGreaterThan(
        foregroundFraction(titleImage.image), 0.01,
        "The navigation title exists in accessibility but its text is not drawn")
      if let banner {
        XCTAssertLessThanOrEqual(
          heading.frame.maxY, contentFrame(banner).minY, "Banner covers \(title)")
      }
      if !["detail", "new-thread"].contains(screen) {
        XCTAssertTrue(app.buttons["sidebar-more"].isHittable)
        XCTAssertTrue(app.buttons["list-search"].isHittable)
        XCTAssertTrue(app.buttons["new-thread-dock"].exists)
      }
    }
    for button in app.navigationBars.buttons.allElementsBoundByIndex {
      if let banner {
        XCTAssertFalse(
          button.frame.intersects(contentFrame(banner)), "Banner covers \(button.identifier)")
      }
    }
    if !["detail", "new-thread"].contains(screen) {
      XCTAssertTrue(app.buttons["profile-button"].isHittable)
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
    let frames = contents.filter { $0.isHittable && $0.frame.height > 0 }.map(\.frame)
    return frames.isEmpty ? element.frame : frames.reduce(CGRect.null) { $0.union($1) }
  }

  // UIKit can expose an obscured large title to accessibility even when none of its text is drawn.
  // Check the title's own screenshot too; geometry and `exists` alone missed the home-screen bug.
  @MainActor
  private func foregroundFraction(_ image: UIImage) -> Double {
    guard let image = image.cgImage else { return 0 }
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let rendered = pixels.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
          bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      return true
    }
    guard rendered else { return 0 }
    let count = stride(from: 0, to: pixels.count, by: 4).filter { index in
      let rgb = pixels[index...index + 2]
      return rgb.allSatisfy { $0 < 80 }
    }.count
    return Double(count) / Double(image.width * image.height)
  }

  @MainActor
  func checkComposerAlignment(_ app: XCUIApplication) {
    let editor = app.textFields["composer"]
    XCTAssertTrue(editor.appears(within: 5))
    XCTAssertEqual(editor.frame.minX, 32, accuracy: 0.5, "Draft text uses the page and field insets")
    let environment = app.descendants(matching: .any).matching(identifier: "picker-place").firstMatch
    let runtime = app.descendants(matching: .any).matching(identifier: "picker-runtime").firstMatch
    XCTAssertEqual(
      inkBounds(environment).minX, editor.frame.minX, accuracy: 1.5, "Environment text aligns with draft text"
    )
    XCTAssertEqual(
      app.frame.maxX - inkBounds(runtime).maxX, 32, accuracy: 1.5,
      "Trailing control ink uses the same inner and outer insets")
    XCTAssertTrue(app.buttons["picker-permission"].isHittable)
    XCTAssertTrue(runtime.isHittable)
  }

  /// The place picker opens the "Start in" sheet (D-209): the environment, then "No folder" (checked,
  /// the fresh default), and no "Choose folder…". Choosing the environment closes it and names it.
  @MainActor
  func checkPlaceSheet(_ app: XCUIApplication) {
    let place = app.descendants(matching: .any).matching(identifier: "picker-place").firstMatch
    XCTAssertEqual(place.value as? String, "No folder")
    place.tap()
    let sheet = app.descendants(matching: .any).matching(identifier: "place-sheet").firstMatch
    XCTAssertTrue(sheet.appears(within: 5), "The place opens the Start in sheet")
    XCTAssertTrue(app.navigationBars["Start in"].exists)
    let environment = app.buttons["place-row-project-1"]
    XCTAssertTrue(environment.exists)
    XCTAssertTrue(app.buttons["no-folder"].isSelected)
    XCTAssertFalse(app.buttons["choose-folder"].exists)
    environment.tap()
    XCTAssertTrue(sheet.disappears(within: 5), "Choosing closes the sheet")
    XCTAssertEqual(place.value as? String, "Layout environment")
  }

  // Menu labels expose different accessibility bounds from plain labels. Measure rendered ink so
  // their extra hit areas cannot hide a visible alignment error. These cases use the light theme.
  @MainActor
  private func inkBounds(_ element: XCUIElement) -> CGRect {
    guard let image = element.screenshot().image.cgImage else { return .null }
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let rendered = pixels.withUnsafeMutableBytes { buffer in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
          bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.setFillColor(CGColor(gray: 1, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      return true
    }
    guard rendered else { return .null }
    var first = image.width
    var last = -1
    for index in stride(from: 0, to: pixels.count, by: 4) {
      if pixels[index...index + 2].allSatisfy({ $0 < 190 }) {
        let x = (index / 4) % image.width
        first = min(first, x)
        last = max(last, x)
      }
    }
    guard last >= first else { return .null }
    let frame = element.frame
    let scale = frame.width / CGFloat(image.width)
    return CGRect(
      x: frame.minX + CGFloat(first) * scale, y: frame.minY,
      width: CGFloat(last - first + 1) * scale, height: frame.height)
  }
}
