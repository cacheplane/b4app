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
      text: row.text, mark: CardMarkView(mark: WorkCard.Mark(row.mark)), weight: .muted, time: row.time,
      canOpen: row.canOpen, open: open, toggle: toggle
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
  /// The least width of a row that shows when its step ran as well as for how long: its words keep half of it.
  static let trackedRow: CGFloat = 480
}

/// The whole turn as a thin line, with a bar where the step ran.
struct StepTrack: View {
  let time: StepTimes

  static let size = CGSize(width: 120, height: 6)
  private static let leastBar: CGFloat = 3

  /// Where a stretch's bar is, never too short to see and never past either end.
  static func bar(_ stretch: StepTimes.Stretch) -> (x: CGFloat, width: CGFloat) {
    let width = max((stretch.to - stretch.from) * size.width, leastBar)
    return (min(stretch.from * size.width, size.width - width), width)
  }

  var body: some View {
    ZStack(alignment: .leading) {
      Rectangle().fill(LLA.Color.rule).frame(height: 1)
      ForEach(Array(time.stretches.enumerated()), id: \.offset) { _, stretch in
        let bar = Self.bar(stretch)
        Capsule().fill(time.isLongest ? LLA.Color.ink : LLA.Color.muted).frame(width: bar.width).offset(
          x: bar.x)
      }
    }
    .frame(width: Self.size.width, height: Self.size.height)
    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
  }
}

/// One step: its mark, its words, and an arrow under the pointer when it opens.
struct CardStepRow<Mark: View>: View {
  let text: String
  let mark: Mark
  let weight: WorkCard.Step.Weight
  /// Muted, at the right.
  var note: String? = nil
  /// How long an ended step took and when it ran, at the right.
  var time: StepTimes? = nil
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

  @ViewBuilder private var content: some View {
    if let time {
      ViewThatFits(in: .horizontal) {
        row(time, tracked: true)
          .frame(minWidth: CardMetrics.trackedRow, idealWidth: CardMetrics.trackedRow, maxWidth: .infinity)
        row(time, tracked: false)
      }
    } else {
      row(nil, tracked: false)
    }
  }

  private func row(_ time: StepTimes?, tracked: Bool) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: CardMetrics.markGap) {
      mark.cardMark()
      HStack(alignment: .firstTextBaseline, spacing: LLA.Space.xs + 2) {
        Text(text)
          .font(weight == .current ? LLAFont.rowStrong : LLAFont.rowMedium)
          .foregroundStyle(
            weight != .muted || hovering || open || time?.isLongest == true ? LLA.Color.ink : LLA.Color.muted
          )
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
      if let time {
        Spacer(minLength: 0)
        if tracked { StepTrack(time: time) }
        // One width for every step, so that the tracks line up.
        Text(time.widest).hidden().fixedSize().frame(minWidth: 44)
          .overlay(alignment: .trailing) {
            Text(ActivityTime.clock(time.seconds)).fixedSize()
              .foregroundStyle(time.isLongest ? LLA.Color.ink : LLA.Color.muted)
          }
          .font(LLAFont.small).monospacedDigit()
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
