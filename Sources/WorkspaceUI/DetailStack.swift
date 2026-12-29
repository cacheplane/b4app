#if os(iOS)
  import SwiftUI

  /// The iPhone's navigation controller as the detail column finds it: the list, the column over it, and
  /// perhaps the Background page over that. It says what is in front when the split view's preferred column
  /// does not (`WorkspaceShell.show`).
  @MainActor final class DetailStack {
    /// Kept from when the column appeared: as it slides away it is in no navigation controller.
    fileprivate weak var controller: UINavigationController?
    private var next: (() -> Void)?

    /// Whether the column is over the list.
    var isInFront: Bool { (controller?.viewControllers.count ?? 0) > 1 }

    /// Runs `action` now, or once a slide under way is over: a swipe the owner lets go of early puts back
    /// what it took. Only the last action asked for meanwhile is run.
    func settled(_ action: @escaping () -> Void) {
      let isWaiting = next != nil
      next = action
      if !isWaiting { runWhenStill() }
    }

    /// Drops an action that waits for a slide.
    func forget() { next = nil }

    private func runWhenStill() {
      if let slide = controller?.transitionCoordinator,
        slide.animate(
          alongsideTransition: nil,
          completion: { [weak self] _ in DispatchQueue.main.async { self?.runWhenStill() } })
      {
        return
      }
      let action = next
      next = nil
      action?()
    }

    /// Slides the column away, and with it a Background page over it.
    func back() { controller?.popToRootViewController(animated: true) }
  }

  /// Drawn in the detail column, so that `stack` finds the navigation controller the column is in.
  struct DetailStackMark: UIViewControllerRepresentable {
    let stack: DetailStack

    final class Mark: UIViewController {
      var stack: DetailStack?

      override func loadView() {
        view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
      }

      override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if let navigationController { stack?.controller = navigationController }
      }
    }

    func makeUIViewController(context: Context) -> Mark { Mark() }

    func updateUIViewController(_ mark: Mark, context: Context) { mark.stack = stack }
  }
#endif
