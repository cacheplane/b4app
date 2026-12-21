#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The Mac sidebar's views: the plain 30 pt row, the three tiles that filter, the eased list and the
  /// view options without the quiet threads' picker.
  @Suite(.serialized) @MainActor struct SidebarViewsTests {
    /// A row as the sidebar draws it: the column's 10 pt padding around it, 240 pt wide.
    private static func inColumn(_ row: SidebarRow) -> some View {
      row.padding(.horizontal, ThreadRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth)
    }

    // MARK: Rows

    @Test func aRowIsThirtyPointsTall() async throws {
      let model = try await ListFixture.model(extra: [ListFixture.approving])
      #expect(SidebarRow.height == 30)
      for thread in model.threads {
        let host = NSHostingView(rootView: Self.inColumn(SidebarRow(model: model, thread: thread)))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height == 30, "\(thread.id)")
      }
      await model.disconnect()
    }

    @Test func aRowThatNeedsTheOwnerHasAMediumTitleAndAnInkTime() {
      #expect(SidebarRow.titleWeight(needsOwner: true) == .medium)
      #expect(SidebarRow.titleWeight(needsOwner: false) == .regular)
      #expect(SidebarRow.timeIsInk(needsOwner: true))
      #expect(!SidebarRow.timeIsInk(needsOwner: false))
    }

    /// The time sits at the row's trailing edge, x 200 to 224: a finished row draws ink there, a
    /// working row draws nothing.
    @Test func aWorkingRowDrawsNoTime() async throws {
      let model = try await ListFixture.model()
      let finished = try #require(model.threads.first { $0.id == "unread" })
      let working = try #require(model.threads.first { $0.id == "busy" })
      #expect(SidebarTime.text(for: finished, now: model.now()) == "3m")
      func inked(_ thread: ConversationThread) -> CGFloat {
        SidebarPixels.maxAlpha(
          of: Self.inColumn(SidebarRow(model: model, thread: thread)),
          in: CGRect(x: 200, y: 8, width: 24, height: 14))
      }
      #expect(inked(finished) > 0.5)
      #expect(inked(working) == 0)
      await model.disconnect()
    }

    @Test func theRowSpeaksAsTheOldRowDid() async throws {
      let model = try await ListFixture.model(extra: [ListFixture.approving])
      for id in ["approving", "unread", "busy", "quiet"] {
        let thread = try #require(model.threads.first { $0.id == id })
        let screen = HostedScreen(
          Self.inColumn(SidebarRow(model: model, thread: thread)), size: CGSize(width: 240, height: 30))
        defer { screen.close() }
        try await screen.until("the row") { screen.has("thread-row") }
        #expect(
          screen.label("thread-row") == ThreadRow.accessibilityLabel(model: model, thread: thread), "\(id)")
        #expect(screen.value("thread-row") == model.threadState(thread).rawValue, "\(id)")
      }
      await model.disconnect()
    }

    // MARK: Tiles

    @Test func pressingATileTurnsItOnAndPressingItAgainTurnsItOff() {
      for filter in SidebarFilter.allCases {
        #expect(SidebarTiles.next(current: nil, pressed: filter) == filter)
        #expect(SidebarTiles.next(current: filter, pressed: filter) == nil)
      }
    }

    @Test func pressingAnotherTileSwitchesToIt() {
      #expect(SidebarTiles.next(current: .needYou, pressed: .working) == .working)
      #expect(SidebarTiles.next(current: .working, pressed: .finished) == .finished)
      #expect(SidebarTiles.next(current: .finished, pressed: .needYou) == .needYou)
    }

    @Test func aTileSpeaksItsCount() {
      #expect(SidebarTiles.accessibilityLabel(.needYou, count: 3) == "Need you, 3")
      #expect(SidebarTiles.accessibilityLabel(.working, count: 0) == "Working, 0")
      #expect(SidebarTiles.accessibilityLabel(.finished, count: 12) == "Finished, 12")
    }

    /// The "Need you" tile is the first of three in x 12 to 228: its fill just inside its leading edge,
    /// clear of the mark and the text, is ink when it is on and `surfaceRaised` when it is off.
    @Test func thePressedTileIsInk() {
      let counts = SidebarLayout.Counts(needYou: 3, working: 1, finished: 0)
      for scheme in [ColorScheme.light, .dark] {
        func edge(_ filter: SidebarFilter?) -> SidebarPixels.RGB? {
          let tiles = SidebarTiles(counts: counts, filter: .constant(filter)).frame(width: 240)
          let size = NSHostingView(rootView: tiles).fittingSize
          return SidebarPixels.rgb(of: tiles, at: CGPoint(x: 14, y: size.height / 2), scheme: scheme)
        }
        #expect(edge(.needYou) == SidebarPixels.RGB(LLA.Palette.ink, scheme), "\(scheme)")
        #expect(edge(nil) == SidebarPixels.RGB(LLA.Palette.surfaceRaised, scheme), "\(scheme)")
        #expect(edge(.working) == SidebarPixels.RGB(LLA.Palette.surfaceRaised, scheme), "\(scheme)")
      }
    }

    // MARK: The list

    @Test func theMotionNumbers() {
      #expect(SidebarMotion.height == 0.32)
      #expect(SidebarMotion.opacity == 0.24)
      #expect(SidebarMotion.reduced == 0.2)
    }

    /// Under Reduce Motion a change that only adds items has a zero-length animation, so nothing slides;
    /// one that takes an item away has 0.2 s, the leaving item's fade. Without Reduce Motion, 0.32 s.
    @Test func underReduceMotionTheListMovesNothing() {
      #expect(SidebarMotion.animation(reduceMotion: true, removes: false) == .linear(duration: 0))
      #expect(SidebarMotion.animation(reduceMotion: true, removes: true) == .easeOut(duration: 0.2))
      for removes in [false, true] {
        #expect(SidebarMotion.animation(reduceMotion: false, removes: removes) == .easeOut(duration: 0.32))
      }
      #expect(!SidebarMotion.removes(from: ["a", "b"], to: ["a", "x", "b"]))
      #expect(SidebarMotion.removes(from: ["a", "b"], to: ["a"]))
      #expect(SidebarMotion.removes(from: ["a", "row-b-quiet"], to: ["a", "row-b-finished"]))
      #expect(!SidebarMotion.removes(from: [], to: ["a"]))
    }

    /// Under Reduce Motion, in a hosted window: three 30 pt bands on white, gray, black (the item) and
    /// gray, with the list's motion. Taken away, the black band fades in place while the band after it
    /// holds, then that band jumps up. Brought back, the band after it jumps down at once while the
    /// black band fades in. Nothing slides.
    @Test func underReduceMotionOnlyTheItemFadesAndNothingSlides() {
      let probe = FadeProbe()
      let window = SnapshotWindow(
        rootView: FadeProbeView(probe: probe), untitled: true, size: CGSize(width: 100, height: 200))
      defer { window.window.close() }
      RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      let gray = Self.darkness(window, at: 85)
      #expect(gray > 0.2 && gray < 0.5, "the bottom band is gray: \(gray)")
      #expect(Self.darkness(window, at: 45) > 0.95)

      func held(_ bottom: CGFloat) -> Bool { abs(bottom - gray) < 0.02 }
      func fading(_ middle: CGFloat) -> Bool { middle > gray + 0.05 && middle < 0.95 }

      // Taken away: some frame shows the item part-faded with the band after it still in place; at the
      // end that band has moved up.
      probe.shown = false
      let leaving = Self.frames(window) { abs($0.middle - gray) < 0.02 && $0.bottom < 0.02 }
      #expect(leaving.contains { fading($0.middle) && held($0.bottom) }, "\(leaving)")
      #expect(abs((leaving.last?.middle ?? 0) - gray) < 0.02 && (leaving.last?.bottom ?? 1) < 0.02)

      // Brought back: in every frame where the item shows at all, the band after it is already in its
      // place (it jumped, it did not slide); some frame shows the item part-faded; at the end it is whole.
      probe.shown = true
      let entering = Self.frames(window) { $0.middle > 0.95 }
      #expect(entering.filter { $0.middle > gray + 0.05 }.allSatisfy { held($0.bottom) }, "\(entering)")
      #expect(entering.contains { fading($0.middle) }, "\(entering)")
      #expect((entering.last?.middle ?? 0) > 0.95)
    }

    /// The middle and bottom bands' darkness, frame by frame, until `settled` holds or 3 s pass. The run
    /// loop is turned between frames, so the window's update lands even while other suites keep the
    /// main thread busy.
    private static func frames(
      _ window: SnapshotWindow<FadeProbeView>, until settled: ((middle: CGFloat, bottom: CGFloat)) -> Bool
    ) -> [(middle: CGFloat, bottom: CGFloat)] {
      var frames: [(middle: CGFloat, bottom: CGFloat)] = []
      let deadline = Date().addingTimeInterval(3)
      while Date() < deadline {
        let frame = (middle: darkness(window, at: 45), bottom: darkness(window, at: 85))
        frames.append(frame)
        if frames.count > 1 && settled(frame) { break }
        RunLoop.main.run(until: Date().addingTimeInterval(0.004))
      }
      return frames
    }

    /// How dark (0 white, 1 black) the window draws the point at x 50, `y` from the top.
    private static func darkness(_ window: SnapshotWindow<FadeProbeView>, at y: CGFloat) -> CGFloat {
      let host = window.host
      host.layoutSubtreeIfNeeded()
      window.window.displayIfNeeded()
      guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return 0 }
      host.cacheDisplay(in: host.bounds, to: rep)
      let scale = CGFloat(rep.pixelsWide) / host.bounds.width
      let colour = rep.colorAt(x: Int(50 * scale), y: Int(y * scale))?.usingColorSpace(.deviceGray)
      return 1 - (colour?.whiteComponent ?? 1)
    }

    /// Needs you first over the fixture: three cards (drawn as rows for now), 8 pt, the finished row,
    /// 14 pt, two working rows, 14 pt, three quiet rows; rows 1 pt apart.
    @Test func theListDrawsItsRowsAndGaps() async throws {
      let model = try await ListFixture.model(extra: [ListFixture.approving])
      let layout = model.sidebarLayout(filter: nil, collapsed: [])
      #expect(
        layout.items.map(\.id) == [
          "card-approving", "card-asks", "card-failed", "gap-cards", "row-unread", "gap-working",
          "row-pinned", "row-busy", "gap-quiet", "row-quiet", "row-copy", "row-loose",
        ])
      let rows: CGFloat = 9 * SidebarRow.height + 5 * LLA.Metrics.rowGap
      #expect(Self.height(model, layout) == rows + 8 + 14 + 14)
      // Filtered to the working threads: two rows.
      let working = model.sidebarLayout(filter: .working, collapsed: [])
      #expect(Self.height(model, working) == 2 * SidebarRow.height + LLA.Metrics.rowGap)
      await model.disconnect()
    }

    /// By environment, b4app collapsed: its heading alone, then each other project's heading 6 pt
    /// below the row above it.
    @Test func aHeadingHasSixPointsAboveIt() async throws {
      let transport = ScriptedTransport()
      let model = try await ListFixture.model(transport)
      transport.emit(try .viewSettingsChanged(ViewSettings(arrangement: .byEnvironment)))
      try await waitUntil("by environment") { model.viewSettings.arrangement == .byEnvironment }
      let layout = model.sidebarLayout(filter: nil, collapsed: [ListFixture.b4app])
      // Cards: asks and failed. Then b4app (collapsed), Marketing site (busy, copy), No folder (loose).
      #expect(
        layout.items.map(\.id) == [
          "card-asks", "card-failed", "gap-cards", "heading-\(ListFixture.b4app)",
          "heading-\(ListFixture.marketing)", "row-busy", "row-copy",
          "heading-\(ListLayout.Group.noFolderId)", "row-loose",
        ])
      let cards = 2 * SidebarRow.height + LLA.Metrics.rowGap
      let headings = 3 * EnvironmentHeading.height + 6 + 6
      let rows = 3 * SidebarRow.height + LLA.Metrics.rowGap
      #expect(Self.height(model, layout) == cards + 8 + 6 + headings + rows)
      await model.disconnect()
    }

    private static func height(_ model: WorkspaceModel, _ layout: SidebarLayout) -> CGFloat {
      let host = NSHostingView(
        rootView: SidebarList(model: model, layout: layout, collapsed: .constant([]))
          .padding(.horizontal, ThreadRow.sidebarPadding)
          .frame(width: LLA.Metrics.sidebarWidth))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.height
    }

    // MARK: View options

    @Test func theMacMenuHasNoQuietThreadsPicker() {
      #expect(!ViewOptions.showsQuietThreads)
    }
  }

  @Observable @MainActor final class FadeProbe {
    var shown = true
  }

  /// Three 30 pt bands under the list's Reduce Motion motion; the middle one comes and goes.
  struct FadeProbeView: View {
    let probe: FadeProbe

    var body: some View {
      let bands: [(id: String, colour: Color)] =
        [("top", .gray)] + (probe.shown ? [("item", .black)] : []) + [("bottom", .gray)]
      VStack(spacing: 0) {
        ForEach(Array(bands.enumerated()), id: \.element.id) { index, band in
          band.colour.frame(height: 30)
            .transition(SidebarMotion.transition(reduceMotion: true))
        }
      }
      // As `SidebarList` decides it: hiding the band takes it away, showing it only adds.
      .animation(SidebarMotion.animation(reduceMotion: true, removes: !probe.shown), value: probe.shown)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .background(Color.white)
    }
  }

  /// Test helper. Renders a view with `ImageRenderer` at 4x in a colour scheme and reads its pixels.
  @MainActor enum SidebarPixels {
    /// A colour as 8-bit sRGB components.
    struct RGB: Equatable, CustomStringConvertible {
      var red: Int
      var green: Int
      var blue: Int

      init(red: Int, green: Int, blue: Int) {
        self.red = red
        self.green = green
        self.blue = blue
      }

      /// The palette pair's value in `scheme`.
      init(_ pair: LLA.Dynamic, _ scheme: ColorScheme) {
        let hex = scheme == .dark ? pair.dark : pair.light
        self.init(red: Int(hex >> 16 & 0xFF), green: Int(hex >> 8 & 0xFF), blue: Int(hex & 0xFF))
      }

      var description: String { String(format: "#%02X%02X%02X", red, green, blue) }
    }

    private static let scale: CGFloat = 4

    private static func bitmap<V: View>(_ view: V, scheme: ColorScheme) -> NSBitmapImageRep? {
      let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
      renderer.scale = scale
      guard let image = renderer.cgImage else { return nil }
      return NSBitmapImageRep(cgImage: image)
    }

    /// The opaque colour at `point`, in the view's own points from its top-left; nil where nothing
    /// opaque is drawn. The renderer draws in sRGB; `colorAt` tags the components as calibrated RGB
    /// without converting them, so they are read as they are.
    static func rgb<V: View>(of view: V, at point: CGPoint, scheme: ColorScheme) -> RGB? {
      guard let rep = bitmap(view, scheme: scheme),
        let colour = rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)),
        colour.alphaComponent > 0.99
      else { return nil }
      return RGB(
        red: Int((colour.redComponent * 255).rounded()), green: Int((colour.greenComponent * 255).rounded()),
        blue: Int((colour.blueComponent * 255).rounded()))
    }

    /// The most opaque pixel's alpha (0 to 1) inside `rect`, in the view's own points.
    static func maxAlpha<V: View>(of view: V, in rect: CGRect) -> CGFloat {
      guard let rep = bitmap(view, scheme: .light) else { return 0 }
      var most: CGFloat = 0
      for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
          most = max(most, rep.colorAt(x: x, y: y)?.alphaComponent ?? 0)
        }
      }
      return most
    }
  }
#endif
