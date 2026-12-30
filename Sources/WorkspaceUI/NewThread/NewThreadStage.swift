import SwiftUI

/// Whether a new thread's page is at rest (its greeting, the field and the horizon) or started (the options are there
/// and the light has gathered under the field). A press in the field or a character starts it; a press anywhere
/// outside, Esc, or putting the iPhone's keyboard away rests it, whatever has been typed.
struct NewThreadStage: Equatable {
  enum Event { case fieldPressed, typed, pressedOutside, escaped, keyboardPutAway }

  private(set) var isStarted: Bool

  /// A draft that already has words opens started.
  init(draft: String) { isStarted = !draft.isEmpty }

  /// Whether it changed anything.
  mutating func take(_ event: Event) -> Bool {
    let was = isStarted
    switch event {
    case .fieldPressed, .typed: isStarted = true
    case .pressedOutside, .escaped, .keyboardPutAway: isStarted = false
    }
    return isStarted != was
  }

  /// At rest they still show when they are what puts a start right, and to someone who reaches things by key or by ear.
  static func showsOptions(isStarted: Bool, needsFixing: Bool, reachesByKey: Bool) -> Bool {
    isStarted || needsFixing || reachesByKey
  }
}

/// How one of the options comes in, just after the one before it as the light arrives, and leaves with the rest. It
/// takes presses only once it has come: a quick second press in the field may be where it is about to be.
struct ChoiceArrival: ViewModifier {
  let isShown: Bool
  let order: Int
  @State private var hasCome: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(isShown: Bool, order: Int) {
    self.isShown = isShown
    self.order = order
    _hasCome = State(initialValue: isShown)
  }

  private var wait: Double { 0.45 + 0.08 * Double(order) }

  func body(content: Content) -> some View {
    content
      .opacity(isShown ? 1 : 0)
      .offset(y: isShown || reduceMotion ? 0 : -7)
      .animation(
        isShown && !reduceMotion
          ? .easeOut(duration: 0.55).delay(wait) : .easeOut(duration: 0.2),
        value: isShown
      )
      .allowsHitTesting(isShown && hasCome)
      .task(id: isShown) {
        guard isShown else { return hasCome = false }
        guard !hasCome, (try? await Task.sleep(for: .seconds(wait))) != nil else { return }
        hasCome = true
      }
      // Its place moves with the field, in the field's own movement, not in this one.
      .geometryGroup()
  }
}
