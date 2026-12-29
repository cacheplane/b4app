#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The light under an empty new thread's field: where it goes, and that it is in nothing's way.
  @Suite(.serialized) @MainActor struct NewThreadHorizonTests {
    private static func top(
      height: CGFloat, contentBottom: CGFloat?, light: Bool = false,
      compact: Bool = false,
      contrast: Bool = false,
      reduceTransparency: Bool = false
    ) -> CGFloat? {
      HorizonPlace.top(
        height: height, contentBottom: contentBottom, light: light, compact: compact,
        contrast: contrast,
        reduceTransparency: reduceTransparency)
    }

    @Test func itSitsLowAndClearOfTheWords() {
      #expect(Self.top(height: 900, contentBottom: 520) == 675)
      #expect(Self.top(height: 700, contentBottom: 520) == 544)
    }

    @Test func itGoesWhereThereIsNoRoom() {
      #expect(Self.top(height: 604, contentBottom: 540) == 564)
      #expect(Self.top(height: 603, contentBottom: 540) == nil)
      #expect(Self.top(height: 900, contentBottom: nil) == nil)
    }

    /// Over an iPad's keyboard it stays, in the room that is left (the owner's choice): 780 pt on end, 340 on
    /// its side. Where the words leave less than its 40 pt it goes, as anywhere.
    @Test func itStaysOverAKeyboard() {
      #expect(Self.top(height: 780, contentBottom: 465) == 585)
      #expect(Self.top(height: 340, contentBottom: 245) == 269)
      #expect(Self.top(height: 300, contentBottom: 245) == nil)
    }

    @Test func itIsNotDrawnWhereItWouldBeInTheWay() {
      #expect(Self.top(height: 900, contentBottom: 520, light: true) == nil)
      #expect(Self.top(height: 900, contentBottom: 520, compact: true) == nil)
      #expect(Self.top(height: 900, contentBottom: 520, contrast: true) == nil)
      #expect(Self.top(height: 900, contentBottom: 520, reduceTransparency: true) == nil)
    }

    private static let size = CGSize(width: 900, height: 800)

    /// The screen on a Mac whose Reduce Transparency is off, whatever this one's: GitHub's have it on, and the light
    /// then rightly stays away.
    private static func newThread(_ model: WorkspaceModel) -> some View {
      NewThreadView(model: model).environment(\._accessibilityReduceTransparency, false)
    }

    /// How far the colour at the curve's middle is from the page's.
    private static func light(_ screen: HostedScreen, scheme: ColorScheme) -> Int {
      let page = SidebarPixels.RGB(LLA.Palette.bg, scheme)
      // The line's own height, and down to where it has sunk.
      let points = stride(from: 598, through: 636, by: 0.5).map { CGPoint(x: 450, y: $0) }
      return SidebarPixels.rgb(of: screen.window.host, at: points).compactMap { $0?.distance(to: page) }.max()
        ?? 0
    }

    /// Drawn on the screen with an empty draft, from the first; gone once there is text, back when it is
    /// emptied, and never there for a draft that already has text.
    @Test func itIsThereWhileTheDraftIsEmpty() async throws {
      let model = try await ListFixture.model()
      let screen = HostedScreen(Self.newThread(model), size: Self.size)
      defer { screen.close() }
      screen.window.appearance = NSAppearance(named: .darkAqua)
      try await screen.until("the field") { screen.has("send") }
      try await screen.until("the line") { Self.light(screen, scheme: .dark) > 40 }
      model.newThreadDraft.text = "Find the flaky test"
      try await screen.until("no line") { Self.light(screen, scheme: .dark) <= 2 }
      model.newThreadDraft.text = ""
      try await screen.until("the line again") { Self.light(screen, scheme: .dark) > 40 }
      await model.disconnect()
    }

    /// On white it is a hill, not light: the light appearance goes without it.
    @Test func theLightAppearanceHasNone() async throws {
      let model = try await ListFixture.model()
      let screen = HostedScreen(Self.newThread(model), size: Self.size)
      defer { screen.close() }
      screen.window.appearance = NSAppearance(named: .aqua)
      try await screen.until("the row") { screen.has("picker-model") }
      try await Task.sleep(for: .milliseconds(300))
      #expect(Self.light(screen, scheme: .light) <= 2)
      await model.disconnect()
    }

    @Test func aDraftWithTextHasNone() async throws {
      let model = try await ListFixture.model()
      model.newThreadDraft.text = "Find the flaky test"
      let screen = HostedScreen(Self.newThread(model), size: Self.size)
      defer { screen.close() }
      screen.window.appearance = NSAppearance(named: .darkAqua)
      // From the first drawing: no flash of it as the screen opens.
      for _ in 0..<20 {
        #expect(Self.light(screen, scheme: .dark) <= 2)
        try await Task.sleep(for: .milliseconds(10))
      }
      try await screen.until("the field") { screen.has("send") }
      #expect(Self.light(screen, scheme: .dark) <= 2)
      await model.disconnect()
    }

    /// Nothing on the screen moves for it.
    @Test(arguments: [
      CGSize(width: WindowColumns.middleFloor, height: 600), CGSize(width: 1400, height: 900),
    ])
    func theFieldStaysWhereItWas(_ size: CGSize) async throws {
      let model = try await ListFixture.model()
      func frames(plain: Bool) async throws -> [CGRect?] {
        let screen = HostedScreen(
          NewThreadView(model: model).environment(\._accessibilityReduceTransparency, plain), size: size)
        defer { screen.close() }
        screen.window.appearance = NSAppearance(named: .darkAqua)
        try await screen.until("the row") { screen.has("picker-model") && screen.has("send") }
        return ["new-thread", "composer", "send", "picker-place", "picker-model"].map { screen.frame($0) }
      }
      let with = try await frames(plain: false)
      let without = try await frames(plain: true)
      #expect(with == without, "\(with) and \(without)")
      #expect(with.compactMap { $0 }.count >= 4)
      await model.disconnect()
    }

    /// Pictures, with `B4APP_SNAPSHOT_DIR` set. A window's capture draws no blur, so the light is written by
    /// itself, to be laid under the capture of the screen's words.
    @Test func pictures() async throws {
      guard let directory = ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] else { return }
      let model = try await ListFixture.model()
      for size in [CGSize(width: 740, height: 600), CGSize(width: 1000, height: 860)] {
        let name = "\(directory)/horizon-\(Int(size.width))"
        let screen = HostedScreen(
          NewThreadView(model: model).environment(\._accessibilityReduceTransparency, true), size: size)
        defer { screen.close() }
        try await screen.until("the row") { screen.has("picker-model") }
        let bottom = try #require(screen.frame("picker-model")).maxY
        try await screen.capture(to: "\(name)-words")
        let top = HorizonPlace.top(
          height: size.height, contentBottom: bottom, light: false, compact: false, contrast: false,
          reduceTransparency: false)
        try SidebarPixels.write(
          NewThreadHorizon(top: top, isShown: true).frame(width: size.width, height: size.height)
            .background(LLA.Color.bg), scheme: .dark, to: "\(name)-light-alone-dark.png")
      }
      await model.disconnect()
    }
  }
#endif
