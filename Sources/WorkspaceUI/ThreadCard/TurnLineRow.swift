import SwiftUI
import WorkspaceProtocol

/// An ended turn's line under its reply: how it ended, what it did, how long it took, and an arrow when it
/// opens to the work. Only a failure's words are red.
struct TurnLineRow: View {
  let line: TurnLine
  /// When a usage limit ends, where that is known.
  let resets: String?
  let open: Bool
  let toggle: () -> Void
  @State private var hovering = false

  var body: some View {
    Group {
      if line.canOpen {
        Button {
          withAnimation(.none) { toggle() }
        } label: {
          content
        }
        .buttonStyle(.plain)
        #if os(macOS)
          .onHover { hovering = $0 }
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggle() }
      } else {
        // An action, even one that does nothing, would make it a button.
        content.accessibilityElement(children: .ignore)
      }
    }
    .accessibilityLabel(line.spoken(resets: resets))
    .accessibilityValue(line.canOpen ? open ? "Expanded" : "Collapsed" : "")
    .accessibilityIdentifier("turn-line")
  }

  private var content: some View {
    HStack(alignment: .firstTextBaseline, spacing: CardMetrics.markGap) {
      StepMarkView(line.drawing).cardMark()
      HStack(alignment: .firstTextBaseline, spacing: LLA.Space.xs + 2) {
        words.lineLimit(1).truncationMode(.tail)
        if line.canOpen {
          GlyphImage(open ? .disclosureOpen : .disclosureClosed, role: .indicator)
        }
      }
    }
    .font(LLAFont.rowMedium)
    .monospacedDigit()
    .foregroundStyle(hovering || open ? LLA.Color.ink : LLA.Color.muted)
    .frame(minHeight: CardMetrics.row)
    .contentShape(Rectangle())
  }

  private var words: Text {
    let words = line.words(resets: resets)
    let rest = words.rest.joined(separator: " \u{00B7} ")
    guard let lead = words.lead else { return Text(rest) }
    let said = line.isFailure ? Text(lead).foregroundStyle(LLA.Color.danger) : Text(lead)
    return rest.isEmpty ? said : Text("\(said) \u{00B7} \(rest)")
  }
}

/// A step of the plan under an opened line. One with work in it opens to that.
struct PlanStepRow: View {
  let row: DenseTranscript.PlanRow
  let open: Bool
  let toggle: () -> Void

  var body: some View {
    CardStepRow(
      text: row.text, mark: CardMarkView(mark: WorkCard.Mark(row.mark)), weight: .muted, canOpen: row.canOpen,
      open: open, toggle: toggle
    )
    .accessibilityLabel(row.spoken)
    .accessibilityIdentifier("plan-step")
  }
}

/// A step's mark, in the card and under an opened line. One gives way to the next where it stands.
struct CardMarkView: View {
  let mark: WorkCard.Mark
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      switch mark {
      case .todo: Circle().fill(LLA.Color.ghost).frame(width: 3, height: 3)
      case .step(.check) where reduceMotion: StepMarkView(.check)
      case .step(.working), .step(.check):
        RingToTick(progress: mark == .step(.check) ? 1 : 0)
          .animation(.smooth(duration: CardMotion.move), value: mark)
      case .step(let drawing): StepMarkView(drawing)
      case .asks(let state): ThreadMark(state: state, acknowledged: true)
      case .problem: StepMarkView(.bang)
      }
    }
    .animation(CardMotion.fading, value: mark)
  }
}

/// "18 earlier": shows the work a list without steps leaves out.
struct EarlierRow: View {
  let earlier: DenseTranscript.Earlier
  let open: Bool
  let toggle: () -> Void

  var body: some View {
    CardStepRow(
      text: earlier.text, mark: Color.clear, weight: .muted, canOpen: true, open: open, toggle: toggle
    )
    .accessibilityLabel(earlier.text)
    .accessibilityIdentifier("earlier-work")
  }
}

/// The card's sizes, which the line it becomes shares.
nonisolated enum CardMetrics {
  /// A step's row.
  static let row: CGFloat = 28
  /// From a mark to its words.
  static let markGap: CGFloat = 10
  static let padding: CGFloat = 16
  /// Over the first row and under the last.
  static let vertical: CGFloat = 10
  /// Under a command.
  static let underCommand: CGFloat = 6
}

/// One step: its mark, its words, and an arrow under the pointer when it opens.
struct CardStepRow<Mark: View>: View {
  let text: String
  let mark: Mark
  let weight: WorkCard.Step.Weight
  /// Muted, at the right.
  var note: String? = nil
  /// Never cut: what a request asks, and what is wrong.
  var isWhole = false
  let canOpen: Bool
  let open: Bool
  let toggle: () -> Void
  @State private var hovering = false

  var body: some View {
    if canOpen {
      Button {
        withAnimation(.none) { toggle() }
      } label: {
        content
      }
      .buttonStyle(.plain)
      .accessibilityElement(children: .ignore)
      .accessibilityAddTraits(.isButton)
      .accessibilityValue(open ? "Expanded" : "Collapsed")
      .accessibilityAction { toggle() }
      #if os(macOS)
        .onHover { hovering = $0 }
      #endif
      // It may become one that opens while the card moves: it is never drawn as both.
      .transition(.identity)
    } else {
      content.accessibilityElement(children: .ignore).transition(.identity)
    }
  }

  private var content: some View {
    HStack(alignment: .firstTextBaseline, spacing: CardMetrics.markGap) {
      mark.cardMark()
      HStack(alignment: .firstTextBaseline, spacing: LLA.Space.xs + 2) {
        Text(text)
          .font(weight == .current ? LLAFont.rowStrong : LLAFont.rowMedium)
          .foregroundStyle(weight != .muted || hovering || open ? LLA.Color.ink : LLA.Color.muted)
          .contentTransition(.identity)
          .animation(CardMotion.fading, value: weight)
          .lineLimit(isWhole ? nil : weight == .current ? 2 : 1)
          .truncationMode(.tail)
          .fixedSize(horizontal: false, vertical: true)
        if canOpen {
          GlyphImage(open ? .disclosureOpen : .disclosureClosed, role: .indicator)
            .foregroundStyle(LLA.Color.muted)
            .opacity(hovering || open ? 1 : 0)
        }
      }
      if let note {
        Spacer(minLength: 0)
        Text(note).font(LLAFont.small).monospacedDigit().foregroundStyle(LLA.Color.muted).fixedSize()
      }
    }
    .padding(.vertical, LLA.Space.xs + 1)
    .frame(maxWidth: .infinity, minHeight: CardMetrics.row, alignment: .leading)
    .contentShape(Rectangle())
  }
}

extension View {
  /// A mark in its 12 pt box, centred on the first line of the words beside it.
  func cardMark() -> some View {
    modifier(CardMark())
  }
}

private struct CardMark: ViewModifier {
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = LLA.Metrics.mark

  func body(content: Content) -> some View {
    content
      .frame(width: size, height: size)
      .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + $0.height / 3 }
      .accessibilityHidden(true)
  }
}
