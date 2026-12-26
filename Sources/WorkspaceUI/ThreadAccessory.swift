import SwiftUI
import WorkspaceProtocol

/// One small marker in a thread's row, before its time or its trailing mark: a glyph and, optionally,
/// a figure.
struct ThreadAccessory: Identifiable, Equatable, Sendable {
  enum Tint: Sendable { case running, danger, muted }
  var id: String
  /// Larger is spoken first. Ties are broken by `id`, smaller first.
  var priority: Int
  var symbol: Glyph
  /// A figure, drawn in JetBrains Mono; empty for the glyph alone.
  var text: String
  /// The glyph's colour; the text is always muted.
  var tint: Tint
  /// What VoiceOver says, such as "2 background tasks running".
  var spokenLabel: String
}

/// How wide an accessory is: pure arithmetic on `ThreadAccessoryMetrics`. No accessory is ever narrowed.
enum ThreadAccessoryLayout {
  /// JetBrains Mono's advance, in ems: every glyph is 600 of 1000 units wide.
  static let monoAdvance: CGFloat = 0.6

  /// One item's width: the glyph, and for a non-empty text the inner gap and `text.count` advances,
  /// times `scale` (Dynamic Type; 1 on the Mac), rounded up to a whole point.
  static func width(
    of item: ThreadAccessory, metrics: ThreadAccessoryMetrics, scale: CGFloat = 1
  ) -> CGFloat {
    var width = metrics.glyph
    if !item.text.isEmpty {
      width += metrics.innerGap + CGFloat(item.text.count) * monoAdvance * metrics.text
    }
    return (width * scale).rounded(.up)
  }
}

/// Accessories drawn side by side in the order given, each exactly its computed width: a glyph in its
/// tint and, for a non-empty text, the text in muted mono.
struct ThreadAccessoryRun: View {
  let items: [ThreadAccessory]
  /// Dynamic Type's scale; 1 on the Mac.
  let scale: CGFloat
  private let metrics = ThreadAccessoryMetrics.current
  @Environment(\.sidebarMetrics) private var list

  var body: some View {
    HStack(spacing: metrics.spacing * scale) {
      ForEach(items) { item in
        HStack(spacing: metrics.innerGap * scale) {
          Image(systemName: item.symbol.symbol)
            .font(.system(size: metrics.glyph * scale))
            .foregroundStyle(Self.tint(item.tint))
            // Alone where marks trail, the glyph ends where the accessory does, which can be on the
            // list's margin.
            .frame(
              width: metrics.glyph * scale, height: metrics.glyph * scale,
              alignment: list.markTrails && item.text.isEmpty ? .trailing : .center)
          if !item.text.isEmpty {
            Text(item.text)
              .font(LLAFont.rowAccessory)
              .foregroundStyle(LLA.Color.muted)
              .lineLimit(1)
              .fixedSize()
          }
        }
        .frame(
          width: ThreadAccessoryLayout.width(of: item, metrics: metrics, scale: scale), alignment: .trailing)
      }
    }
    .layoutPriority(1)
  }

  private static func tint(_ tint: ThreadAccessory.Tint) -> Color {
    switch tint {
    case .running: LLA.Color.workingGlyph
    case .danger: LLA.Color.danger
    case .muted: LLA.Color.muted
    }
  }
}

extension WorkspaceModel {
  /// What a thread's row carries in its accessories slot, any order: the background tasks' marker, by
  /// `TaskBadge`: the count while tasks run, and the glyph alone, in danger, for a failure. One id for
  /// both, so a change swaps the marker in place.
  func accessories(for thread: ConversationThread) -> [ThreadAccessory] {
    let running = thread.activity?.runningTasks ?? 0
    switch TaskBadge.of(runningTasks: running, failedTasks: thread.activity?.failedTasks ?? 0) {
    case .failed:
      return [
        ThreadAccessory(
          id: "tasks", priority: 100, symbol: .backgroundTasksAccessory, text: "", tint: .danger,
          spokenLabel: "a background task failed")
      ]
    case .running(let count):
      return [
        ThreadAccessory(
          id: "tasks", priority: 100, symbol: .backgroundTasksAccessory, text: "\(count)", tint: .running,
          spokenLabel: count == 1 ? "1 background task running" : "\(count) background tasks running")
      ]
    case .plain:
      return []
    }
  }
}
