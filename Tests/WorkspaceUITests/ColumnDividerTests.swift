#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI
  import Testing

  @testable import WorkspaceUI

  /// The side columns' dividers, hosted and dragged by mouse events sent to their own offscreen window.
  @Suite(.serialized) @MainActor struct ColumnDividerTests {
    @MainActor @Observable final class State {
      var width: CGFloat
      var live: CGFloat?
      var shown = true
      var enabled = true
      var lives: [CGFloat] = []
      var commits: [CGFloat] = []
      var resets = 0
      init(width: CGFloat) { self.width = width }
    }

    private struct Harness: View {
      let side: WindowColumns.Side
      let range: ClosedRange<CGFloat>
      @Bindable var state: State

      var body: some View {
        HStack(spacing: 0) {
          if state.shown {
            ColumnDivider(
              side: side, width: state.live ?? state.width, range: range,
              liveWidth: Binding(
                get: { state.live },
                set: {
                  state.live = $0
                  if let width = $0 { state.lives.append(width) }
                }),
              commit: {
                state.commits.append($0)
                state.width = $0
              },
              reset: {
                state.resets += 1
                state.width = 240
              }
            )
            .disabled(!state.enabled)
          }
        }
        .frame(width: 600, height: 100)
      }
    }

    /// The divider stands in the middle of a 600 by 100 window.
    private static let centre = CGPoint(x: 300, y: 50)

    private func host(
      _ state: State, side: WindowColumns.Side = .left, range: ClosedRange<CGFloat> = 220...400
    ) async throws -> HostedScreen {
      let screen = HostedScreen(
        Harness(side: side, range: range, state: state), size: CGSize(width: 600, height: 100))
      let id = side == .left ? "sidebar-resize" : "inspector-resize"
      try await screen.until("the divider") { screen.has(id) }
      return screen
    }

    @Test func aDragMovesOnlyTheLiveWidthAndCommitsOnceAtItsEnd() async throws {
      let state = State(width: 240)
      let screen = try await host(state)
      defer { screen.close() }
      screen.mouse(.leftMouseDown, at: Self.centre)
      screen.mouse(.leftMouseDragged, at: Self.centre.moved(30))
      try await screen.until("the drag") { state.live == 270 }
      screen.mouse(.leftMouseDragged, at: Self.centre.moved(50))
      try await screen.until("the longer drag") { state.live == 290 }
      #expect(state.commits.isEmpty)
      #expect(state.width == 240)
      screen.mouse(.leftMouseUp, at: Self.centre.moved(50))
      try await screen.until("the end") { state.live == nil && !state.commits.isEmpty }
      #expect(state.commits == [290])
    }

    @Test func theRightSideGrowsAsThePointerMovesLeft() async throws {
      let state = State(width: 300)
      let screen = try await host(state, side: .right, range: 260...420)
      defer { screen.close() }
      screen.drag(from: Self.centre, by: -40)
      try await screen.until("the end") { !state.commits.isEmpty }
      #expect(state.commits == [340])
    }

    @Test func aDragStopsAtTheRange() async throws {
      let state = State(width: 230)
      let screen = try await host(state, range: 220...240)
      defer { screen.close() }
      screen.drag(from: Self.centre, by: 200)
      try await screen.until("the far end") { state.commits == [240] }
      screen.drag(from: Self.centre, by: -200)
      try await screen.until("the near end") { state.commits == [240, 220] }
      #expect(state.lives.allSatisfy { (220...240).contains($0) }, "\(state.lives)")
    }

    /// A hand moves a few points in a click. A squeezed side is drawn under its chosen width, which a
    /// commit here would lose.
    @Test(arguments: [0.0, 1, -1, 2, -2, 5, -5])
    func aClickWithALittleTravelMovesAndCommitsNothing(_ travel: Double) async throws {
      let state = State(width: 280)
      let screen = try await host(state)
      defer { screen.close() }
      screen.drag(from: Self.centre, by: travel)
      try await passes(screen)
      #expect(state.lives.isEmpty)
      #expect(state.commits.isEmpty)
      // The next press is a drag of its own.
      screen.drag(from: Self.centre, by: 8)
      try await screen.until("the drag") { !state.commits.isEmpty }
      #expect(state.commits == [288])
    }

    /// The dead zone ends at 5 pt: the first whole point past it is a drag.
    @Test(arguments: [CGFloat(6), -6]) func aDragJustPastTheDeadZoneCommits(_ travel: CGFloat) async throws {
      let state = State(width: 280)
      let screen = try await host(state)
      defer { screen.close() }
      screen.drag(from: Self.centre, by: travel)
      try await screen.until("the drag") { !state.commits.isEmpty }
      #expect(state.commits == [280 + travel])
    }

    /// Past the dead zone the divider follows the pointer all the way back to where the drag began.
    @Test func aDragThatComesBackIsStillADrag() async throws {
      let state = State(width: 240)
      let screen = try await host(state)
      defer { screen.close() }
      screen.mouse(.leftMouseDown, at: Self.centre)
      screen.mouse(.leftMouseDragged, at: Self.centre.moved(30))
      try await screen.until("the drag") { state.live == 270 }
      screen.mouse(.leftMouseDragged, at: Self.centre.moved(1))
      try await screen.until("the way back") { state.live == 241 }
      screen.mouse(.leftMouseUp, at: Self.centre.moved(1))
      try await screen.until("the end") { state.live == nil }
      #expect(state.commits == [241])
    }

    @Test func aCancelledDragCommitsNothing() async throws {
      let state = State(width: 240)
      let screen = try await host(state)
      defer { screen.close() }
      screen.mouse(.leftMouseDown, at: Self.centre)
      screen.mouse(.leftMouseDragged, at: Self.centre.moved(30))
      try await screen.until("the drag") { state.live == 270 }
      // The side closes under the drag.
      state.shown = false
      try await screen.until("the live width to reset") { state.live == nil }
      screen.mouse(.leftMouseUp, at: Self.centre.moved(30))
      #expect(state.commits.isEmpty)
    }

    /// The gesture is cancelled with the divider still there: what it began with is forgotten, so the next
    /// click has its dead zone.
    @Test func aDragCancelledInPlaceIsForgotten() async throws {
      let state = State(width: 240)
      let screen = try await host(state)
      defer { screen.close() }
      screen.mouse(.leftMouseDown, at: Self.centre)
      screen.mouse(.leftMouseDragged, at: Self.centre.moved(30))
      try await screen.until("the drag") { state.live == 270 }
      state.enabled = false
      try await screen.until("the live width to reset") { state.live == nil }
      screen.mouse(.leftMouseUp, at: Self.centre.moved(30))
      state.enabled = true
      try await passes(screen)
      screen.drag(from: Self.centre, by: 1)
      try await passes(screen)
      #expect(state.commits.isEmpty)
    }

    /// The second click may move a little: its drag must not commit the old width over the reset.
    @Test(arguments: [0.0, 1, 2, -2, 3, 4.5])
    func aDoubleClickResets(_ travel: Double) async throws {
      let state = State(width: 320)
      let screen = try await host(state)
      defer { screen.close() }
      screen.mouse(.leftMouseDown, at: Self.centre)
      screen.mouse(.leftMouseUp, at: Self.centre)
      screen.mouse(.leftMouseDown, at: Self.centre, clickCount: 2)
      if travel != 0 { screen.mouse(.leftMouseDragged, at: Self.centre.moved(travel), clickCount: 2) }
      screen.mouse(.leftMouseUp, at: Self.centre.moved(travel), clickCount: 2)
      try await screen.until("the reset") { state.resets == 1 }
      try await passes(screen)
      #expect(state.commits.isEmpty)
      #expect(state.width == 240)
    }

    @Test func theAdjustableActionStepsTwentyPointsInsideTheRange() async throws {
      let state = State(width: 240)
      let screen = try await host(state, range: 220...270)
      defer { screen.close() }
      func element() throws -> HostedScreen.Element { try #require(screen.element("sidebar-resize")) }
      #expect(try element().label == "Sidebar width")
      #expect(screen.spokenValue("sidebar-resize") == "240 points")
      func increment() throws { _ = try element().object.accessibilityPerformIncrement?() }
      func decrement() throws { _ = try element().object.accessibilityPerformDecrement?() }
      try increment()
      try await screen.until("a step") { screen.spokenValue("sidebar-resize") == "260 points" }
      try increment()
      try await screen.until("the end") { screen.spokenValue("sidebar-resize") == "270 points" }
      // At the end there is nothing to commit.
      try increment()
      try decrement()
      try await screen.until("a step back") { screen.spokenValue("sidebar-resize") == "250 points" }
      #expect(state.commits == [260, 270, 250])
    }

    @Test func theRightDividerSaysWhichSideItSizes() async throws {
      let screen = try await host(State(width: 300), side: .right, range: 260...420)
      defer { screen.close() }
      #expect(screen.label("inspector-resize") == "Background panel width")
      #expect(screen.spokenValue("inspector-resize") == "300 points")
    }

    // MARK: In the shell

    @Test func draggingNeverAnimatesAndNeverChangesWhichSidesShow() async throws {
      let model = try await ListFixture.model()
      SidebarState(isOpen: true).save(to: model.preferences)
      InspectorState(isOpen: true).save(to: model.preferences)
      let size = CGSize(width: 1000, height: 700)
      let screen = HostedScreen(MacShell(model: model).environment(SidebarPeek()), size: size)
      defer { screen.close() }
      func width(_ id: String) -> CGFloat? { screen.frame(id)?.width }
      try await screen.until("the columns") {
        width("sidebar-column") == 240 && width("inspector-panel") == 280
      }
      let divider = try #require(screen.frame("sidebar-resize"))
      let start = CGPoint(x: divider.midX - screen.window.window.frame.minX, y: 300)
      screen.mouse(.leftMouseDown, at: start)
      screen.mouse(.leftMouseDragged, at: start.moved(200))
      screen.mouse(.leftMouseUp, at: start.moved(200))
      try await passes(screen)
      #expect(width("sidebar-column") == 240)
      #expect(width("inspector-panel") == 280)

      // Narrower: the panel gets its own width back, at once, and the drag does not take it again.
      screen.mouse(.leftMouseDown, at: start)
      screen.mouse(.leftMouseDragged, at: start.moved(-200))
      screen.window.host.layoutSubtreeIfNeeded()
      try await screen.until("the live width") { width("sidebar-column") == 220 }
      #expect(width("inspector-panel") == 300)
      #expect(screen.frame("thread-column")?.width == 480)
      #expect(SidebarState.load(from: model.preferences).width == 240, "stored before the drag ended")
      screen.mouse(.leftMouseDragged, at: start)
      try await screen.until("back") {
        width("sidebar-column") == 240 && width("inspector-panel") == 280
      }
      screen.mouse(.leftMouseDragged, at: start.moved(-200))
      screen.mouse(.leftMouseUp, at: start.moved(-200))
      try await screen.until("the stored width") {
        SidebarState.load(from: model.preferences).width == 220 && width("sidebar-column") == 220
      }
      #expect(InspectorState.load(from: model.preferences).width == 300)

      // A double click puts the default back.
      let moved = start.moved(-20)
      for count in [1, 2] {
        screen.mouse(.leftMouseDown, at: moved, clickCount: count)
        screen.mouse(.leftMouseUp, at: moved, clickCount: count)
      }
      try await screen.until("the default") {
        SidebarState.load(from: model.preferences).width == 240 && width("sidebar-column") == 240
      }
      await model.disconnect()
    }

    private func passes(_ screen: HostedScreen) async throws {
      let end = Date.now.addingTimeInterval(0.3)
      try await screen.until("a few passes") { Date.now > end }
    }
  }

  extension CGPoint {
    fileprivate func moved(_ dx: CGFloat) -> CGPoint { CGPoint(x: x + dx, y: y) }
  }

  extension HostedScreen {
    /// One mouse event as the window server sends it, at `point` from the window's top-left corner.
    fileprivate func mouse(_ type: NSEvent.EventType, at point: CGPoint, clickCount: Int = 1) {
      let inWindow = CGPoint(x: point.x, y: window.host.bounds.height - point.y)
      if let event = NSEvent.mouseEvent(
        with: type, location: inWindow, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount,
        pressure: type == .leftMouseUp ? 0 : 1)
      {
        window.window.sendEvent(event)
      }
    }

    /// What SwiftUI gives an adjustable element's value as: its description.
    fileprivate func spokenValue(_ id: String) -> String? {
      element(id)?.object.accessibilityValueDescription?() ?? nil
    }

    fileprivate func drag(from start: CGPoint, by dx: CGFloat) {
      mouse(.leftMouseDown, at: start)
      mouse(.leftMouseDragged, at: start.moved(dx))
      mouse(.leftMouseUp, at: start.moved(dx))
    }
  }
#endif
