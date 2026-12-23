import SwiftUI

/// The numbers of a row's accessories slot (`ThreadAccessory`). `current` is this platform's.
struct ThreadAccessoryMetrics: Equatable, Sendable {
  var glyph: CGFloat
  var text: CGFloat
  var style: Font.TextStyle
  /// Glyph to text, inside one accessory.
  var innerGap: CGFloat
  /// Accessory to accessory.
  var spacing: CGFloat

  static let mac = ThreadAccessoryMetrics(glyph: 9, text: 10.5, style: .caption2, innerGap: 3, spacing: 8)
  static let phone = ThreadAccessoryMetrics(glyph: 10, text: 12, style: .caption, innerGap: 3, spacing: 8)

  static var current: ThreadAccessoryMetrics {
    #if os(iOS)
      .phone
    #else
      .mac
    #endif
  }
}
