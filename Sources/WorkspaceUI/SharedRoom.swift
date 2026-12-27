import SwiftUI

/// The one rule for what stands over the iPhone's message field: a scroll view as tall as its content up to
/// `most`, or as the room it is offered when that is less, but never under `least` unless its content is. The bar
/// at the bottom of the screen is offered the room over the keyboard, so the field keeps its place, and what does
/// not fit is scrolled to.
struct SharedRoom: Layout {
  /// One control and a line of words beside it, at the standard text sizes; at the largest, one of the two.
  static let least = 1.75 * LLA.Metrics.control
  var most = CGFloat.infinity

  func height(of content: CGFloat, in room: CGFloat?) -> CGFloat {
    min(content, most, max(Self.least, room ?? .infinity))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let content = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    return CGSize(
      width: proposal.width ?? content.width, height: height(of: content.height, in: proposal.height))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}
