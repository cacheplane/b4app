#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The marks that move for as long as an agent works. The renderer moves them by itself: a repeating animation of
  /// SwiftUI's has the main thread draw the whole window again for each frame.
  @Suite(.serialized) @MainActor struct LayerMotionTests {
    /// The layers under a screen's view that something moves now.
    static func moving(_ screen: HostedScreen) -> [CALayer] {
      func all(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(all) }
      return (screen.window.host.layer.map(all) ?? []).filter { layer in
        layer.speed != 0 && layer.animation(forKey: LayerMotion.key) != nil
      }
    }

    private func screen(_ view: some View, reduceMotion: Bool = false, listShown: Bool = true) -> HostedScreen
    {
      SystemMotion.on()
      return HostedScreen(
        view.environment(\._accessibilityReduceMotion, reduceMotion).environment(\.sidebarShown, listShown),
        size: CGSize(width: 60, height: 30))
    }

    /// Longer than a mark waits before it moves.
    private func settle(_ screen: HostedScreen) async throws {
      try await Task.sleep(for: .milliseconds(150))
      screen.window.host.layoutSubtreeIfNeeded()
    }

    @Test func aWorkingMarkTurnsByTheRenderer() async throws {
      let screen = screen(ThreadMark(state: .working))
      defer { screen.close() }
      try await screen.until("its arc turns") { Self.moving(screen).count == 1 }
      let turn = try #require(
        Self.moving(screen).first?.animation(forKey: LayerMotion.key) as? CABasicAnimation)
      #expect(turn.keyPath == "transform.rotation.z" && turn.duration == 1.4 && turn.repeatCount == .infinity)
    }

    @Test func anApprovalPulsesByTheRendererUntilItIsSeen() async throws {
      let asks = screen(ThreadMark(state: .approve))
      defer { asks.close() }
      try await asks.until("its ring spreads") { Self.moving(asks).count == 1 }
      let seen = screen(ThreadMark(state: .approve, acknowledged: true))
      defer { seen.close() }
      try await settle(seen)
      #expect(Self.moving(seen).isEmpty)
    }

    /// The step under way comes and goes: down to under half its strength and back, each way 0.9 s.
    @Test func theStepUnderWayBreathesByTheRenderer() async throws {
      let plan = PlanProgress(done: 1, total: 4)
      let screen = screen(PlanStrip(progress: plan, breathes: true))
      defer { screen.close() }
      try await screen.until("one part breathes") { Self.moving(screen).count == 1 }
      let breath = try #require(
        Self.moving(screen).first?.animation(forKey: LayerMotion.key) as? CABasicAnimation)
      #expect(breath.keyPath == "opacity" && breath.duration == 0.9 && breath.autoreverses)
      #expect(breath.toValue as? Double == 0.45)
      let still = self.screen(PlanStrip(progress: plan, breathes: false))
      defer { still.close() }
      try await settle(still)
      #expect(Self.moving(still).isEmpty)
    }

    /// Under Reduce Motion, and in the Mac's hidden list.
    @Test(arguments: [(true, true), (false, false)])
    func nothingMovesWhereItShouldNot(_ reduceMotion: Bool, _ listShown: Bool) async throws {
      for view in [
        AnyView(ThreadMark(state: .working)), AnyView(ThreadMark(state: .approve)),
        AnyView(PlanStrip(progress: PlanProgress(done: 1, total: 4), breathes: true)),
      ] {
        let screen = screen(view, reduceMotion: reduceMotion, listShown: listShown)
        defer { screen.close() }
        try await settle(screen)
        #expect(Self.moving(screen).isEmpty)
      }
    }

    /// A ring that stops, as the window goes behind another, stays where it was and goes on from there.
    @Test func aStoppedRingKeepsItsPlace() async throws {
      SystemMotion.on()
      let switches = Switch()
      let screen = HostedScreen(Ring(switches: switches), size: CGSize(width: 60, height: 30))
      defer { screen.close() }
      try await screen.until("it turns") { Self.moving(screen).count == 1 }
      let layer = try #require(Self.moving(screen).first)
      try await Task.sleep(for: .milliseconds(300))
      switches.on = false
      try await screen.until("it stands") { layer.speed == 0 }
      let place = layer.convertTime(CACurrentMediaTime(), from: nil)
      #expect(layer.animation(forKey: LayerMotion.key) != nil)
      try await Task.sleep(for: .milliseconds(200))
      #expect(layer.convertTime(CACurrentMediaTime(), from: nil) == place)
      let again = CACurrentMediaTime()
      switches.on = true
      try await screen.until("it turns again") { layer.speed == 1 }
      let after = layer.convertTime(CACurrentMediaTime(), from: nil) - place
      // No further than the time since.
      #expect(after >= 0 && after <= CACurrentMediaTime() - again)
    }

    @Observable final class Switch { var on = true }
    private struct Ring: View {
      let switches: Switch
      var body: some View { ProgressRing(progress: nil, isTurning: switches.on) }
    }
  }
#endif
