import SwiftUI

/// What a surface shows for a thread's background tasks. A failure comes first on every surface: the
/// Mac's toolbar button, the row's accessory and the iPhone's capsule share this one rule.
enum TaskBadge: Equatable {
  case running(Int)
  case failed
  case plain

  static func of(runningTasks: Int, failedTasks: Int) -> TaskBadge {
    if failedTasks > 0 { return .failed }
    if runningTasks > 0 { return .running(runningTasks) }
    return .plain
  }

  /// What VoiceOver says after "Background tasks", on the Mac's button and the iPhone's capsule.
  var accessibilityValue: String? {
    switch self {
    case .running(let count): "\(count) running"
    case .failed: "A task failed"
    case .plain: nil
    }
  }
}

/// The badge drawn: the working ring with a mono count, the glyph with a danger dot, or the glyph alone.
struct TaskBadgeLabel: View {
  let badge: TaskBadge
  let glyph: String

  var body: some View {
    switch badge {
    case .running(let count):
      HStack(spacing: LLA.Metrics.badgeGap) {
        ThreadMark(state: .working)
        Text("\(count)").font(LLAFont.badgeCount).foregroundStyle(LLA.Color.ink).monospacedDigit()
      }
    case .failed:
      Image(systemName: glyph)
        .overlay(alignment: .topTrailing) {
          Circle().fill(LLA.Color.danger)
            .frame(width: LLA.Metrics.badgeDot, height: LLA.Metrics.badgeDot)
            .offset(x: LLA.Metrics.badgeDot / 3, y: -LLA.Metrics.badgeDot / 3)
        }
    case .plain:
      Image(systemName: glyph)
    }
  }
}
