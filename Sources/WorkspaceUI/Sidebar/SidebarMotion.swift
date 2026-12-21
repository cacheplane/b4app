import SwiftUI

/// How things enter and leave the Mac sidebar's list: a card, a row, a heading, a gap or the empty
/// line grows from nothing (or shrinks to it) over 0.32 s while it fades over 0.24 s, both ease-out.
/// Under Reduce Motion that item only fades, over 0.2 s, and nothing grows. The list never animates
/// its first drawing (`SidebarList`).
enum SidebarMotion {
  static let height: TimeInterval = 0.32
  static let opacity: TimeInterval = 0.24
  static let reduced: TimeInterval = 0.2

  /// The list's animation for a change of its items: the height's, which also moves the items around
  /// the one entering or leaving.
  ///
  /// Under Reduce Motion the items should not move. A change that only adds items gets a zero-length
  /// animation: the items after the new one jump to their places at once, and the new one fades in on
  /// its transition's own 0.2 s. A change that `removes` anything needs 0.2 s: a leaving item is drawn
  /// only for as long as its change animates (with none it vanishes at once, measured in
  /// `SidebarViewsTests`). It keeps its space while it fades, so the items after it hold and then
  /// jump; items after one that enters in the same change slide over that 0.2 s.
  static func animation(reduceMotion: Bool, removes: Bool = true) -> Animation {
    guard reduceMotion else { return .easeOut(duration: height) }
    return removes ? .easeOut(duration: reduced) : .linear(duration: 0)
  }

  /// An item's way in and out: its height opens from the top while it fades in on its own, shorter
  /// clock; under Reduce Motion a fade alone, with its own 0.2 s, so it fades even in a zero-length
  /// change.
  static func transition(reduceMotion: Bool) -> AnyTransition {
    if reduceMotion { return .opacity.animation(.easeOut(duration: reduced)) }
    return AnyTransition.modifier(active: Reveal(fraction: 0), identity: Reveal(fraction: 1))
      .combined(with: .opacity.animation(.easeOut(duration: opacity)))
  }

  /// Whether going from `old` to `new` (the items' identities) takes any item away.
  static func removes(from old: [String], to new: [String]) -> Bool {
    !Set(old).isSubset(of: Set(new))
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
