import SwiftUI

/// How things enter and leave the Mac sidebar's list: a card, a row, a heading, a gap or the empty
/// line grows from nothing (or shrinks to it) over 0.32 s while it fades over 0.24 s, both ease-out.
/// Under Reduce Motion they cross-fade over 0.2 s and nothing grows. The list never animates its
/// first drawing (`SidebarList`).
enum SidebarMotion {
  static let height: TimeInterval = 0.32
  static let opacity: TimeInterval = 0.24
  static let reduced: TimeInterval = 0.2

  /// The list's animation for a change of its items: the height's, which also moves the items around
  /// the one entering or leaving.
  static func animation(reduceMotion: Bool) -> Animation {
    .easeOut(duration: reduceMotion ? reduced : height)
  }

  /// An item's way in and out: its height opens from the top while it fades in on its own, shorter
  /// clock; under Reduce Motion a fade alone.
  static func transition(reduceMotion: Bool) -> AnyTransition {
    if reduceMotion { return .opacity }
    return AnyTransition.modifier(active: Reveal(fraction: 0), identity: Reveal(fraction: 1))
      .combined(with: .opacity.animation(.easeOut(duration: opacity)))
  }
}

/// Shows the top `fraction` of its content and takes only that much height. Clipped only while it is
/// partly open, so an item at rest draws past its frame as it always has (a row's arrival slide).
private struct Reveal: ViewModifier {
  var fraction: CGFloat

  func body(content: Content) -> some View {
    RevealLayout(fraction: fraction) { content }.clipShape(RevealClip(fraction: fraction))
  }
}

/// The item's own frame while it opens or closes; fully open, a frame far larger than any item.
/// Animatable, so it clips for the whole of the opening and not only from its last frame.
private struct RevealClip: Shape {
  var fraction: CGFloat

  var animatableData: CGFloat {
    get { fraction }
    set { fraction = newValue }
  }

  func path(in rect: CGRect) -> Path {
    Path(fraction >= 1 ? rect.insetBy(dx: -10_000, dy: -10_000) : rect)
  }
}

/// A layout one subview tall times `fraction`, its subview at the top; animatable, so the height eases.
private struct RevealLayout: Layout {
  var fraction: CGFloat

  var animatableData: CGFloat {
    get { fraction }
    set { fraction = newValue }
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let subview = subviews.first else { return .zero }
    let size = subview.sizeThatFits(proposal)
    return CGSize(width: size.width, height: size.height * fraction)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let subview = subviews.first else { return }
    subview.place(
      at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
  }
}
