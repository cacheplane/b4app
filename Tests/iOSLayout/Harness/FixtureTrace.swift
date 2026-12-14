import SwiftUI
import UIKit

/// What the fixture app writes to the Simulator's log for a failed gesture test to be read by: when
/// its main thread did not answer, and when each touch reached its window. XCTest plays a gesture in
/// real time whether or not the app is running: a long press on a tab reached a stalled app as a
/// touch down and a touch up together, 10 s late, and was taken for a tap (run 49353982767), and the
/// recording alone could not say so. CI saves the lines beside the results
/// (`layout-trace.log`); every line starts `LAYOUT-TRACE`.
enum FixtureTrace {
  /// Logs each time the main thread takes more than a second to run a block, and for how long.
  nonisolated static func watchMainThread() {
    Thread.detachNewThread {
      while true {
        let answered = DispatchSemaphore(value: 0)
        let asked = Date.now
        DispatchQueue.main.async { answered.signal() }
        if answered.wait(timeout: .now() + 1) == .timedOut {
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

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { note("down", touches) }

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
