import ObjectiveC
import SwiftUI
import UIKit

/// What the fixture app writes to the Simulator's log for a failed gesture test to be read by: when
/// its main thread did not answer, and when each touch reached its window. XCTest plays a gesture in
/// real time whether or not the app is running: a long press on a tab reached a stalled app as a
/// touch down and a touch up together, 10 s late, and was taken for a tap (run 49353982767), and the
/// recording alone could not say so. CI saves the lines beside the results
/// (`layout-trace.log`); every line starts `LAYOUT-TRACE`.
enum FixtureTrace {
  /// Logs each time the main thread takes more than a quarter of a second to run a block, and for how
  /// long. A second was too coarse: a left-edge swipe that failed on a hosted runner (run 49446852134)
  /// was drawn three times in its 1.4 s, 0.8 s and 0.5 s apart, and no stall was logged.
  ///
  /// A stall also logs where the main thread is, when it is seen and each second it lasts (`main stack`
  /// lines, innermost frame first): a long press that came as a tap on a hosted runner showed only that
  /// the main thread stopped about 0.2 s after the touch went down (nine of nine, 2026-12-17).
  static func watchMainThread() {
    MainStack.capture()
    MenuTrace.install()
    Thread.detachNewThread {
      while true {
        let answered = DispatchSemaphore(value: 0)
        let asked = Date.now
        DispatchQueue.main.async {
          NavigationLayouts.served()
          answered.signal()
        }
        if answered.wait(timeout: .now() + 0.25) == .timedOut {
          NSLog("LAYOUT-TRACE main thread stalled")
          MainStack.log()
          while answered.wait(timeout: .now() + 1) == .timedOut { MainStack.log() }
          NSLog("LAYOUT-TRACE main thread answered after %.1f s", Date.now.timeIntervalSince(asked))
        }
        Thread.sleep(forTimeInterval: 0.1)
      }
    }
  }
}

/// How often the navigation stack asked for the window to be laid out again while one block waited on
/// the main queue: the most for any block since the launch, and the sum. A push asks a few times. One
/// whose destination SwiftUI never finds equal to its last value asks at every layout, so the layouts
/// follow one another and the block is not served, which is a freeze: the queue also carries the end of
/// the push. Neither the layouts themselves nor the time say so on a slow Mac, where an animation's
/// frames follow one another too, and UIKit's own message ("Observation tracking feedback loop
/// detected") misses most of them.
enum NavigationLayouts {
  private(set) static var most = 0
  private(set) static var sum = 0
  private static var count = 0
  private static var isNavigation: [UInt: Bool] = [:]

  /// Called on the main thread. Reads the stack of each request, so only for a screen that needs it.
  static func watch() {
    let selector = #selector(UIView.setNeedsLayout)
    guard let method = class_getInstanceMethod(UIView.self, selector) else {
      NSLog("LAYOUT-TRACE navigation layouts not counted")
      return
    }
    typealias Ask = @convention(c) (UIView, Selector) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Ask.self)
    let counted: @convention(block) (UIView) -> Void = { view in
      if view === view.window?.rootViewController?.view,
        Thread.callStackReturnAddresses.contains(where: named)
      {
        count += 1
        sum += 1
        most = max(most, count)
      }
      original(view, selector)
    }
    method_setImplementation(method, imp_implementationWithBlock(counted))
  }

  /// The block that waited, on the main queue.
  static func served() { count = 0 }

  private static func named(_ address: NSNumber) -> Bool {
    let address = address.uintValue
    if let known = isNavigation[address] { return known }
    var info = Dl_info()
    let found = dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0
    let named = found && info.dli_sname.map { String(cString: $0).contains("NavigationAuthority") } == true
    isNavigation[address] = named
    return named
  }
}

/// Says `NavigationLayouts` ("2 of 9") when a test reads its value, so nothing has to draw for it to
/// be right.
struct NavigationLayoutsMark: UIViewRepresentable {
  final class Mark: UIView {
    override var accessibilityValue: String? {
      get { "\(NavigationLayouts.most) of \(NavigationLayouts.sum)" }
      set {}
    }
  }

  func makeUIView(context: Context) -> Mark {
    let mark = Mark()
    mark.isUserInteractionEnabled = false
    mark.isAccessibilityElement = true
    mark.accessibilityLabel = "Navigation layouts"
    mark.accessibilityIdentifier = "fixture.navigation-layouts"
    return mark
  }

  func updateUIView(_ view: Mark, context: Context) {}
}

