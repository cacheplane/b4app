import SwiftUI

/// The one rule for what stands over the iPhone's message field: a scroll view as tall as its content up to
/// `most`, or as the room it is offered when that is less, but never under `least` unless its content is. The bar
/// at the bottom of the screen is offered the room over the keyboard, so the field keeps its place, and what does
/// not fit is scrolled to. Offered no height at all it is whole: something around it scrolls (`OverField`).
struct SharedRoom: Layout {
  /// One control and a line of words beside it, at the standard text sizes; at the largest, one of the two.
  static let least = 1.75 * LLA.Metrics.control
  var most = CGFloat.infinity
  var least = Self.least

  func height(of content: CGFloat, in room: CGFloat?) -> CGFloat {
    guard let room else { return content }
    return min(content, most, max(least, room))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let content = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    return CGSize(
      width: proposal.width ?? content.width, height: height(of: content.height, in: proposal.height))
  }

  /// A second view, if there is one, is as tall as the room itself, to read it.
  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    for probe in subviews.dropFirst() {
      let height = proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? bounds.height
      probe.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: height))
    }
  }
}

/// What stands over the message field (`OverField`), and the field, which comes first: a long draft leaves the
/// other a least height, and a field that cannot be that short has the room it needs.
struct FieldFirst: Layout {
  /// The room the field leaves, and the height of each.
  private func share(
    _ proposal: ProposedViewSize, _ subviews: Subviews
  ) -> (
    room: CGFloat, over: CGFloat, field: CGFloat
  ) {
    func height(_ index: Int, in room: CGFloat) -> CGFloat {
      subviews[index].sizeThatFits(ProposedViewSize(width: proposal.width, height: room)).height
    }
    let all = proposal.height ?? .infinity
    let field = height(1, in: max(0, all - height(0, in: SharedRoom.least)))
    let room = max(0, all - field)
    return (room, height(0, in: room), field)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let share = share(proposal, subviews)
    return CGSize(
      width: proposal.width ?? subviews[1].sizeThatFits(.unspecified).width, height: share.over + share.field)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let share = share(ProposedViewSize(width: bounds.width, height: proposal.height), subviews)
    subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: share.room))
    subviews[1].place(
      at: CGPoint(x: bounds.minX, y: bounds.minY + share.over),
      proposal: ProposedViewSize(width: bounds.width, height: share.field))
  }
}

/// Everything over a thread's message field, top to bottom. Each part that scrolls has a `SharedRoom` of its own
/// and they share what the field leaves. Where even their least heights are more than that, they are all whole in
/// one scroll as tall as the room, however little (a phone on its side), so the field is never pushed. The same
/// views stand in both, so what the owner has typed in a request stays.
struct OverField<Content: View>: View {
  /// The first request there. The scroll goes to its top when it is another one, as the request's own list does.
  let first: String?
  @ViewBuilder let content: Content
  /// What the field leaves. It does not depend on what is drawn here: the field comes first.
  @State private var room: CGFloat?
  /// The parts are in one scroll.
  @State private var scrolls = false
  @State private var position = ScrollPosition(edge: .top)

  var body: some View {
    SharedRoom(least: 0) {
      ScrollView {
        PartsInRoom(room: room) { VStack(spacing: 0) { content } }
      }
      .scrollPosition($position)
      .onChange(of: first) { position.scrollTo(edge: .top) }
      .scrollBounceBehavior(.basedOnSize)
      // Nothing is over its edges while the parts share the room, but a card's shadow is.
      .scrollClipDisabled(!scrolls)
      .onScrollGeometryChange(for: Bool.self) {
        $0.contentSize.height > $0.containerSize.height + 0.5
      } action: {
        scrolls = $1
      }
      .accessibilityIdentifier("over-field")
      Color.clear
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { room = $0 }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // Under the parts: it must not come between them and a touch.
        .zIndex(-1)
    }
  }
}

/// Offers one view `room`, and no height at all where it cannot be that short.
private struct PartsInRoom: Layout {
  let room: CGFloat?

  private func proposal(_ width: CGFloat?, _ subviews: Subviews) -> ProposedViewSize {
    let shared = ProposedViewSize(width: width, height: room ?? .infinity)
    guard let room, subviews[0].sizeThatFits(shared).height > room + 0.5 else { return shared }
    return ProposedViewSize(width: width, height: nil)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    subviews[0].sizeThatFits(self.proposal(proposal.width, subviews))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews[0].place(at: bounds.origin, proposal: self.proposal(bounds.width, subviews))
  }
}
