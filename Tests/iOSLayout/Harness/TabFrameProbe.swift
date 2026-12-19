import Foundation
import QuartzCore
import WorkspaceUI

/// Optional Simulator diagnostic. Display-link gaps measure main-thread scheduling,
/// not GPU presentation. Keep sampling out of the app and the ordinary UI tests.
@MainActor final class TabFrameProbe {
  private var ticks: [CFTimeInterval] = []

  @objc private func tick(_ link: CADisplayLink) {
    ticks.append(link.timestamp)
  }

  func run(_ model: WorkspaceModel, sync: (@Sendable (Int) -> Void)?) async {
    let link = CADisplayLink(target: self, selector: #selector(tick))
    link.add(to: .main, forMode: .common)
    defer { link.invalidate() }
    try? await Task.sleep(for: .seconds(1))
    let environment = ProcessInfo.processInfo.environment
    let large = environment["LAYOUT_TAB_LARGE"] == "1"
    let checkDraft = large && environment["LAYOUT_TAB_DRAFTS"] == "1"
    var windows: [CFTimeInterval] = []
    var ready: [CFTimeInterval] = []
    for index in [11, 10, 9, 8, 9, 10, 11, 12] {
      let start = CACurrentMediaTime()
      windows.append(start)
      model.requestTab("thread-\(index)")
      let pass = windows.count
      let burst = sync.map { sync in
        Task.detached {
          try? await Task.sleep(for: .milliseconds(65))
          sync(pass)
        }
      }
      while model.detail?.thread.id != "thread-\(index)", CACurrentMediaTime() - start < 3 {
        try? await Task.sleep(for: .milliseconds(10))
      }
      let loaded = CACurrentMediaTime()
      ready.append(loaded)
      guard model.detail?.thread.id == "thread-\(index)" else {
        print("Tab probe stopped: thread-\(index) did not open")
        return
      }
      try? await Task.sleep(for: .milliseconds(650))
      await burst?.value
      guard model.detail?.thread.id == "thread-\(index)",
        !large || model.detail?.items.count == 201,
        !checkDraft || model.composerText == "Draft \(index)"
      else {
        print("Tab probe stopped: unexpected thread, history or draft on thread-\(index)")
        return
      }
      var stalls: [String] = []
      for (a, b) in zip(ticks, ticks.dropFirst()) where b >= start {
        let duration = (b - a) * 1000
        if duration > 16.7 {
          stalls.append(String(format: "%.1f:+%.2f", (a - start) * 1000, duration))
        }
      }
      print(
        "Tab \(index) items \(model.detail?.items.count ?? -1) detail \(Int((loaded-start)*1000)) ms gaps \(stalls)"
      )
    }
    // Retain the original 320 ms comparison. Include the full handoff too,
    // so a stall just after motion ends cannot disappear from the results.
    report("Tab landing", windows: zip(windows, ready).map { ($0 + 0.30, $1 + 0.15) })
    report("Tab motion", windows: windows.map { ($0, $0 + 0.30) })
    report("Tab frames", windows: windows.map { ($0, $0 + 0.32) })
    report("Tab extended", windows: zip(windows, ready).map { ($0, $1 + 0.60) })
    report("Tab handoff", windows: zip(windows, ready).map { ($0, $1 + 0.15) })
  }

  private func report(_ name: String, windows: [(CFTimeInterval, CFTimeInterval)]) {
    let gaps = zip(ticks, ticks.dropFirst()).compactMap { start, end in
      windows.contains { start < $0.1 && end >= $0.0 } ? (end - start) * 1000 : nil
    }.sorted()
    guard let worst = gaps.last else { return }
    print(
      "\(name): \(gaps.count) intervals, median \(gaps[gaps.count / 2]) ms, "
        + "p95 \(gaps[gaps.count * 95 / 100]) ms, max \(worst) ms, over 20 ms \(gaps.filter { $0 > 20 }.count), "
        + "over 16.7 ms \(gaps.filter { $0 > 16.7 }.count)"
    )
  }
}
