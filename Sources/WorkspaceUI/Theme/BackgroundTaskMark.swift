import SwiftUI

/// A background task tile's mark: the thread's working ring while the task runs, the same ring without
/// its arc while a Stop is pending, a danger dot for a failure, the finished dot once it ended.
struct BackgroundTaskMark: View {
  let mark: BackgroundTaskTileModel.Mark
  let animated: Bool

  init(_ mark: BackgroundTaskTileModel.Mark, animated: Bool = true) {
    self.mark = mark
    self.animated = animated
  }

  @ScaledMetric(relativeTo: .body) private var size: CGFloat = LLA.Metrics.mark

  var body: some View {
    switch mark {
    case .running:
      ThreadMark(state: .working, animated: animated)
    case .stopping:
      Circle().stroke(LLA.Color.ink.opacity(0.22), lineWidth: 1.5 * size / 12)
        .frame(width: 6.5 * size / 12, height: 6.5 * size / 12)
        .frame(width: size, height: size)
    case .danger:
      Circle().fill(LLA.Color.danger).frame(width: 8, height: 8)
        .frame(width: size, height: size)
    case .finished:
      ThreadMark(state: .finished)
    }
  }
}
