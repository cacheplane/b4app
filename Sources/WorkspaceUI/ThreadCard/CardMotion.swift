import SwiftUI

/// How the Mac thread's card, and the conversation over it, move. Rows open and close by their height, held to
/// the card's bottom, so what is under a row stays and everything over it moves as one; words and marks fade
/// where they stand. Under Reduce Motion places change at once and only the fades are left.
enum CardMotion {
  static let move: TimeInterval = 0.35
  static let fade: TimeInterval = 0.2
  /// Until the spring stands still, to a tenth of a point: at `move` it has a hundredth of the way to go.
  static let stands: TimeInterval = 1.6 * move
  /// From when a gap begins to open until what is in it begins to be seen.
  static let comes: TimeInterval = 0.1
  /// A command is up at least this long before the next takes its place.
  nonisolated static let commandStays: TimeInterval = 1
  /// From a turn's end until its card closes, so its last mark is seen.
  nonisolated static let settles: TimeInterval = 0.5

  /// (A zero-length one and not nil: what enters fades only in an animated change.)
  static func moving(_ reduceMotion: Bool) -> Animation {
    reduceMotion ? .linear(duration: 0) : .smooth(duration: move)
  }

  static let fading = Animation.smooth(duration: fade)

  /// A row that comes. One that goes has closed already (`ClosingRows`).
  static func opening(from edge: VerticalEdge, reduceMotion: Bool) -> AnyTransition {
    // In the card what comes is seen once there is some room for it.
    let fades = AnyTransition.opacity.animation(
      edge == .bottom && !reduceMotion ? fading.delay(comes) : fading)
    let opens = AnyTransition.modifier(
      active: CardReveal(fraction: 0, edge: edge), identity: CardReveal(fraction: 1, edge: edge))
    return .asymmetric(insertion: reduceMotion ? fades : opens.combined(with: fades), removal: .identity)
  }

  /// Words that change in place: the old go at once and the new fade in, never one over the other.
  static let words = AnyTransition.asymmetric(insertion: .opacity.animation(fading), removal: .identity)
}

/// Shows `fraction` of its content, the part at `edge`, and takes only that much height. The content itself is
/// laid out whole throughout, so no word wraps anew on the way.
struct CardReveal: ViewModifier {
  var fraction: CGFloat
  var edge: VerticalEdge

  func body(content: Content) -> some View {
    CardRevealLayout(fraction: fraction, edge: edge) { content }.clipShape(CardRevealClip(fraction: fraction))
  }
}

/// Cuts only while it opens or closes: at rest a row may draw a little past its frame.
private struct CardRevealClip: Shape {
  var fraction: CGFloat

  var animatableData: CGFloat {
    get { fraction }
    set { fraction = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let over: CGFloat = fraction >= 1 ? 40 : 0
    return Path(rect.insetBy(dx: -40, dy: -over))
  }
}

private struct CardRevealLayout: Layout {
  var fraction: CGFloat
  var edge: VerticalEdge

  var animatableData: CGFloat {
    get { fraction }
    set { fraction = newValue }
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let subview = subviews.first else { return .zero }
    // Only the width is the parent's to say: a row is as tall as it is.
    let whole =
      fraction >= 1 ? proposal : ProposedViewSize(width: proposal.width, height: nil)
    let size = subview.sizeThatFits(whole)
    return CGSize(width: size.width, height: size.height * max(0, fraction))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let subview = subviews.first else { return }
    if fraction >= 1 {
      // As it was measured. Its own height instead would have a stack inside share it out again, and a long
      // output take it from its command's row; no height at all would take the card's cap off.
      subview.place(at: bounds.origin, proposal: proposal)
      return
    }
    let whole = ProposedViewSize(width: bounds.width, height: nil)
    let height = subview.sizeThatFits(whole).height
    subview.place(
      at: CGPoint(x: bounds.minX, y: edge == .top ? bounds.minY : bounds.maxY - height), proposal: whole)
  }
}

/// The ring of a step at work, which closes and gives way to the tick (`progress` from 0 to 1).
struct RingToTick: View, Animatable {
  var progress: CGFloat
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = LLA.Metrics.mark

  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  var body: some View {
    ZStack {
      if progress <= 0 {
        StepMarkView(.working)
      } else {
        if progress < 1 {
          let line = MarkMetrics.current.workingLine
          Circle()
            .trim(from: 0, to: 0.25 + 0.75 * min(1, progress * 2))
            .stroke(LLA.Color.muted, style: StrokeStyle(lineWidth: line, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .padding(size * 0.125 + line / 2)
            .opacity(min(1, 2 - progress * 2))
        }
        StepMarkView(.check).opacity(max(0, progress * 2 - 1))
      }
    }
    .frame(width: size, height: size)
  }
}
