import SwiftUI
import WorkspaceProtocol

/// The face of one small menu of a composer (`ComposerChoicesRow`): a ghosted icon, the choice on one
/// line, and a small arrow when it opens something. The words and the arrow take the colour around them,
/// so a hovered choice's go to ink.
struct ChoiceLabel: View {
  enum Icon {
    case folder
    case shield
    case mark(ConnectionKind)
  }

  /// The Mac's is tighter, and so is its `spacing`: at the narrowest line "Default model" is whole beside
  /// "Bypass permissions".
  static func horizontalInset(_ style: ComposerChoicesRow.Style) -> CGFloat {
    style == .mac ? 6 : LLA.Space.s
  }

  /// The least a folder is cut to, its icon and arrow included; it grows with the text.
  static func folderFloor(_ style: ComposerChoicesRow.Style) -> CGFloat {
    style == .mac ? 116 : 104
  }

  /// The least the iPhone's model is cut to, its logo and arrow included.
  static let phoneModelFloor: CGFloat = 76

  var icon: Icon? = nil
  let text: String
  let opens: Bool
  let style: ComposerChoicesRow.Style
  /// The words are left out while there is an icon to stand for them.
  var iconOnly = false
  /// Where the words are cut when they do not fit.
  var cut: Text.TruncationMode = .tail
  /// The width the label can be cut to, its icon and arrow included; nil has none.
  var floor: CGFloat? = nil
  /// The words' own font; nil is the style's.
  var font: Font? = nil
  /// Grows the icon and the arrow with the words, as `RuntimeMark` grows; 1 on the Mac.
  @ScaledMetric(relativeTo: .body) private var growth: CGFloat = 1

  var body: some View {
    Group {
      if let floor {
        GivesWay(floor: floor * growth) { face }
      } else {
        face
      }
    }
    .contentShape(Rectangle())
    // One element: the Mac otherwise makes a menu button of the icon, the words and the arrow each.
    .accessibilityElement(children: .ignore)
  }

  /// Between the icon, the words and the arrow.
  private var spacing: CGFloat { style == .mac ? 5 : 6 }

  private var face: some View {
    HStack(spacing: spacing) {
      drawnIcon
      if icon == nil || !iconOnly {
        Text(text).lineLimit(1).truncationMode(cut)
      }
      if opens {
        // Under the indicator role's size: the line's widths were fitted to it (D-356).
        Image(systemName: Glyph.opensMenu.symbol)
          .font(.system(size: 8 * growth, weight: .semibold))
          .opacity(0.65)
      }
    }
    .font(font ?? (style == .mac ? LLAFont.caption : LLAFont.small))
    .padding(.horizontal, Self.horizontalInset(style))
    .padding(.vertical, LLA.Space.xs)
    .frame(minHeight: style == .phone ? 44 : 24)
  }

  @ViewBuilder private var drawnIcon: some View {
    switch icon {
    case .folder: symbol(.folder)
    case .shield: symbol(.permission)
    case .mark(let kind): RuntimeMark(kind: kind, height: 12)
    case nil: EmptyView()
    }
  }

  private func symbol(_ glyph: Glyph) -> some View {
    GlyphImage(glyph, role: .fitted(12 * growth))
      .foregroundStyle(LLA.Color.ghost)
  }
}

/// A choice as a system menu whose face is `label`.
struct ChoiceMenu<Items: View>: View {
  /// What VoiceOver calls it, and the choice it reads.
  let title: String
  let spoken: String
  let id: String
  let label: ChoiceLabel
  @ViewBuilder let items: () -> Items

  var body: some View {
    Menu(content: items) { label }
      .pickerMenu()
      .accessibilityLabel(title)
      .accessibilityValue(spoken)
      .accessibilityIdentifier(id)
  }
}

/// One subview that is the first to give way. Asked for its ideal width it says `floor`, or its own width
/// when that is less, so a `ViewThatFits` counts a line as fitting while this can still be cut; laid out,
/// it takes what it is offered between that and its own width. `keepsWidth(_:)` has the same floor but an
/// ideal of the whole width.
struct GivesWay: Layout {
  var floor: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let view = subviews.first else { return .zero }
    let natural = view.sizeThatFits(.unspecified).width
    let least = min(natural, floor)
    let width = min(max(proposal.width ?? least, least), natural)
    let height = view.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height
    return CGSize(width: width, height: height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}
