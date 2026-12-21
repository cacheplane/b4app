import SwiftUI

/// A background task tile's mark, from the thread marks' family: the working mark while the task runs,
/// the same ring without its arc while a Stop is pending, the failed mark for a failure, the finished
/// mark once it completed, and the unfinished bar once it was stopped.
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
      MarkRing(box: size, line: MarkMetrics.current.workingLine, color: LLA.Color.ink.opacity(0.22))
    case .danger:
      ThreadMark(state: .failed, animated: false)
    case .finished:
      ThreadMark(state: .finished)
    case .stopped:
      StepMarkView(.bar)
    }
  }
}
