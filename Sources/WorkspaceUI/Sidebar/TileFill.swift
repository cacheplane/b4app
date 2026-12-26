import SwiftUI

/// The fill of a tile, and on the Mac of New thread and view options over the tiles: ink for a pressed
/// tile, else `surfaceRaised`, with a wash of the opposite under the pointer
/// (`SidebarMetrics.tileHover`; the phone's is none).
struct TileFill: View {
  var on = false
  var hovering = false
  @Environment(\.sidebarMetrics) private var metrics

  /// What a held tile is drawn at, which is the system's plain button's own. New thread and view options,
  /// whose buttons are AppKit's and draw no press, take it by name.
  static let pressedOpacity: Double = 0.75

  static func shape(_ metrics: SidebarMetrics) -> RoundedRectangle {
    RoundedRectangle(cornerRadius: metrics.tileRadius, style: .continuous)
  }

  var body: some View {
    let shape = Self.shape(metrics)
    shape.fill(on ? LLA.Color.ink : LLA.Color.surfaceRaised)
      .overlay {
        shape.fill((on ? LLA.Color.surface : LLA.Color.ink).opacity(hovering ? metrics.tileHover : 0))
      }
  }
}
