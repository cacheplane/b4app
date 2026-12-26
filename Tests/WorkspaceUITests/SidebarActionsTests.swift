#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// New thread and view options over the sidebar's tiles, read from the hosted sidebar.
  @Suite(.serialized) @MainActor struct SidebarActionsTests {
    private static func sidebar(
      _ model: WorkspaceModel, width: CGFloat = 240, scale: CGFloat = 2
    ) async throws -> HostedScreen {
      let screen = HostedScreen(
        SidebarView(model: model).frame(width: width).environment(SidebarPeek()),
        size: CGSize(width: width, height: 500), scale: scale)
      screen.window.appearance = NSAppearance(named: .aqua)
      try await screen.until("the sidebar") {
        screen.has("new-thread-toolbar") && screen.has("view-options") && screen.has("sidebar-tile-needYou")
      }
      return screen
    }

    /// An element's frame from the hosted view's top-left corner.
    private static func frame(_ id: String, in screen: HostedScreen) throws -> CGRect {
      let frame = try #require(screen.frame(id), "no \(id)")
      let window = screen.window.window.frame
      return CGRect(
        x: frame.minX - window.minX, y: window.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    private static func ink(
      _ screen: HostedScreen, _ line: CGRect, from x: CGFloat, to end: CGFloat
    ) -> ClosedRange<CGFloat>? {
      SidebarPixels.inkColumns(
        of: screen.window.host, in: CGRect(x: x, y: line.minY + 6, width: end - x, height: line.height - 12))
    }

    @Test(arguments: [CGFloat(220), 240, 400])
    func theButtonsStandOnTheGrid(_ width: CGFloat) async throws {
      let model = try await ListFixture.model()
      let screen = try await Self.sidebar(model, width: width)
      defer { screen.close() }
      let new = try Self.frame("new-thread-toolbar", in: screen)
      let options = try Self.frame("view-options", in: screen)
      #expect(new == CGRect(x: 12, y: 0, width: width - 62, height: 32), "\(new)")
      #expect(options == CGRect(x: width - 44, y: 0, width: 32, height: 32), "\(options)")
      let tile = try Self.frame("sidebar-tile-needYou", in: screen)
      #expect(tile.minX == 12 && tile.minY == 40, "\(tile)")

      // The fills are the tiles', as large as the frames, with nothing between them.
      let x = [new.minX + 0.5, new.maxX - 0.5, options.minX + 0.5, options.maxX - 0.5]
      let filled = SidebarPixels.rgb(
        of: screen.window.host, at: x.map { CGPoint(x: $0, y: 16) } + [CGPoint(x: tile.midX, y: 43)])
      #expect(filled.allSatisfy { $0 != nil && $0 == filled[0] }, "\(filled)")
      let bare = SidebarPixels.rgb(
        of: screen.window.host,
        at: [
          CGPoint(x: new.minX - 0.5, y: 16), CGPoint(x: new.maxX + 3, y: 16),
          CGPoint(x: options.maxX + 0.5, y: 16), CGPoint(x: new.midX, y: 36),
        ])
      #expect(bare.allSatisfy { $0 != nil && $0 == bare[0] && $0 != filled[0] }, "\(bare)")
      // The tiles' corners.
      let corner = SidebarPixels.rgb(
        of: screen.window.host, at: [new, options].map { CGPoint(x: $0.minX + 1, y: 1) })
      #expect(corner.allSatisfy { $0 == bare[0] }, "\(corner)")
      await model.disconnect()
    }

    @Test func theWordsAndTheShortcutAreWholeAtTheNarrowest() async throws {
      let model = try await ListFixture.model()
      let wide = try await Self.sidebar(model, width: 400)
      defer { wide.close() }
      let narrow = try await Self.sidebar(model, width: 220)
      defer { narrow.close() }
      let line = try Self.frame("new-thread-toolbar", in: narrow)
      // In the wide one the words end long before the middle and the shortcut starts long after it.
      let words = try #require(Self.ink(wide, line, from: 14, to: 200))
      let shortcut = try #require(Self.ink(wide, line, from: 200, to: 348))
      #expect(words.upperBound < 150 && shortcut.lowerBound > 300, "\(words) \(shortcut)")
      let split = words.upperBound + 3
      #expect(Self.ink(narrow, line, from: 14, to: split) == words)
      let end = line.maxX - 2
      let cut = try #require(Self.ink(narrow, line, from: split, to: end))
      #expect(cut.lowerBound == shortcut.lowerBound - 180 && cut.upperBound == shortcut.upperBound - 180)
      await model.disconnect()
    }

    /// Every part of each button takes its press. Under the app's title bar is `MacShellTests`'.
    @Test func aPressAnywhereOnAButtonReachesIt() async throws {
      let model = try await ListFixture.model()
      let screen = try await Self.sidebar(model)
      defer { screen.close() }
      for id in ["new-thread-toolbar", "view-options"] {
        let frame = try Self.frame(id, in: screen)
        let window = screen.window.window
        let content = try #require(window.contentView)
        func hit(_ x: CGFloat, _ y: CGFloat) -> NSView? {
          (content.superview ?? content).hitTest(CGPoint(x: x, y: window.frame.height - y))
        }
        let control = try #require(hit(frame.midX, frame.midY) as? NSControl, "\(id)")
        #expect(!control.mouseDownCanMoveWindow)
        for (x, y) in [
          (frame.minX + 4, frame.minY + 4), (frame.maxX - 4, frame.minY + 4),
          (frame.minX + 4, frame.maxY - 4), (frame.maxX - 4, frame.maxY - 4),
        ] {
          #expect(hit(x, y) === control, "\(id) at \(x), \(y)")
        }
      }
      await model.disconnect()
    }

    @Test func newThreadOpensTheComposer() async throws {
      let model = try await ListFixture.model()
      model.selectedThreadId = "quiet"
      let screen = try await Self.sidebar(model)
      defer { screen.close() }
      let asked = model.newThreadFocusRequest
      let button = try #require(screen.element("new-thread-toolbar"))
      #expect(button.label == "New thread")
      #expect(button.object.accessibilityHelp?() == "New thread (\u{2318}N)")
      #expect(button.object.accessibilityPerformPress?() == true)
      try await screen.until("the composer") { model.newThreadFocusRequest == asked + 1 }
      #expect(model.selectedThreadId == nil)
      await model.disconnect()
    }

    @Test func withNoMacToTakeAThreadItIsDimmedAndSaysWhy() async throws {
      let model = try await ListFixture.model()
      let live = try await Self.sidebar(model)
      defer { live.close() }
      let blocked = WorkspaceModel(transportProvider: {
        throw WorkspaceError(.endpointUnavailable, "offline")
      })
      let reason = try #require(blocked.newThreadEntryReason)
      let screen = try await Self.sidebar(blocked)
      defer { screen.close() }
      let button = try #require(screen.element("new-thread-toolbar"))
      #expect(button.object.accessibilityHelp?() == reason)
      #expect(button.object.isAccessibilityEnabled?() == false)
      #expect(screen.element("view-options")?.object.isAccessibilityEnabled?() == true)
      let words = CGRect(x: 14, y: 4, width: 100, height: 24)
      let ink = try #require(SidebarPixels.darkest(of: live.window.host, in: words))
      let dimmed = try #require(SidebarPixels.darkest(of: screen.window.host, in: words))
      #expect(ink.red < 40 && dimmed.red > 100 && dimmed.red < 180, "\(ink) \(dimmed)")
      await model.disconnect()
    }

    /// On a Retina display and on one that is not.
    @Test(arguments: [CGFloat(2), 1])
    func aFilterFillsViewOptionsInInk(_ scale: CGFloat) async throws {
      let model = try await ListFixture.model()
      let screen = try await Self.sidebar(model, scale: scale)
      defer { screen.close() }
      let box = try Self.frame("view-options", in: screen).insetBy(dx: 5, dy: 5)
      func face() throws -> (area: CGFloat, ink: Int) {
        let ink = try #require(SidebarPixels.inkColumns(of: screen.window.host, in: box))
        let darkest = try #require(SidebarPixels.darkest(of: screen.window.host, in: box))
        #expect(abs((ink.lowerBound + ink.upperBound) / 2 - box.midX) <= 0.5, "\(ink) in \(box)")
        return (try #require(SidebarPixels.inkArea(of: screen.window.host, in: box)), darkest.red)
      }
      #expect(screen.label("view-options") == "View options")
      #expect(screen.value("view-options") == "None")
      let plain = try face()
      #expect(plain.ink > 60, "\(plain)")
      model.connectionFilter = "c1"
      try await screen.until("the filled symbol") { (try? face().ink) ?? 255 < 40 }
      // The disc is drawn on far more of the button than the plain symbol's three lines.
      let filled = try face()
      #expect(filled.area > 2 * plain.area, "\(filled), \(plain)")
      #expect(screen.label("view-options") == "View options")
      #expect(screen.value("view-options") == "Codex")
      await model.disconnect()
    }
  }
#endif
