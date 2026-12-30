import Foundation
import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// What a meter says of its window's pace.
@MainActor @Suite struct UsageMeterTests {
  private let now = Timestamp.date(from: "2026-11-01T18:00:00.000Z")!

  @Test func aMeterSpeaksItsPace() {
    let window = UsageWindow(
      usedPercent: 62, windowMinutes: 300, resetsAt: Timestamp.string(from: now.addingTimeInterval(134 * 60)))
    let pace = UsagePace.of(window, observedAt: Timestamp.string(from: now), blocked: false, now: now)
    #expect(
      UsageMeter.spoken(window: window, pace: pace, now: now)
        == "62% used, 55% of the time gone, runs out in about 1h 40m, Resets in 2h 14m")
    #expect(
      UsageMeter.spoken(window: window, pace: UsagePace(gone: 0.553), now: now)
        == "62% used, 55% of the time gone, Resets in 2h 14m")
    #expect(UsageMeter.spoken(window: window, pace: nil, now: now) == "62% used, Resets in 2h 14m")
  }

  /// The mark is centred on the time gone and stays inside the bar.
  @Test func theMarkStaysOnTheBar() {
    #expect(UsageMeter.markLeading(gone: 0.5, width: 200) == 99)
    #expect(UsageMeter.markLeading(gone: 0, width: 200) == 0)
    #expect(UsageMeter.markLeading(gone: 1, width: 200) == 198)
    #expect(UsageMeter.markLeading(gone: 0.5, width: 0) == 0)
  }
}

