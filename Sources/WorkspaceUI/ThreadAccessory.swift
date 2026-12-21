import SwiftUI
import WorkspaceProtocol

/// One small marker in a full-size row's second line: a glyph and, optionally, a figure or a word.
struct ThreadAccessory: Identifiable, Equatable, Sendable {
  enum Tint: Sendable { case running, danger, muted }
  var id: String
  /// Larger is kept longer. Ties are broken by `id`, smaller first.
  var priority: Int
  /// An SF Symbol name.
  var symbol: String
  /// A figure or one word, drawn in JetBrains Mono; may be empty.
  var text: String
  /// The glyph's colour; the text is always muted.
  var tint: Tint
  /// What VoiceOver says, such as "2 background tasks running".
  var spokenLabel: String
}

/// Which accessories line two has room for. Pure arithmetic on `ThreadRowMetrics`; no item is ever
/// narrowed, the lowest priorities drop instead.
enum ThreadAccessoryLayout {
  /// The least share of line two the status keeps while any accessory is drawn.
  static let statusShare: CGFloat = 0.4
  /// JetBrains Mono's advance, in ems: every glyph is 600 of 1000 units wide.
  static let monoAdvance: CGFloat = 0.6

  /// One item's width: the glyph, and for a non-empty text the inner gap and `text.count` advances,
  /// times `scale` (Dynamic Type; 1 on the Mac), rounded up to a whole point.
  static func width(of item: ThreadAccessory, metrics: ThreadRowMetrics, scale: CGFloat = 1) -> CGFloat {
    var width = metrics.accessoryGlyph
    if !item.text.isEmpty {
      width += metrics.accessoryInnerGap + CGFloat(item.text.count) * monoAdvance * metrics.accessoryText
    }
    return (width * scale).rounded(.up)
  }

  /// The run's width: the items' widths and `accessorySpacing * scale` between them; 0 for none.
  static func run(_ items: [ThreadAccessory], metrics: ThreadRowMetrics, scale: CGFloat = 1) -> CGFloat {
    guard !items.isEmpty else { return 0 }
    let widths = items.reduce(CGFloat(0)) { $0 + width(of: $1, metrics: metrics, scale: scale) }
    return widths + CGFloat(items.count - 1) * metrics.accessorySpacing * scale
  }

  /// The accessories line two draws on a line `line` wide, leading to trailing (lowest priority
  /// first, so the highest sits on the trailing edge and stays put as others drop).
  /// With `reservesStatus`, the run and `columnGap` must leave the status `statusShare` of the line;
  /// without it (accessibility text sizes, where the run has its own line) the run may fill the line.
  static func kept(
    _ items: [ThreadAccessory], line: CGFloat, metrics: ThreadRowMetrics, scale: CGFloat = 1,
    reservesStatus: Bool = true
  ) -> [ThreadAccessory] {
    var seen = Set<String>()
    let ordered = items.filter { seen.insert($0.id).inserted }.sorted {
      $0.priority != $1.priority ? $0.priority > $1.priority : $0.id < $1.id
    }
    let budget = reservesStatus ? line * (1 - statusShare) - metrics.columnGap : line
    var count = 0
    while count < ordered.count,
      run(Array(ordered.prefix(count + 1)), metrics: metrics, scale: scale) <= budget
    {
      count += 1
    }
    return Array(ordered.prefix(count).reversed())
  }
}

/// Accessories drawn side by side, lowest priority first, each exactly its computed width: a glyph in
/// its tint and, for a non-empty text, the text in muted mono. A full row's second line draws them, and
/// the Mac sidebar's row before its time.
struct ThreadAccessoryRun: View {
  let items: [ThreadAccessory]
  var metrics: ThreadRowMetrics = .current
  /// Dynamic Type's scale; 1 on the Mac.
  var scale: CGFloat = 1

  var body: some View {
    HStack(spacing: metrics.accessorySpacing * scale) {
      ForEach(items) { item in
        HStack(spacing: metrics.accessoryInnerGap * scale) {
          Image(systemName: item.symbol)
            .font(.system(size: metrics.accessoryGlyph * scale))
            .foregroundStyle(Self.tint(item.tint))
            .frame(width: metrics.accessoryGlyph * scale, height: metrics.accessoryGlyph * scale)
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
  /// `TaskBadge`. One id for the failure and the count, so a change swaps the marker in place.
  func accessories(for thread: ConversationThread) -> [ThreadAccessory] {
    let running = thread.activity?.runningTasks ?? 0
    switch TaskBadge.of(runningTasks: running, failedTasks: thread.activity?.failedTasks ?? 0) {
    case .failed:
      return [
        ThreadAccessory(
          id: "tasks", priority: 100, symbol: "play.fill", text: "failed", tint: .danger,
          spokenLabel: "a background task failed")
      ]
    case .running(let count):
      return [
        ThreadAccessory(
          id: "tasks", priority: 100, symbol: "play.fill", text: "\(count)", tint: .running,
          spokenLabel: count == 1 ? "1 background task running" : "\(count) background tasks running")
      ]
    case .plain:
      return []
    }
  }
}
