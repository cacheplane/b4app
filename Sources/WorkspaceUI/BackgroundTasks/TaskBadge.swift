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

  /// What VoiceOver says after the name of the Mac's button and of the iPhone's capsule.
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
  let glyph: Glyph

  /// How far the dot hangs past the glyph's box, to the right and above.
  static let dotOverhang = LLA.Metrics.badgeDot / 3

  var body: some View {
    switch badge {
    case .running(let count):
      HStack(spacing: LLA.Metrics.badgeGap) {
        ThreadMark(state: .working)
        Text("\(count)").font(LLAFont.badgeCount).foregroundStyle(LLA.Color.ink).monospacedDigit()
      }
    case .failed:
      image
        .overlay(alignment: .topTrailing) {
          Circle().fill(LLA.Color.danger)
            .frame(width: LLA.Metrics.badgeDot, height: LLA.Metrics.badgeDot)
            .offset(x: Self.dotOverhang, y: -Self.dotOverhang)
        }
    case .plain:
      image
    }
  }

  /// The iPhone's is a bar item, whose symbol the system sizes.
  private var image: some View {
    #if os(macOS)
      GlyphImage(glyph, role: .control)
    #else
      Image(systemName: glyph.symbol)
    #endif
  }
}
