#if os(iOS)
  import SwiftUI

  /// Behind the phone's list, says whether the list is in a window. A split view in one column takes its
  /// list out of the window once a thread covers it, never puts in one made under a thread, and puts it
  /// back as soon as Back begins to show it: so a list that can be seen is always in a window.
  struct WindowWatch: UIViewRepresentable {
    let changed: (Bool) -> Void

    final class Probe: UIView {
      var changed: (Bool) -> Void = { _ in }
      private var told: Bool?
      private var isAsking = false

      override func didMoveToWindow() {
        super.didMoveToWindow()
        ask()
      }

      /// Tells where the view is once this turn of the main thread is over: a push takes the list out of
      /// its window and puts it back at once, and the views may not be changed while they are laid out.
      func ask() {
        guard !isAsking else { return }
        isAsking = true
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          isAsking = false
          let isInWindow = window != nil
          guard isInWindow != told else { return }
          told = isInWindow
          changed(isInWindow)
        }
      }
    }

    func makeUIView(context: Context) -> Probe {
      let probe = Probe()
      probe.isUserInteractionEnabled = false
      probe.changed = changed
      // One made under a thread moves to no window, so nothing else would ask.
      probe.ask()
      return probe
    }

    func updateUIView(_ probe: Probe, context: Context) { probe.changed = changed }
  }
#endif
