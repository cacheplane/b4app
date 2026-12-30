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
      height: CGFloat, contentBottom: CGFloat?, contrast: Bool = false, reduceTransparency: Bool = false
    ) -> CGFloat? {
      HorizonPlace.top(
        height: height, contentBottom: contentBottom, contrast: contrast,
        reduceTransparency: reduceTransparency)
    }

    private static func top(
      over room: CGSize, contrast: Bool = false, reduceTransparency: Bool = false
    ) -> CGFloat? {
      HorizonPlace.top(over: room, contrast: contrast, reduceTransparency: reduceTransparency)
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

    /// They go by the room alone: with no light they are still there.
    @Test func theCapsulesGoWhereTheCurveWould() {
      #expect(HorizonPlace.capsules(height: 900, contentBottom: 520) == 675)
      #expect(HorizonPlace.capsules(height: 700, contentBottom: 520) == 544)
      #expect(HorizonPlace.capsules(height: 603, contentBottom: 540) == nil)
      #expect(HorizonPlace.capsules(height: 900, contentBottom: nil) == nil)
    }

    @Test func itIsNotDrawnWhereItWouldBeInTheWay() {
      #expect(Self.top(height: 900, contentBottom: 520, contrast: true) == nil)
      #expect(Self.top(height: 900, contentBottom: 520, reduceTransparency: true) == nil)
      #expect(Self.top(over: CGSize(width: 402, height: 400), contrast: true) == nil)
      #expect(Self.top(over: CGSize(width: 402, height: 400), reduceTransparency: true) == nil)
    }

    /// On the iPhone it is low in the empty space over the headline, whose top is the space's end: its sides,
    /// which are lower than its middle, are clear of the words, whatever the width.
    @Test(arguments: [320.0, 402, 440, 600])
    func onTheIPhoneItIsLowInTheEmptySpace(_ width: Double) throws {
      let top = try #require(Self.top(over: CGSize(width: width, height: 330)))
      let half = width * 1.05
      let sides = top + half / 2.7 * (1 - (1 - pow(width / 2 / half, 2)).squareRoot())
      #expect(sides <= 330 - 15)
      #expect(sides >= 330 - 24)
    }

    /// A notice, a failed start, large text or a phone on its side leave too little for its light.
    @Test func onTheIPhoneItGoesWhereThereIsNoRoom() {
      #expect(Self.top(over: CGSize(width: 402, height: 140)) != nil)
      #expect(Self.top(over: CGSize(width: 402, height: 139)) == nil)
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

    /// How far from the page's colour it is just under the field, at its middle.
    private static func gathered(_ screen: HostedScreen, scheme: ColorScheme) throws -> Int {
      let page = SidebarPixels.RGB(LLA.Palette.bg, scheme)
      // The send button's bottom is 6 pt over the field's.
      let bottom = size.height - (try #require(screen.frame("send"))).minY + 6
      let points = stride(from: bottom + 2, through: bottom + 12, by: 0.5).map { CGPoint(x: 450, y: $0) }
      return SidebarPixels.rgb(of: screen.window.host, at: points).compactMap { $0?.distance(to: page) }.max()
        ?? 0
    }

    /// At rest it is low on the page; started it is under the field and no longer there; and back.
    @Test(arguments: [ColorScheme.dark, .light])
    func itGathersUnderTheFieldAndGoesBack(_ scheme: ColorScheme) async throws {
      let model = try await ListFixture.model()
      let screen = HostedScreen(Self.newThread(model), size: Self.size)
      defer { screen.close() }
      screen.window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
      try await screen.until("the field") { screen.has("send") }
      try await screen.until("the line") { Self.light(screen, scheme: scheme) > 40 }
      #expect(try Self.gathered(screen, scheme: scheme) <= 6)
      model.newThreadDraft.text = "Find the flaky test"
      try await screen.until("no line") { Self.light(screen, scheme: scheme) <= 2 }
      try await screen.until("the light under the field") {
        ((try? Self.gathered(screen, scheme: scheme)) ?? 0) > 10
      }
      screen.click(at: CGPoint(x: 40, y: 40))
      try await screen.until("the line again") {
        Self.light(screen, scheme: scheme) > 40
          && ((try? Self.gathered(screen, scheme: scheme)) ?? 99) <= 6
      }
      await model.disconnect()
    }

    /// However long the draft gets, in a window with no room for the horizon.
    @Test func theLightStaysUnderALongDraft() async throws {
      let model = try await ListFixture.model()
      let screen = HostedScreen(Self.newThread(model), size: Self.size)
      defer { screen.close() }
      screen.window.appearance = NSAppearance(named: .darkAqua)
      try await screen.until("the field") { screen.has("send") }
      for text in ["One", "One\nTwo\nThree\nFour\nFive"] {
        model.newThreadDraft.text = text
        try await screen.until(text) { ((try? Self.gathered(screen, scheme: .dark)) ?? 0) > 10 }
      }
      await model.disconnect()
    }

    /// The line stands out most where the sun is, and has the hour's colour: 06:57 and 16:52 are Los Angeles's
    /// sunrise and sunset that day.
    @Test(
      arguments: [
        (1_798_556_220.0, 0.2), (1_798_573_800, 0.5), (1_798_591_920, 0.8), (1_798_534_800, 0.5),
      ], [ColorScheme.dark, .light])
    func itsBrightSpotIsWhereTheSunIs(
      _ sun: (moment: Double, spot: Double), _ scheme: ColorScheme
    ) async throws {
      let (moment, spot) = sun
      let date = Date(timeIntervalSince1970: moment)
      let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
      let screen = HostedScreen(
        NewThreadHorizon(top: 100, moment: date).environment(\.timeZone, zone)
          .background(LLA.Color.bg), size: CGSize(width: 900, height: 400))
      defer { screen.close() }
      screen.window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
      let page = SidebarPixels.RGB(LLA.Palette.bg, scheme)
      /// How far a colour is from the page's.
      func sum(_ colour: SidebarPixels.RGB) -> Int {
        abs(colour.red - page.red) + abs(colour.green - page.green) + abs(colour.blue - page.blue)
      }
      func line(_ share: Double) -> SidebarPixels.RGB? {
        // The curve's own height there, for an ellipse 2.1 widths wide and 2.7 times as wide as tall.
        let across: Double = (share - 0.5) * 900 / 945
        let y: Double = 100 + 350 * (1 - (1 - across * across).squareRoot())
        let points = stride(from: y - 1, through: y + 3, by: 0.5).map { CGPoint(x: share * 900, y: $0) }
        let colours = SidebarPixels.rgb(of: screen.window.host, at: points).compactMap { $0 }
        return colours.max { sum($0) < sum($1) }
      }
      try await screen.until("the line") { (line(0.5)?.distance(to: page) ?? 0) > 40 }
      var brightest = (share: 0.0, sum: 0)
      for share in stride(from: 0.1, through: 0.9, by: 0.05) {
        let here = line(share).map { sum($0) } ?? 0
        if here > brightest.sum { brightest = (share, here) }
      }
      #expect(abs(brightest.share - spot) < 0.08)
      // Its colour is the sky's: at sunrise and sunset more red than blue, and at night and by day the other way.
      let colour = try #require(line(spot))
      if spot == 0.5 {
        #expect(colour.blue >= colour.red)
      } else {
        #expect(colour.red > colour.blue + 20)
      }
    }

    @Test func aDraftWithTextOpensGathered() async throws {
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
      #expect(try Self.gathered(screen, scheme: .dark) > 10)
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
          NewThreadView(model: model, isStarted: true).environment(\._accessibilityReduceTransparency, plain),
          size: size)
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

    /// Pictures, with `B4APP_SNAPSHOT_DIR` set: Los Angeles through 29 December. A window's capture draws no blur,
    /// so the light is written by itself, to be laid under the capture of the screen's words.
    @Test func pictures() async throws {
      guard let directory = ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] else { return }
      let model = try await ListFixture.model()
      let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
      let size = CGSize(width: 1000, height: 700)
      let screen = HostedScreen(
        NewThreadView(model: model, isStarted: true).environment(\._accessibilityReduceTransparency, true),
        size: size)
      defer { screen.close() }
      try await screen.until("the row") { screen.has("picker-model") }
      let bottom = try #require(screen.frame("picker-model")).maxY
      try await screen.capture(to: "\(directory)/words")
      let top = HorizonPlace.top(
        height: size.height, contentBottom: bottom, contrast: false,
        reduceTransparency: false)
      for (name, minute) in [
        ("1-night", 60), ("2-dawn", 387), ("3-sunrise", 417), ("4-morning", 480), ("5-noon", 715),
        ("6-gold", 950), ("7-sunset", 1007), ("8-dusk", 1042),
      ] {
        let moment = Date(timeIntervalSince1970: 1_798_531_200 + Double(minute) * 60)
        for (scheme, look) in [(ColorScheme.dark, "dark"), (.light, "light")] {
          try SidebarPixels.write(
            NewThreadHorizon(top: top, moment: moment).environment(\.timeZone, zone)
              .frame(width: size.width, height: size.height).background(LLA.Color.bg), scheme: scheme,
            to: "\(directory)/sky-\(look)-\(name).png")
        }
      }
      await model.disconnect()
    }
  }
#endif
