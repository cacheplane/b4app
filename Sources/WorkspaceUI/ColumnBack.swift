#if os(iOS)
  import SwiftUI

  /// Takes the iPhone from the detail column to the list as its Back button does. After Back from the
  /// Background page the split view takes the list for the column in front while the thread still is, and no
  /// value of its preferred column helps: the list's moves nothing, and the detail's pushes the thread again.
  @MainActor final class ColumnBack {
    fileprivate weak var inside: UIViewController?

    /// Slides the column away, and with it a Background page over it.
    func callAsFunction() {
      inside?.navigationController?.popToRootViewController(animated: true)
    }
  }

  /// Drawn in the detail column, so that `back` finds the navigation controller the column is in.
  struct ColumnBackHost: UIViewControllerRepresentable {
    let back: ColumnBack

    func makeUIViewController(context: Context) -> UIViewController {
      let controller = UIViewController()
      controller.view.isUserInteractionEnabled = false
      controller.view.backgroundColor = .clear
      back.inside = controller
      return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}
  }
#endif