/// Logs how long each context menu took to make when UIKit asked for it, and where the main thread
/// was every 20 ms while it was made (`menu stack` lines, the first 50). UIKit asks about 0.15 s into
/// a press, before the press counts as long (`-[UIContextMenuInteraction
/// _delegate_configurationForMenuAtLocation:]`, from the long-press driver's `shouldBegin`), and
/// SwiftUI makes the menu's items there, on the main thread. A press whose finger lifts before that
/// returns is a tap: delayed 1.2 s there, the strip's long press opened the tab, with the trace a
/// hosted runner left in nine failed presses (2026-12-17).
enum MenuTrace {
  nonisolated(unsafe) private static var making = 0

  static func install() {
    let selector = NSSelectorFromString("_delegate_configurationForMenuAtLocation:")
    guard let method = class_getInstanceMethod(UIContextMenuInteraction.self, selector) else {
      NSLog("LAYOUT-TRACE menu trace not installed")
      return
    }
    typealias Ask = @convention(c) (AnyObject, Selector, CGPoint) -> AnyObject?
    let original = unsafeBitCast(method_getImplementation(method), to: Ask.self)
    let traced: @convention(block) (AnyObject, CGPoint) -> AnyObject? = { interaction, point in
      let asked = Date.now
      making += 1
      let this = making
      NSLog("LAYOUT-TRACE menu asked")
      Thread.detachNewThread {
        for _ in 0..<50 {
          Thread.sleep(forTimeInterval: 0.02)
          guard making == this else { return }
          MainStack.log(as: "menu stack")
        }
      }
      let configuration = original(interaction, selector, point)
      making += 1
      NSLog("LAYOUT-TRACE menu made in %.3f s", Date.now.timeIntervalSince(asked))
      return configuration
    }
    method_setImplementation(method, imp_implementationWithBlock(traced))
  }
}

