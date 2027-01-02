import CoreText
import Foundation
import SwiftUI
import Testing

@testable import WorkspaceUI

private func item(_ id: String, _ priority: Int, _ text: String) -> ThreadAccessory {
  ThreadAccessory(
    id: id, priority: priority, symbol: .backgroundTasksAccessory, text: text, tint: .muted, spokenLabel: id)
}
private let mac = ThreadAccessoryMetrics.mac

@Suite struct ThreadAccessoryTests {
  @Test func anItemIsItsGlyphAGapAndItsMonoText() {
    // Mac: 9 + 3 + 0.6 * 10.5 per character, rounded up.
    #expect(ThreadAccessoryLayout.width(of: item("x", 0, "2"), metrics: mac) == 19)  // 18.3
    #expect(ThreadAccessoryLayout.width(of: item("x", 0, "12"), metrics: mac) == 25)  // 24.6
    #expect(ThreadAccessoryLayout.width(of: item("x", 0, "failed"), metrics: mac) == 50)  // 49.8
    #expect(ThreadAccessoryLayout.width(of: item("x", 0, ""), metrics: mac) == 9)  // the glyph alone
    // iPhone: 10 + 3 + 0.6 * 12 per character; Dynamic Type scales the whole item.
    #expect(ThreadAccessoryLayout.width(of: item("x", 0, "2"), metrics: .phone) == 21)  // 20.2
    #expect(ThreadAccessoryLayout.width(of: item("x", 0, "2"), metrics: .phone, scale: 1.5) == 31)  // 30.3
  }

  /// A failure is the glyph alone, and as wide; running tasks keep their count.
  @MainActor @Test func aFailureIsTheGlyphAlone() async throws {
    let model = try await ListFixture.model()
    var thread = try #require(model.threads.first { $0.id == "quiet" })
    thread.activity?.runningTasks = 2
    let running = try #require(model.accessories(for: thread).first)
    #expect(running.text == "2" && running.symbol == .backgroundTasksAccessory && running.tint == .running)
    #expect(running.spokenLabel == "2 background tasks running")
    thread.activity?.failedTasks = 1
    let failed = try #require(model.accessories(for: thread).first)
    #expect(failed.text.isEmpty && failed.symbol == .backgroundTasksAccessory && failed.tint == .danger)
    #expect(failed.spokenLabel == "a background task failed")
    #expect(ThreadAccessoryLayout.width(of: failed, metrics: mac) == mac.glyph)
    await model.disconnect()
  }

  #if os(macOS)
    /// The glyph alone ends where its box does only where marks trail, on the Mac; by the phone's numbers
    /// it is centred in its box, as a glyph with a count is.
    @MainActor @Test func theGlyphAloneIsCentredOnThePhone() throws {
      let rect = CGRect(x: 0, y: 0, width: 29, height: 29)
      func ink<V: View>(_ view: V) throws -> ClosedRange<CGFloat> {
        try #require(
          SidebarPixels.inkColumns(
            of: view.padding(10).background(LLA.Color.bg), in: rect))
      }
      func run(_ metrics: SidebarMetrics) -> some View {
        ThreadAccessoryRun(items: [item("x", 0, "")], scale: 1).environment(\.sidebarMetrics, metrics)
      }
      func glyph(_ alignment: Alignment) -> some View {
        Image(systemName: Glyph.backgroundTasksAccessory.symbol).font(.system(size: mac.glyph))
          .foregroundStyle(LLA.Color.muted)
          .frame(width: mac.glyph, height: mac.glyph, alignment: alignment)
      }
      let (centred, trailing) = (try ink(glyph(.center)), try ink(glyph(.trailing)))
      #expect(centred != trailing)
      #expect(try ink(run(.phone)) == centred)
      #expect(try ink(run(.mac)) == trailing)
    }
  #endif

  @MainActor @Test func noThreadHasAnAccessoryYet() async throws {
    let model = try await ListFixture.model(extra: [ListFixture.approving])
    #expect(model.threads.allSatisfy { model.accessories(for: $0).isEmpty })
  }
}
