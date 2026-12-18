#if os(iOS)
  import SwiftUI
  import UIKit

  /// Lets the system's Back gestures start only while `allowsBack` (D-288): on the iPhone's first tab,
  /// a swipe right goes back to the list; on any other tab it pages to the tab on the left. iOS 26 has
  /// two: the leading edge's `interactivePopGestureRecognizer` and the content area's
  /// `interactiveContentPopGestureRecognizer`, which starts anywhere a swipe right is not taken.
  ///
  /// Each enclosing navigation controller's two recognisers get a delegate that answers "no" while
  /// back is not allowed and otherwise asks the system's own delegate, to which it passes every other
  /// question; leaving the screen puts the system's delegate back. The pager's scroll view (the nearest
  /// enclosing one: the gate is drawn in its content) waits for both to fail only while back is allowed
  /// (`Gate.gestureRecognizer(_:shouldBeRequiredToFailBy:)`, asked afresh for each touch), so on the
  /// first tab a swipe right is Back rather than the pager's bounce, and elsewhere the pager takes it
  /// at once, however long the system's recognisers take to give up. Its pan is off while `pages` is
  /// false, which leaves the scroll views inside the pages their own.
  struct BackGestureGate: UIViewControllerRepresentable {
    var allowsBack: Bool
    /// Whether the pager's own swipe pages; off while the draft is being written.
    var pages = true

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
      controller.allowsBack = allowsBack
      controller.pages = pages
      controller.install()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
      controller.uninstall()
    }

    final class Controller: UIViewController {
      var allowsBack = true
      var pages = true {
        didSet { pager?.panGestureRecognizer.isEnabled = pages }
      }
      private var gates: [Gate] = []
      private weak var pager: UIScrollView?
      /// The pager's pan, which waits for Back only while back is allowed.
      var pagerPan: UIGestureRecognizer? { pager?.panGestureRecognizer }

      override func loadView() {
        view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
      }

      override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        install()
      }

      override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        uninstall()
      }

      /// Gates every enclosing navigation controller's Back recognisers, once each.
      func install() {
        guard view.window != nil else { return }
        var parent = self.parent
        var recognizers: [UIGestureRecognizer] = []
        while let controller = parent {
          if let navigation = controller as? UINavigationController {
            recognizers += [
              navigation.interactivePopGestureRecognizer, navigation.interactiveContentPopGestureRecognizer,
            ].compactMap { $0 }
          }
          parent = controller.parent
        }
        for recognizer in recognizers where !gates.contains(where: { $0.recognizer === recognizer }) {
          let gate = Gate(recognizer: recognizer, owner: self)
          gates.append(gate)
          recognizer.delegate = gate
        }
        if pager == nil, let scroll = horizontalScrollView() {
          pager = scroll
          scroll.panGestureRecognizer.isEnabled = pages
        }
      }

      /// The system's delegates back, as they were.
      func uninstall() {
        pager?.panGestureRecognizer.isEnabled = true
        for gate in gates where gate.recognizer.delegate === gate {
          gate.recognizer.delegate = gate.original
        }
        gates = []
        pager = nil
      }

      /// The nearest enclosing scroll view: the pager's, since the gate is drawn in its content.
      private func horizontalScrollView() -> UIScrollView? {
        var view = self.view.superview
        while let current = view {
          if let scroll = current as? UIScrollView { return scroll }
          view = current.superview
        }
        return nil
      }

      deinit {
        MainActor.assumeIsolated { uninstall() }
      }
    }

    /// One Back recogniser's delegate: "no" while back is not allowed, else the system's answer.
    final class Gate: NSObject, UIGestureRecognizerDelegate {
      let recognizer: UIGestureRecognizer
      /// Read by the runtime's forwarding, which UIKit calls on the main thread.
      nonisolated(unsafe) weak var original: (any UIGestureRecognizerDelegate)?
      weak var owner: Controller?

      init(recognizer: UIGestureRecognizer, owner: Controller) {
        self.recognizer = recognizer
        // A gate left by a pager that is going away answers for the system's delegate it holds.
        original = (recognizer.delegate as? Gate)?.original ?? recognizer.delegate
        self.owner = owner
      }

      func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard owner?.allowsBack ?? true else { return false }
        return original?.gestureRecognizerShouldBegin?(gestureRecognizer) ?? true
      }

      /// Whether `other` waits for this Back recogniser to fail. The pager's pan waits only while back
      /// is allowed: on any other tab the gate refuses Back anyway, and waiting held the pan until the
      /// system's edge recogniser gave up, which on a loaded hosted runner was 0.76 s and 180 pt into
      /// the swipe, too late for the page to turn (run 49747538992). Anything else is the system's to
      /// answer.
      func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy other: UIGestureRecognizer
      ) -> Bool {
        if let owner, let pan = owner.pagerPan, other === pan { return owner.allowsBack }
        return original?.gestureRecognizer?(gestureRecognizer, shouldBeRequiredToFailBy: other) ?? false
      }

      nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
      }

      nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
      }
    }
  }
#endif