#if os(macOS)
  import AppKit

  /// The Mac's line by the owner's name.
  @MainActor @Suite struct UsageWarningTests {
    private static func usage(_ id: String, used: Double = 62, at now: Date) -> ConnectionUsage {
      let window = UsageWindow(
        usedPercent: used, windowMinutes: 300,
        resetsAt: Timestamp.string(from: now.addingTimeInterval(134 * 60)))
      return ConnectionUsage(
        connectionId: id, reading: UsageReading(fiveHour: window, observedAt: Timestamp.string(from: now)))
    }

    private static func model(label: String = "Codex", used: Double = 62) async throws -> WorkspaceModel {
      let connections = Phone.macConnections.map { connection in
        var connection = connection
        if connection.id == "codex-1" { connection.label = label }
        return connection
      }
      let model = try await Phone.macModel(ScriptedTransport(), connections: connections)
      model.usage = ["codex-1": usage("codex-1", used: used, at: Date())]
      return model
    }

    @Test func aLostLinkTakesTheLine() async throws {
      let model = try await Self.model()
      let now = Date()
      #expect(model.usageWarning(now: now)?.full == "Codex runs out in about 1h 40m")
      #expect(model.profileLine(now: now) == "Codex runs out in about 1h 40m")
      await model.disconnect()
      #expect(!model.connections.isEmpty)
      #expect(model.usageWarning(now: now) == nil)
      #expect(model.profileLine(now: now) == "Coordinator unavailable")
    }

    @Test func theWarningGoesWhenItsTimePasses() async throws {
      let model = try await Self.model()
      #expect(model.usageWarning(now: Date().addingTimeInterval(20 * 60)) != nil)
      // The reading is older than a tenth of the window, and then the estimate has passed.
      #expect(model.usageWarning(now: Date().addingTimeInterval(40 * 60)) == nil)
      #expect(model.usageWarning(now: Date().addingTimeInterval(110 * 60)) == nil)
      #expect(model.profileLine(now: Date().addingTimeInterval(110 * 60)) == "Coordinator connected")
      await model.disconnect()
    }

    @Test(arguments: ["Codex", String(repeating: "Work laptop ", count: 5)])
    func theFooterKeepsItsHeight(label: String) async throws {
      let warned = try await Self.model(label: label)
      let calm = try await Self.model(label: label, used: 10)
      #expect(warned.usageWarning(now: Date()) != nil && calm.usageWarning(now: Date()) == nil)
      for width in [CGFloat(220), 240] {
        func height(_ model: WorkspaceModel) -> CGFloat {
          NSHostingController(rootView: SidebarFooter(model: model).frame(width: width))
            .sizeThatFits(in: CGSize(width: width, height: 0)).height
        }
        #expect(height(warned) == height(calm), "\(label) at \(width)")
      }
      await warned.disconnect()
      await calm.disconnect()
    }

    /// However long the name and however large the text, the words that say when are drawn whole.
    @Test(arguments: [DynamicTypeSize.large, .accessibility1, .accessibility5])
    func theTimeIsNeverCut(size: DynamicTypeSize) {
      func drawn(_ when: String) -> [SidebarPixels.RGB] {
        let warning = UsagePace.Warning(
          name: "Claude Code on the work laptop, the second one", when: when, date: Date())
        return SidebarPixels.colours(
          of: UsageLine(warning: warning).font(LLAFont.caption).environment(\.dynamicTypeSize, size)
            .frame(width: 150, height: 120, alignment: .topLeading),
          in: CGRect(x: 0, y: 0, width: 150, height: 120), scheme: .light)
      }
      let first = drawn("in about 1h 40m")
      #expect(Set(first.map(\.description)).count > 1)
      #expect(first != drawn("in about 1h 50m") && first != drawn("in about 2h 40m"))
      #expect(drawn("about Nov 8") != drawn("about Nov 9"))
    }

    /// With nothing else to redraw it, the footer reads the clock again and lets a warning go.
    @Test func theFooterFollowsTheClock() async throws {
      let model = try await Self.model(used: 99.97)
      let screen = HostedScreen(SidebarFooter(model: model, tick: 0.2), size: CGSize(width: 240, height: 80))
      defer { screen.close() }
      try await screen.until("the warning") {
        screen.value("profile-button") == "Codex runs out in about 5m"
      }
      try await screen.until("its end") { screen.value("profile-button") == "Coordinator connected" }
      await model.disconnect()
    }

    /// Usage read before the link was lost says nothing until the coordinator answers again.
    @Test func aLinkStillConnectingSaysSo() async throws {
      let model = try await Self.model()
      await model.disconnect()
      model.connect()
      #expect(!model.connections.isEmpty && !model.usage.isEmpty)
      #expect(model.link == .connecting)
      #expect(model.usageWarning(now: Date()) == nil)
      #expect(model.profileLine(now: Date()) == "Connecting to coordinator\u{2026}")
      await model.disconnect()
    }

    /// With B4APP_SNAPSHOT_DIR, the meters and the footer in both appearances.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] != nil))
    func captures() async throws {
      let directory = try #require(ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"])
      let now = Date()
      func window(_ used: Double, _ minutes: Int, resetsIn: Double) -> UsageWindow {
        UsageWindow(
          usedPercent: used, windowMinutes: minutes,
          resetsAt: Timestamp.string(from: now.addingTimeInterval(resetsIn * 60)))
      }
      func meter(_ title: String, _ window: UsageWindow) -> some View {
        UsageMeter(
          title: title, window: window,
          pace: UsagePace.of(window, observedAt: Timestamp.string(from: now), blocked: false, now: now),
          now: now)
      }
      func save(_ view: some View, _ name: String) throws {
        for scheme in [ColorScheme.light, .dark] {
          let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
          renderer.scale = 2
          let image = try #require(renderer.cgImage)
          let data = try #require(
            NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
          try data.write(to: URL(fileURLWithPath: "\(directory)/\(name)-\(scheme).png"))
        }
      }
      let pair = HStack(alignment: .top, spacing: LLA.Space.l) {
        meter("5-hour", window(62, 300, resetsIn: 134))
        meter("Weekly", window(38, 10080, resetsIn: 5000))
      }
      let hot = HStack(alignment: .top, spacing: LLA.Space.l) {
        meter("5-hour", window(95, 300, resetsIn: 60))
        meter("Weekly", window(50, 10080, resetsIn: 7000))
      }
      let meters = VStack(spacing: LLA.Space.xl) {
        pair
        hot
        pair.environment(\.dynamicTypeSize, .accessibility1)
      }
      .padding(LLA.Space.l).frame(width: 460).background(LLA.Color.surface)
      try save(meters, "meters")
      for (name, label) in [("codex", "Codex"), ("long", "Claude Code on the work laptop")] {
        let model = try await Self.model(label: label)
        for width in [CGFloat(220), 240, 320] {
          try save(SidebarFooter(model: model).frame(width: width), "footer-\(name)-\(Int(width))")
        }
        await model.disconnect()
      }
    }
  }
#endif
