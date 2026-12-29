import SwiftUI
import WorkspaceProtocol

/// One plan window: the label and percent, a 4 pt bar with a mark at the share of the time gone, when the
/// allowance would run out if that is well before the reset, and the time to reset, 4 pt apart.
/// Ink on the raised surface, danger from 90% (settings connections design).
struct UsageMeter: View {
  let title: String
  let window: UsageWindow
  let pace: UsagePace?
  let now: Date

  private static let mark = CGSize(width: 2, height: 12)
  private static let ring: CGFloat = 2

  var body: some View {
    let hot = UsageFormat.isHot(window.usedPercent)
    let percent = UsageFormat.percent(window.usedPercent)
    let resets = UsageFormat.resets(window.resetsAt, now: now)
    VStack(alignment: .leading, spacing: LLA.Space.xs) {
      HStack(spacing: LLA.Space.s) {
        Text(title).foregroundStyle(LLA.Color.ink)
        Spacer(minLength: 0)
        Text(percent).monospacedDigit().foregroundStyle(hot ? LLA.Color.danger : LLA.Color.ink)
      }
      .font(LLAFont.caption)
      .lineLimit(1)
      Capsule()
        .fill(LLA.Color.surfaceRaised)
        .frame(height: 4)
        .overlay(alignment: .leading) {
          GeometryReader { proxy in
            Capsule()
              .fill(hot ? LLA.Color.danger : LLA.Color.ink)
              .frame(width: proxy.size.width * UsageFormat.fill(window.usedPercent))
            if let pace {
              Capsule()
                .fill(LLA.Color.ink)
                .frame(width: Self.mark.width, height: Self.mark.height)
                .background(Capsule().fill(LLA.Color.surface).padding(-Self.ring))
                .offset(
                  x: Self.markLeading(gone: pace.gone, width: proxy.size.width),
                  y: (proxy.size.height - Self.mark.height) / 2)
            }
          }
        }
      if let runsOut = pace?.runsOutAt {
        Text("Runs out \(UsagePace.when(runsOut, now: now))")
          .font(LLAFont.caption).foregroundStyle(LLA.Color.ink)
      }
      if let resets {
        Text(resets).font(LLAFont.caption).foregroundStyle(LLA.Color.muted).lineLimit(1)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(Self.spoken(window: window, pace: pace, now: now))
  }

  /// Where the mark's leading edge goes: centred on the time gone, and inside the bar at both ends.
  static func markLeading(gone: Double, width: CGFloat) -> CGFloat {
    max(min(width * gone - mark.width / 2, width - mark.width), 0)
  }

  static func spoken(window: UsageWindow, pace: UsagePace?, now: Date) -> String {
    [
      UsageFormat.percent(window.usedPercent) + " used",
      pace.map { UsageFormat.percent($0.gone * 100) + " of the time gone" },
      pace?.runsOutAt.map { "runs out \(UsagePace.when($0, now: now))" },
      UsageFormat.resets(window.resetsAt, now: now),
    ].compactMap { $0 }.joined(separator: ", ")
  }
}
