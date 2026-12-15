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
  nonisolated static func watchMainThread() {
    Thread.detachNewThread {
      while true {
        let answered = DispatchSemaphore(value: 0)
        let asked = Date.now
        DispatchQueue.main.async { answered.signal() }
        if answered.wait(timeout: .now() + 0.25) == .timedOut {
          NSLog("LAYOUT-TRACE main thread stalled")
          answered.wait()
          NSLog("LAYOUT-TRACE main thread answered after %.1f s", Date.now.timeIntervalSince(asked))
        }
        Thread.sleep(forTimeInterval: 0.1)
      }
    }
  }
}

/// Logs when a touch reaches the window, lifts and is cancelled (a context menu or a scroll taking it),
/// and never takes a touch from the views.
private final class TouchLog: UIGestureRecognizer {
  private func note(_ what: String, _ touches: Set<UITouch>) {
    let point = touches.first?.location(in: nil) ?? .zero
    NSLog("LAYOUT-TRACE touch %@ x=%.0f y=%.0f", what, point.x, point.y)
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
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
    state = .failed
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    note("cancelled", touches)
    state = .failed
  }

  override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
  override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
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
