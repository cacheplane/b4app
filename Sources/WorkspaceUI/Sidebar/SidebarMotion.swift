import SwiftUI

/// How things enter and leave the Mac sidebar's list: a card, a row, a heading, a gap or the empty
/// line grows from nothing (or shrinks to it) over 0.32 s while it fades over 0.24 s, both ease-out.
/// Under Reduce Motion nothing moves: every change lands at once, so no row slides and nothing grows;
/// an item that enters fades in over 0.2 s and one that leaves goes at once. A thread that changes
/// state leaves its old place at once and fades in at its new one. The list never animates its first
/// drawing (`SidebarList`).
enum SidebarMotion {
  static let height: TimeInterval = 0.32
  static let opacity: TimeInterval = 0.24
  static let reduced: TimeInterval = 0.2

  /// The list's animation for a change of its items: the height's, which also moves the items around
  /// the one entering or leaving. Under Reduce Motion a zero-length one, so every item jumps to its
  /// place. (It is not nil: an entering item's fade runs only in an animated change.)
  static func animation(reduceMotion: Bool) -> Animation {
    reduceMotion ? .linear(duration: 0) : .easeOut(duration: height)
  }

  /// An entering item's fade: 0.24 s, or 0.2 s under Reduce Motion.
  static func insertionFade(reduceMotion: Bool) -> Animation {
    .easeOut(duration: reduceMotion ? reduced : opacity)
  }

  /// A leaving item's fade: 0.24 s, or none under Reduce Motion, where it goes at once. A leaving item
  /// is drawn only while its change animates, and a change long enough for it to fade would slide the
  /// items around it.
  static func removalFade(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .easeOut(duration: opacity)
  }

  /// An item's way in and out: its height opens from the top (or closes) while it fades on its own,
  /// shorter clock; under Reduce Motion it fades in only, and nothing grows.
  static func transition(reduceMotion: Bool) -> AnyTransition {
    let fade = AnyTransition.asymmetric(
      insertion: .opacity.animation(insertionFade(reduceMotion: reduceMotion)),
      removal: removalFade(reduceMotion: reduceMotion).map { .opacity.animation($0) } ?? .identity)
    if reduceMotion { return fade }
    return AnyTransition.modifier(active: Reveal(fraction: 0), identity: Reveal(fraction: 1))
      .combined(with: fade)
  }

  /// A card's content changing in place (the fallback giving way to the brief, one request to the
  /// next): the new content fades in as an entering item does and the old goes at once, so the two are
  /// never drawn over each other. Under Reduce Motion it changes at once.
  static func contentTransition(reduceMotion: Bool) -> AnyTransition {
    reduceMotion
      ? .identity
      : .asymmetric(insertion: .opacity.animation(insertionFade(reduceMotion: false)), removal: .identity)
  }
}

extension View {
  /// Turns `animates` on once the list this is on has drawn the connected model's threads, after that
  /// pass, and off while the link is down, so neither the first load nor a reconnect's eases in.
  func startsAnimating(_ animates: Binding<Bool>, linkReady: Bool) -> some View {
    task(id: linkReady) {
      guard linkReady else {
        animates.wrappedValue = false
        return
      }
      await Task.yield()
      animates.wrappedValue = true
    }
  }
}

/// Shows the top `fraction` of its content and takes only that much height. While it is partly open
/// only the bottom is cut, where the reveal has reached; sideways and above, the clip reaches out to the
/// sidebar's gutter, so a card's or a row's fill (2 pt past the item's frame on each side), its edge,
/// its corners and its shadows are whole while it opens or closes.
///
/// Every item keeps this layout and clip at rest too: `AnyTransition.modifier` applies its identity
/// modifier for the item's whole life, and a modifier that came or went at the transition's end would
/// change the view's structure and rebuild it (restarting a working mark's turn). At rest the clip
/// reaches to the gutter sideways and `restReach` above and below, the most anything drawn outside
/// the item needs: a row's 12 pt arrival slide and a card's shadows.
struct Reveal: ViewModifier {
  var fraction: CGFloat

  /// How far past an item at rest its drawing can reach.
  nonisolated static let restReach: CGFloat = 24
  /// How far sideways the clip reaches: the sidebar's gutter, `SidebarRow.sidebarPadding` on the Mac,
  /// the only place the list is drawn (that constant is the Mac's alone, so the iPhone's build cannot
  /// name it; `SidebarCardTests` pins the two equal).
  nonisolated static let sideReach: CGFloat = 10

  func body(content: Content) -> some View {
    RevealLayout(fraction: fraction) { content }.clipShape(RevealClip(fraction: fraction))
  }
}

/// The item's frame, reaching out to the gutter sideways and `Reveal.restReach` above, and cut at its
/// bottom while it opens or closes; fully open, `Reveal.restReach` below it too. Animatable, so
/// it cuts the bottom for the whole of the opening and not only from its last frame.
private struct RevealClip: Shape {
  var fraction: CGFloat

  var animatableData: CGFloat {
    get { fraction }
    set { fraction = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let side = Reveal.sideReach
    let reach = Reveal.restReach
    let below = fraction >= 1 ? reach : 0
    return Path(
      CGRect(
        x: rect.minX - side, y: rect.minY - reach, width: rect.width + 2 * side,
        height: rect.height + reach + below))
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
