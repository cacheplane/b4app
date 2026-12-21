import SwiftUI

/// The status marks' numbers, in points. `current` is this platform's.
struct MarkMetrics: Equatable, Sendable {
  /// The disc's diameter.
  var disc: CGFloat
  /// The ring's line.
  var ringLine: CGFloat
  /// The line of a figure (question, bang, check) drawn inside a disc.
  var figureLine: CGFloat
  /// The working mark's line.
  var workingLine: CGFloat
  /// A step glyph's disc line.
  var stepLine: CGFloat
  /// A step glyph's figure line.
  var glyphLine: CGFloat

  static let mac = MarkMetrics(
    disc: 9, ringLine: 1.0, figureLine: 0.95, workingLine: 1.25, stepLine: 1.1, glyphLine: 1.0)

  static let phone = MarkMetrics(
    disc: 10.5, ringLine: 1.2, figureLine: 1.1, workingLine: 1.4, stepLine: 1.3, glyphLine: 1.15)

  /// `.mac` on macOS, `.phone` everywhere else.
  static var current: MarkMetrics {
    #if os(macOS)
      .mac
    #else
      .phone
    #endif
  }

  /// The scale the disc marks are drawn at about the box's centre: `disc / 10.5`.
  var discScale: CGFloat { disc / 10.5 }
}
