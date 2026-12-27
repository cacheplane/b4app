import SwiftUI

/// What an icon the app draws is for, which fixes its size and weight. Sizes are points at the default
/// text size. Colour is the call site's to follow, and no test holds it: muted, ink for a surface's main
/// action or a state that is on, danger for delete and failure, and the label's own beside one in the accent
/// or in danger.
public enum GlyphRole: Equatable, Sendable {
  /// A button that is only an icon.
  case control
  /// On a filled disc or on glass, at the button style's own size, as drawn.
  case controlOnFill(CGFloat)
  /// Beside a label, in the label's font.
  case inline
  /// A chevron or a tick.
  case indicator
  /// In a key's cap (D-221).
  case keyCap
  /// In a thread row's accessories (D-307).
  case accessory
  /// Inside a drawn shape, at a fraction of it, as drawn.
  case fitted(CGFloat)

  /// The width an inline glyph is centred in, so the labels under each other start together.
  static let leadColumn: CGFloat = 18

  struct Spec: Equatable {
    /// Nil is the surrounding label's font.
    var size: CGFloat?
    var weight: Font.Weight?
    /// The style the size grows with.
    var textStyle: Font.TextStyle
  }

  func spec(phone: Bool) -> Spec {
    switch self {
    case .control: Spec(size: phone ? 18 : 14, weight: .regular, textStyle: .body)
    case .controlOnFill(let size): Spec(size: size, weight: .semibold, textStyle: .body)
    case .inline: Spec(size: nil, weight: nil, textStyle: .body)
    case .indicator:
      Spec(size: phone ? 13 : 10, weight: .semibold, textStyle: phone ? .footnote : .caption2)
    case .keyCap: Spec(size: 10.5, weight: .medium, textStyle: .caption2)
    case .accessory: Self.accessorySpec(phone ? .phone : .mac)
    case .fitted(let size): Spec(size: size, weight: .regular, textStyle: .body)
    }
  }

  private static func accessorySpec(_ metrics: ThreadAccessoryMetrics) -> Spec {
    Spec(size: metrics.glyph, weight: .regular, textStyle: metrics.style)
  }

  /// Whether Dynamic Type grows the glyph here. A size the container gives has that growth in it already
  /// where the container grows (a constant one is a button only the Mac draws, where text does not grow),
  /// and a cap does not grow.
  var growsWithText: Bool {
    switch self {
    case .control, .inline, .indicator, .accessory: true
    case .controlOnFill, .keyCap, .fitted: false
    }
  }

  /// This platform's.
  var spec: Spec {
    #if os(iOS)
      spec(phone: true)
    #else
      spec(phone: false)
    #endif
  }
}

/// A glyph drawn in a role. `inline` inherits the font around it and is centred in the lead column.
public struct GlyphImage: View {
  private let glyph: Glyph
  private let role: GlyphRole
  @ScaledMetric private var size: CGFloat
  @ScaledMetric(relativeTo: .body) private var leadColumn = GlyphRole.leadColumn

  public init(_ glyph: Glyph, role: GlyphRole) {
    self.glyph = glyph
    self.role = role
    let spec = role.spec
    _size = ScaledMetric(wrappedValue: spec.size ?? 0, relativeTo: spec.textStyle)
  }

  public var body: some View {
    let image = Image(systemName: glyph.symbol)
    let spec = role.spec
    if let fixed = spec.size {
      image.font(.system(size: role.growsWithText ? size : fixed, weight: spec.weight))
    } else {
      image.frame(width: leadColumn)
    }
  }
}
