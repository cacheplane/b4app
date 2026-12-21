import SwiftUI
import WorkspaceProtocol

/// A connection's or a B4 project's state as one 16 pt icon of the thread marks' family: the finished
/// mark (connected), the working mark (checking), the failed "!" (needs you), or a ghost ring (not
/// checked), the family's diameter in the icon's box. The words are the accessibility label and the
/// hover help, never visible text (settings connections design).
struct LLAStatusIcon: View {
  let status: LLAStatus
  /// The hover help when it says more than the label (a failure's reason).
  var detail: String?
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = 16

  var body: some View {
    glyph
      .frame(width: size, height: size)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(status.label)
      .accessibilityValue(detail ?? "")
      .help(detail.map { "\(status.label): \($0)" } ?? status.label)
  }

  @ViewBuilder private var glyph: some View {
    if let state = status.threadState {
      ThreadMark(state: state, box: 16)
    } else {
      MarkRing(box: size, line: MarkMetrics.current.ringLine, color: LLA.Color.ghost)
    }
  }
}

extension LLAStatus {
  /// The family's drawing for a connection: connected is finished, needs attention is failed, checking
  /// is working; `nil` is the ghost ring (not checked).
  var threadState: ThreadState? {
    switch self {
    case .ok: return .finished
    case .attention: return .failed
    case .busy: return .working
    case .idle: return nil
    }
  }
}