/// The main thread's stack, read from another thread: the thread is suspended, its frame pointers
/// walked into a buffer made beforehand (nothing may allocate while it is stopped, since it may hold
/// the allocator's lock), and the addresses named once it runs again.
nonisolated enum MainStack {
  nonisolated(unsafe) private static var thread: thread_act_t = 0
  nonisolated(unsafe) private static var stackLow: UInt = 0
  nonisolated(unsafe) private static var stackHigh: UInt = 0
  private static let capacity = 256
  nonisolated(unsafe) private static let frames = UnsafeMutablePointer<UInt>.allocate(capacity: capacity)
  nonisolated(unsafe) private static var taken = 0
  private static let lock = NSLock()

  /// Called on the main thread.
  static func capture() {
    precondition(Thread.isMainThread)
    thread = mach_thread_self()
    let me = pthread_self()
    stackHigh = UInt(bitPattern: pthread_get_stackaddr_np(me))
    stackLow = stackHigh - UInt(pthread_get_stacksize_np(me))
    // A static is made on its first use, which allocates: made here, never in `walk` while the main
    // thread is stopped.
    frames.initialize(repeating: 0, count: capacity)
    _ = lock
  }

  /// Logs the stack, one `LAYOUT-TRACE <label> <n> #<frame>` line a frame, innermost first.
  static func log(as label: String = "main stack") {
    guard thread != 0 else { return }
    lock.lock()
    defer { lock.unlock() }
    let count = walk()
    guard count > 0 else {
      NSLog("LAYOUT-TRACE %@ unreadable", label)
      return
    }
    taken += 1
    for index in 0..<count {
      NSLog("LAYOUT-TRACE %@ %d #%02d %@", label, taken, index, name(frames[index]))
    }
  }

  private static func walk() -> Int {
    guard thread_suspend(thread) == KERN_SUCCESS else { return 0 }
    defer { thread_resume(thread) }
    var state = arm_thread_state64_t()
    var size = mach_msg_type_number_t(
      MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
    let read = withUnsafeMutablePointer(to: &state) {
      $0.withMemoryRebound(to: natural_t.self, capacity: Int(size)) {
        thread_get_state(thread, thread_state_flavor_t(ARM_THREAD_STATE64), $0, &size)
      }
    }
    guard read == KERN_SUCCESS else { return 0 }
    var count = 0
    frames[count] = UInt(state.__pc)
    count += 1
    frames[count] = UInt(state.__lr)
    count += 1
    var pointer = UInt(state.__fp)
    while count < capacity, pointer >= stackLow, pointer + 16 <= stackHigh, pointer % 8 == 0 {
      let frame = UnsafePointer<UInt>(bitPattern: pointer)!
      frames[count] = frame[1]
      count += 1
      guard frame[0] > pointer else { break }
      pointer = frame[0]
    }
    return count
  }

  private static func name(_ address: UInt) -> String {
    var info = Dl_info()
    guard address != 0, dladdr(UnsafeRawPointer(bitPattern: address), &info) != 0 else {
      return String(format: "0x%lx", address)
    }
    let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
    guard let symbol = info.dli_sname, let start = info.dli_saddr else {
      return "\(image) 0x\(String(address, radix: 16))"
    }
    return "\(image) \(String(cString: symbol)) + \(address - UInt(bitPattern: start))"
  }
}

/// Logs when a touch reaches the window, lifts and is cancelled (a context menu or a scroll taking it),
/// and never takes a touch from the views.
private final class TouchLog: UIGestureRecognizer {
  /// How many touches the app's window has heard.
  static var heard = 0

  private func note(_ what: String, _ touches: Set<UITouch>) {
    let point = touches.first?.location(in: nil) ?? .zero
    NSLog("LAYOUT-TRACE touch %@ x=%.0f y=%.0f", what, point.x, point.y)
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    Self.heard += 1
    note("down", touches)
    watchRecognisers(above: touches.first?.view)
  }

  /// The recognisers a swipe is decided by, logged as they begin and end: the pager's pan (the paging
  /// scroll view above the touch) and the navigation controllers' two Back recognisers. Where each
  /// began is what the touches alone do not say: a pan counts its travel from there.
  private func watchRecognisers(above view: UIView?) {
    var next: UIResponder? = view
    while let responder = next {
      if let scroll = responder as? UIScrollView, scroll.isPagingEnabled {
        watch(scroll.panGestureRecognizer)
      }
      if let navigation = responder as? UINavigationController {
        if let back = navigation.interactivePopGestureRecognizer { watch(back) }
        if let back = navigation.interactiveContentPopGestureRecognizer { watch(back) }
      }
      next = responder.next
    }
  }

  private var watched = NSHashTable<UIGestureRecognizer>.weakObjects()

  private func watch(_ recogniser: UIGestureRecognizer) {
    guard !watched.contains(recogniser) else { return }
    watched.add(recogniser)
    recogniser.addTarget(self, action: #selector(changed(_:)))
  }

  @objc private func changed(_ recogniser: UIGestureRecognizer) {
    let what: String
    switch recogniser.state {
    case .began: what = "began"
    case .ended: what = "ended"
    case .cancelled: what = "cancelled"
    default: return
    }
    let kind = recogniser.view is UIScrollView ? "pager pan" : "back"
    var line = String(format: "%@ %@ x=%.0f", kind, what, recogniser.location(in: nil).x)
    if let scroll = recogniser.view as? UIScrollView {
      line += String(format: " offset=%.0f of %.0f", scroll.contentOffset.x, scroll.bounds.width)
    }
    NSLog("LAYOUT-TRACE %@", line)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    note("up", touches)
    LiftedTouch.shared.lifted()
    state = .failed
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    note("cancelled", touches)
    state = .failed
  }

  override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
  override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// How long after the change that a test asked for was drawn the last touch lifted, by the app's own clock: a test's
/// tap can take longer to reach the app than the second a change holds the answers. Empty for one that came before.
@MainActor @Observable final class LiftedTouch {
  static let shared = LiftedTouch()
  private(set) var after = ""
  /// When the last touch lifted, on the clock of the cards' button log. Not observed: a touch draws nothing.
  @ObservationIgnored private(set) var at: TimeInterval?
  @ObservationIgnored private var isAsked = false
  @ObservationIgnored private var changed: ContinuousClock.Instant?

  func ask() { isAsked = true }

  func drawn() {
    guard isAsked else { return }
    isAsked = false
    changed = .now
  }

  func lifted() {
    at = ProcessInfo.processInfo.systemUptime
    guard let changed else { return }
    after = String(format: "%.3f", (ContinuousClock.now - changed) / .seconds(1))
  }
}

/// Says how many touches the app's window has heard when a test reads its value (`tapBack`).
struct TouchesHeardMark: UIViewRepresentable {
  func makeUIView(context: Context) -> CardMotionMark.Mark {
    CardMotionMark.Mark("fixture.touches-heard") { String(TouchLog.heard) }
  }

  func updateUIView(_ view: CardMotionMark.Mark, context: Context) {}
}

/// Puts the touch log on the window it is drawn in.
struct FixtureTouchTrace: UIViewRepresentable {
  final class Probe: UIView {
    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard let window, !(window.gestureRecognizers ?? []).contains(where: { $0 is TouchLog }) else { return }
      let log = TouchLog()
      log.cancelsTouchesInView = false
      log.delaysTouchesEnded = false
      window.addGestureRecognizer(log)
    }
  }

  func makeUIView(context: Context) -> Probe {
    let probe = Probe()
    probe.isUserInteractionEnabled = false
    return probe
  }

  func updateUIView(_ view: Probe, context: Context) {}
}
