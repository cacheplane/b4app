#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Testing

  @testable import WorkspaceUI

  /// A fence's cost while it streams grows linearly with its code: a Swift block arrives 24 characters a
  /// tick into a hosted `CodeFence`, laid out after each, at n lines and at 16n, five rounds interleaved.
  /// Linear work gives a ratio of about 16 and a block laid out whole on every tick about 256, so
  /// `long < short * 64` holds with room for noise and fails on the quadratic case. Wall time, since the
  /// layout is the cost. `B4APP_TIMING_DIR=<dir>` also writes the numbers to
  /// `<dir>/code-fence-streaming.json`.
  @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_TIMING"] != nil)) @MainActor
  struct CodeFenceTimingTests {
    private static let line = #"    let value = items.map { "\($0.name)" }.count + 42 // keep the total"#

    @Test func aFenceStreamingALongBlockIsLinear() throws {
      let n = 20
      var short = Duration.seconds(1_000)
      var long = Duration.seconds(1_000)
      for _ in 0..<5 {
        short = min(short, stream(lines: n))
        long = min(long, stream(lines: 16 * n))
      }
      let ratio = (long / short)
      #expect(long < short * 64, "16n took \(ratio)x n (n \(short), 16n \(long))")
      if let directory = ProcessInfo.processInfo.environment["B4APP_TIMING_DIR"] {
        func ms(_ duration: Duration) -> Double {
          Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }
        let numbers: [String: Double] = [
          "n": Double(n), "shortMs": ms(short), "longMs": ms(long), "ratio": ratio,
        ]
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: numbers, options: [.sortedKeys, .prettyPrinted])
          .write(to: URL(fileURLWithPath: "\(directory)/code-fence-streaming.json"))
      }
    }

    /// The time to stream `lines` lines into an open fence, 24 characters a tick, and close it.
    private func stream(lines: Int) -> Duration {
      let text = String(repeating: Self.line + "\n", count: lines)
      let host = NSHostingView(rootView: fence(""))
      host.frame = CGRect(x: 0, y: 0, width: 720, height: 480)
      host.layoutSubtreeIfNeeded()
      let clock = ContinuousClock()
      let start = clock.now
      var shown = text.startIndex
      while shown < text.endIndex {
        shown = text.index(shown, offsetBy: 24, limitedBy: text.endIndex) ?? text.endIndex
        host.rootView = fence(String(text[..<shown]))
        host.layoutSubtreeIfNeeded()
      }
      host.rootView = fence(text, open: false)
      host.layoutSubtreeIfNeeded()
      return clock.now - start
    }

    private func fence(_ code: String, open: Bool = true) -> CodeFence {
      CodeFence(language: "swift", code: code, copyable: !open)
    }
  }
#endif
