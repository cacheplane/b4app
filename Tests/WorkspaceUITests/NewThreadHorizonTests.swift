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
      #expect(HorizonPlace.capsules(height: 900, contentBottom: 520) == 675)
      #expect(HorizonPlace.capsules(height: 700, contentBottom: 520) == 544)
      #expect(HorizonPlace.capsules(height: 603, contentBottom: 540) == nil)
      #expect(HorizonPlace.capsules(height: 900, contentBottom: nil) == nil)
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
    private static func gathered(
      _ screen: HostedScreen, scheme: ColorScheme, height: CGFloat = size.height, x: CGFloat = 450
    ) throws -> Int {
      let page = SidebarPixels.RGB(LLA.Palette.bg, scheme)
      // The send button's bottom is 6 pt over the field's.
      let bottom = height - (try #require(screen.frame("send"))).minY + 6
      let points = stride(from: bottom + 2, through: bottom + 12, by: 0.5).map { CGPoint(x: x, y: $0) }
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
      func points(_ share: Double) -> [CGPoint] {
        // The curve's own height there, for an ellipse 2.1 widths wide and 2.7 times as wide as tall.
        let across = (share - 0.5) * 900 / 945
        let y = 100 + 350 * (1 - (1 - across * across).squareRoot())
        return stride(from: y - 1, through: y + 3, by: 0.5).map { CGPoint(x: share * 900, y: $0) }
      }

      // Sample the entire curve from the same frame. Capturing the window at every position
      // made a single scan take 19 renders, and could compare different stages of a redraw.
      let shares = Array(stride(from: 0.1, through: 0.9, by: 0.05))
      let samples = shares.flatMap(points)
      let depth = points(0.5).count
      var line: [SidebarPixels.RGB?] = []
      try await screen.until("the line") {
        let pixels = SidebarPixels.rgb(of: screen.window.host, at: samples)
        line = shares.indices.map { index in
          pixels[(index * depth)..<((index + 1) * depth)].compactMap { $0 }.max { sum($0) < sum($1) }
        }
        return (line[shares.count / 2]?.distance(to: page) ?? 0) > 40
      }
      let brightest = try #require(line.indices.max { (line[$0].map(sum) ?? 0) < (line[$1].map(sum) ?? 0) })
      #expect(abs(shares[brightest] - spot) < 0.08)
      // Its colour is the sky's: at sunrise and sunset more red than blue, and at night and by day the other way.
      let expected = try #require(shares.firstIndex { abs($0 - spot) < 0.001 })
      let colour = try #require(line[expected])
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
        await screen.passHalfAFrame()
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
        // The light is there in the one and not in the other, or this would say nothing.
        try await screen.until("the light, or none") {
          let light =
            (try? Self.gathered(screen, scheme: .dark, height: size.height, x: size.width / 2)) ?? -1
          return plain ? (0...6).contains(light) : light > 10
        }
        return ["new-thread", "composer", "send", "picker-place", "picker-model"].map { screen.frame($0) }
      }
      let with = try await frames(plain: false)
      let without = try await frames(plain: true)
      #expect(with == without, "\(with) and \(without)")
      #expect(with.compactMap { $0 }.count >= 4)
      await model.disconnect()
    }

    @Observable final class Light {
      var top: CGFloat? = 300
      var isGathered = false
      var zone = "America/Los_Angeles"
    }

    private struct Lit: View {
      let light: Light
      var moment = Date(timeIntervalSince1970: 1_798_573_800)
      var body: some View {
        NewThreadHorizon(
          top: light.top, field: CGRect(x: 150, y: 60, width: 600, height: 44), isGathered: light.isGathered,
          moment: moment
        )
        .environment(\.timeZone, TimeZone(identifier: light.zone) ?? .gmt)
        .background(LLA.Color.bg)
      }
    }

    private func lit(_ light: Light) -> HostedScreen {
      SystemMotion.on()
      let screen = HostedScreen(Lit(light: light), size: CGSize(width: 900, height: 400))
      screen.window.appearance = NSAppearance(named: .darkAqua)
      return screen
    }

    /// The height of the line at the page's middle; nil with none.
    private static func line(_ screen: HostedScreen) -> CGFloat? {
      let page = SidebarPixels.RGB(LLA.Palette.bg, .dark)
      let colours = SidebarPixels.column(of: screen.window.host, x: 450)
      let far = colours.enumerated().map { ($0, $1?.distance(to: page) ?? 0) }.max { $0.1 < $1.1 }
      return far.flatMap { $0.1 > 40 ? CGFloat($0.0) / SidebarPixels.scale : nil }
    }

    /// It is seen on its way there and back, going only the one way, and takes the time it should.
    @Test func itTravelsToTheFieldAndBack() async throws {
      let light = Light()
      let screen = lit(light)
      defer { screen.close() }
      try await screen.until("the line") { Self.line(screen) != nil }
      for (isGathered, end) in [(true, 104.0), (false, 300.0)] {
        light.isGathered = isGathered
        var seen: [CGFloat] = []
        let start = ContinuousClock.now
        // A busy machine may begin it late.
        while ContinuousClock.now - start < .milliseconds(1500)
          || abs((seen.last ?? 0) - end) > 2 && ContinuousClock.now - start < .seconds(10)
        {
          screen.window.host.layoutSubtreeIfNeeded()
          if let y = Self.line(screen) { seen.append(y) }
          await screen.passHalfAFrame()
        }
        #expect(abs((seen.last ?? 0) - end) <= 2, "\(seen)")
        #expect(seen.contains { $0 > 130 && $0 < 270 }, "\(seen)")
        #expect(
          zip(seen, seen.dropFirst()).allSatisfy { isGathered ? $1 <= $0 + 2 : $1 >= $0 - 2 }, "\(seen)")
      }
    }

    /// As the keyboard leaves a very short window: the room comes back in a movement, and the curve is in its place.
    @Test func itDoesNotDropInFromTheTop() async throws {
      let light = Light()
      light.top = nil
      let screen = lit(light)
      defer { screen.close() }
      for top in [280.0, 300] {
        try await Task.sleep(for: .milliseconds(100))
        withAnimation(.linear(duration: 0.4)) { light.top = top }
        let start = ContinuousClock.now
        while ContinuousClock.now - start < .milliseconds(600) {
          screen.window.host.layoutSubtreeIfNeeded()
          if let y = Self.line(screen) { #expect(y > 270) }
          await screen.passHalfAFrame()
        }
        #expect(Self.line(screen) != nil)
        withAnimation(.linear(duration: 0.1)) { light.top = nil }
        try await screen.until("none") { Self.line(screen) == nil }
      }
    }

    /// A Mac carried to another zone has that sky at once: noon in Los Angeles is a night in Tokyo.
    @Test func anotherTimeZoneIsAnotherSky() async throws {
      let light = Light()
      let screen = lit(light)
      defer { screen.close() }
      func colour() -> SidebarPixels.RGB? {
        guard let y = Self.line(screen) else { return nil }
        return SidebarPixels.column(of: screen.window.host, x: 450)[Int(y * SidebarPixels.scale)]
      }
      try await screen.until("day") { colour().map { $0.green > 200 } == true }
      light.zone = "Asia/Tokyo"
      try await screen.until("night") { colour().map { $0.green < 200 && $0.blue > $0.green } == true }
    }

    /// Its glow ends before the page does, where an iPhone's title or a wide iPad's window would cut it.
    @Test(arguments: [
      (CGSize(width: 402, height: 500), 74.0, false), (CGSize(width: 1366, height: 700), 658, true),
    ])
    func itHasNoEdge(_ size: CGSize, _ top: Double, _ shaded: Bool) throws {
      let page = SidebarPixels.RGB(LLA.Palette.bg, .dark)
      let light = NewThreadHorizon(
        top: top, shaded: shaded, moment: Date(timeIntervalSince1970: 1_798_573_800)
      )
      .frame(width: size.width, height: size.height).background(LLA.Color.bg)
      let image = SidebarPixels.Capture(of: light.background(.white), scheme: .dark)
      for y in [0, size.height - 0.5] {
        let rows = image.colours(in: CGRect(x: 0, y: y, width: size.width, height: 0.5))
        #expect(!rows.isEmpty)
        #expect((rows.map { $0.distance(to: page) }.max() ?? 99) <= 3)
      }
    }

    /// Nor do its sides, with the sun just up at the left or going down at the right: an iPhone on its side cuts
    /// them where its camera is.
    @Test(arguments: [8, 16.4])
    func itHasNoEdgeAtTheSides(_ hour: Double) throws {
      let page = SidebarPixels.RGB(LLA.Palette.bg, .dark)
      let size = CGSize(width: 750, height: 300)
      let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
      // Midnight there on 30 December.
      let moment = Date(timeIntervalSince1970: 1_798_617_600 + hour * 3600)
      let light = NewThreadHorizon(top: 230, shaded: false, moment: moment)
        .environment(\.timeZone, zone)
        .frame(width: size.width, height: size.height).background(LLA.Color.bg)
      let image = SidebarPixels.Capture(of: light.background(.white), scheme: .dark)
      for x in [0, size.width - 0.5] {
        let side = image.colours(in: CGRect(x: x, y: 0, width: 0.5, height: size.height))
        #expect((side.map { $0.distance(to: page) }.max() ?? 99) <= 3, "\(x)")
      }
    }

    /// Why a start failed goes under the field with the options to fix it, and the horizon stays clear of them.
    @Test func aFailedStartIsClearOfTheHorizon() async throws {
      let transport = ScriptedTransport()
      let model = try await Phone.macModel(transport)
      transport.script(.threadStart, [.failure(WorkspaceError(.internalError, "The folder is gone."))])
      let size = CGSize(width: 900, height: 420)
      let screen = HostedScreen(Self.newThread(model), size: size)
      defer { screen.close() }
      screen.window.appearance = NSAppearance(named: .darkAqua)
      try await screen.until("the field") { screen.has("send") }
      model.newThreadDraft.text = "Find the flaky test"
      await model.newThreadDraft.send()
      #expect(model.newThreadDraft.statusIsFailure)
      screen.click(at: CGPoint(x: 20, y: 20))
      try await screen.until("at rest, with why") { screen.has("new-thread-status") }
      let words = size.height - (try #require(screen.frame("new-thread-status"))).minY
      try await Task.sleep(for: .milliseconds(1200))
      let page = SidebarPixels.RGB(LLA.Palette.bg, .dark)
      let heights = Array(stride(from: words + 1, to: size.height, by: 0.5))
      let colours = SidebarPixels.rgb(of: screen.window.host, at: heights.map { CGPoint(x: 450, y: $0) })
      let line = try #require(
        zip(heights, colours).max {
          ($0.1?.distance(to: page) ?? 0) < ($1.1?.distance(to: page) ?? 0)
        })
      #expect((line.1?.distance(to: page) ?? 0) > 40)
      #expect(line.0 >= words + LLA.Space.xl - 2, "\(line) and \(words)")
      await model.disconnect()
    }

    /// Pictures, with `B4APP_SNAPSHOT_DIR` set: Los Angeles through 29 December. A window's capture draws no blur,
    /// so the light is written by itself, to be laid under the capture of the screen's words.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] != nil))
    func pictures() async throws {
      let directory = try #require(ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"])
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
