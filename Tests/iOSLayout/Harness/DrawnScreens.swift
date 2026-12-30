import ObjectiveC
import SwiftUI
import UIKit
import WorkspaceUI

/// Which of the navigation stack's screens were in the window, by their titles, after each turn of the
/// main thread. A test that looks for a screen can miss one that is there for a moment, and on a slow Mac
/// sees one that is not: this has every screen the app gave the system to draw, however long it stayed.
enum DrawnScreens {
  /// One line for each change: the titles in the window, with " + " between two that slide past each other.
  private(set) static var log: [String] = []
  /// Every screen seen. One that is popped leaves its stack at once and slides away for half a second more.
  private static let screens = NSHashTable<UIViewController>.weakObjects()

  /// Run once, as soon as two screens slide past each other: what happens in the middle of a slide.
  static var midSlide: (() -> Void)?

  static func watch() {
    // After Core Animation's own observer, of order 2,000,000, which sends what the turn drew.
    let observer = CFRunLoopObserverCreateWithHandler(
      nil, CFRunLoopActivity([.beforeWaiting, .exit]).rawValue, true, 2_000_001
    ) { _, _ in MainActor.assumeIsolated { note() } }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  /// Runs `act` in the middle of the next slide, which is not over until `letGo`, however long the app takes to
  /// draw what `act` did: a slide is less than half a second, and a busy Mac can spend that on one drawing.
  /// The screens stand still at the slide's end meanwhile. UIKit takes it for under way until its transition
  /// is told that it is complete, and only that word is kept back.
  static func holdNextSlide(_ act: @escaping () -> Void) {
    guard canHold else {
      log.append("This iOS has no slide to hold")
      return
    }
    midSlide = {
      isHolding = true
      act()
    }
  }

  /// The slide held is over.
  static func letGo() {
    isHolding = false
    let ends = heldEnds
    heldEnds = []
    ends.forEach { $0() }
  }

  private static var isHolding = false
  private static var heldEnds: [() -> Void] = []

  private static let canHold: Bool = {
    let selector = #selector(UIViewControllerContextTransitioning.completeTransition(_:))
    guard let context = NSClassFromString("_UIViewControllerTransitionContext"),
      let method = class_getInstanceMethod(context, selector)
    else { return false }
    typealias Complete = @convention(c) (AnyObject, Selector, Bool) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Complete.self)
    let held: @convention(block) (AnyObject, Bool) -> Void = { context, didComplete in
      let end = { original(context, selector, didComplete) }
      if isHolding { heldEnds.append(end) } else { end() }
    }
    method_setImplementation(method, imp_implementationWithBlock(held))
    return true
  }()

  /// The model's `sidebarRequest` as the shell last heard of it (`DrawnScreensMark`).
  static var listAsks = 0

  /// Whether the app has the thread's deletion, which comes by the fixture's sync: an open thread gives way in
  /// the same step, and the shell hears in a later update that the list is asked for.
  static func isGone(_ threadId: String, from model: WorkspaceModel) -> Bool {
    if model.selectedThreadId == threadId { return false }
    if model.threads.contains(where: { $0.id == threadId }) { return false }
    return listAsks == model.sidebarRequest
  }

  /// Notes something done, and over which screens.
  static func noteDone(_ what: String) { log.append("\(what) over \(log.last ?? "")") }

  /// Starts again from the screens in the window now.
  static func restart() {
    log = []
    note()
  }

  private static func note() {
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
      scene.windows.forEach { $0.rootViewController.map(find) }
    }
    let titles = screens.allObjects.filter { $0.viewIfLoaded?.window != nil }
      .map { $0.navigationItem.title ?? "untitled" }
    let line = titles.sorted().joined(separator: " + ")
    if line != log.last { log.append(line) }
    if titles.count > 1, let act = midSlide {
      midSlide = nil
      act()
    }
  }

  private static func find(in controller: UIViewController) {
    if controller.parent is UINavigationController { screens.add(controller) }
    controller.children.forEach(find)
  }
}

/// Says `DrawnScreens.log` when a test reads its value, so nothing has to draw for it to be right. It hears
/// that the list is asked for in the update in which the shell does: both watch the same count, from the
/// window's own view.
struct DrawnScreensMark: View {
  let model: WorkspaceModel

  var body: some View {
    Log().onChange(of: model.sidebarRequest, initial: true) { DrawnScreens.listAsks = $1 }
  }

  private struct Log: UIViewRepresentable {
    func makeUIView(context: Context) -> CardMotionMark.Mark {
      CardMotionMark.Mark("fixture.drawn-screens") { DrawnScreens.log.joined(separator: "\n") }
    }

    func updateUIView(_ view: CardMotionMark.Mark, context: Context) {}
  }
}
