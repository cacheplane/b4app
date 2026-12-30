#if os(iOS)
  import SwiftUI
  import UIKit

  /// Puts the keyboard away. Whatever is being written keeps its words and gives up the cursor.
  @MainActor func putKeyboardAway() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
  }

  extension View {
    /// A tap here puts the keyboard away while `composing`. Buttons, links and fields inside keep their taps.
    /// `action` is for a screen with more to put away.
    func tapPutsKeyboardAway(
      while composing: Bool, _ action: @escaping @MainActor () -> Void = putKeyboardAway
    ) -> some View {
      gesture(TapGesture().onEnded { action() }, isEnabled: composing)
    }

    /// A drag down that starts here puts the keyboard away while `composing`, for a place with nothing to
    /// scroll: a scroll view has `scrollDismissesKeyboard`.
    func dragDownPutsKeyboardAway(
      while composing: Bool, _ action: @escaping @MainActor () -> Void = putKeyboardAway
    ) -> some View {
      gesture(DragDown(isEnabled: composing, action: action))
    }
  }

  /// Runs `action` once a finger is plainly dragging down: at its first move past `OffStripTouch.slop`
  /// (10 pt), when that is more down than sideways. The keyboard then closes by itself and does not follow the
  /// finger. Any other drag is given up at that same move, and nothing here ever stops another gesture, so a
  /// swipe right is still the system's Back.
  private struct DragDown: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let action: @MainActor () -> Void

    func makeUIGestureRecognizer(context: Context) -> Recognizer { Recognizer() }

    func updateUIGestureRecognizer(_ recognizer: Recognizer, context: Context) {
      recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: Recognizer, context: Context) {
      if recognizer.state == .ended { action() }
    }

    final class Recognizer: UIGestureRecognizer {
      private var finger: (touch: UITouch, start: CGPoint, reading: OffStripTouch)?

      override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // A second finger is no drag of this kind.
        guard finger == nil, touches.count == 1, let touch = touches.first else {
          state = .failed
          return
        }
        finger = (touch, touch.location(in: nil), OffStripTouch())
      }

      override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard var finger, touches.contains(finger.touch) else { return }
        let point = finger.touch.location(in: nil)
        let down = finger.reading.movedDown(dx: point.x - finger.start.x, dy: point.y - finger.start.y)
        self.finger = finger
        if down { state = .ended } else if !finger.reading.isOpen { state = .failed }
      }

      override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }

      override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .cancelled }

      override func reset() {
        super.reset()
        finger = nil
      }

      override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    }
  }
#endif
