import QuartzCore
import WorkspaceUI

/// Optional Simulator diagnostic. Display-link gaps measure main-thread scheduling,
/// not GPU presentation. Keep sampling out of the app and the ordinary UI tests.
@MainActor final class TabFrameProbe {
  private var ticks: [CFTimeInterval] = []

  @objc private func tick(_ link: CADisplayLink) {
    ticks.append(link.timestamp)
  }

  func run(_ model: WorkspaceModel) async {
    let link = CADisplayLink(target: self, selector: #selector(tick))
    link.add(to: .main, forMode: .common)
    defer { link.invalidate() }
    try? await Task.sleep(for: .seconds(1))
    var windows: [CFTimeInterval] = []
    for index in [11, 10, 9, 8, 9, 10, 11, 12] {
      windows.append(CACurrentMediaTime())
      await model.openThread(id: "thread-\(index)", from: .tab)
      try? await Task.sleep(for: .milliseconds(650))
    }
    let gaps = zip(ticks, ticks.dropFirst()).compactMap { start, end in
      windows.contains { start < $0 + 0.32 && end >= $0 } ? (end - start) * 1000 : nil
    }.sorted()
    guard let worst = gaps.last else { return }
    print(
      "Tab frames: \(gaps.count) intervals, median \(gaps[gaps.count / 2]) ms, "
        + "p95 \(gaps[gaps.count * 95 / 100]) ms, max \(worst) ms, over 20 ms \(gaps.filter { $0 > 20 }.count)"
    )
  }
}
