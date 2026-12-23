#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Synchronization
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The thread list's tiles, cards, rows and headings drawn by the phone's numbers, on the Mac at the
  /// width of an iPhone.
  @Suite(.serialized) @MainActor struct PhoneListViewsTests {
    private static let phone = SidebarMetrics.phone

    /// `view` as the phone's list draws it: 390 pt wide with no padding of its own, on the page.
    private static func onPhone<V: View>(_ view: V, width: CGFloat = 390) -> some View {
      view.environment(\.sidebarMetrics, .phone).frame(width: width, alignment: .leading)
        .background(LLA.Color.bg)
    }

    private static func fitted<V: View>(_ view: V) -> CGSize {
      let host = NSHostingView(rootView: view)
      host.layoutSubtreeIfNeeded()
      return host.fittingSize
    }

    private static func height<V: View>(_ view: V, width: CGFloat = 390) -> CGFloat {
      fitted(onPhone(view, width: width)).height
    }

    /// The columns `view` draws in, inside x `from` to `to` and y `top` to `bottom`.
    private static func ink<V: View>(
      _ view: V, x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>, width: CGFloat = 390,
      scheme: ColorScheme = .light
    ) -> ClosedRange<CGFloat>? {
      SidebarPixels.inkColumns(
        of: onPhone(view, width: width),
        in: CGRect(
          x: x.lowerBound, y: y.lowerBound, width: x.upperBound - x.lowerBound,
          height: y.upperBound - y.lowerBound), scheme: scheme)
    }

    /// The width `words` are drawn in at `font`, with nothing around them.
    private static func inkWidth(_ words: String, _ font: Font) throws -> CGFloat {
      let text = Text(words).font(font).foregroundStyle(LLA.Color.ink).fixedSize().padding(4)
        .background(LLA.Color.bg)
      let size = fitted(text)
      let drawn = try #require(SidebarPixels.inkColumns(of: text, in: CGRect(origin: .zero, size: size)))
      return drawn.upperBound - drawn.lowerBound
    }

    private static func thread(_ id: String, in model: WorkspaceModel) throws -> ConversationThread {
      try #require(model.threads.first { $0.id == id })
    }

    private static func card(
      _ model: WorkspaceModel, _ thread: ConversationThread, project: String? = nil,
      ask: String = "Waiting for your answer"
    ) -> SidebarCard {
      SidebarCard(
        model: model, thread: thread, project: project, content: .fallback(reason: ask), edge: .rest)
    }

    /// The card's header line, under its padding, and a row's whole height.
    private static let headerY: ClosedRange<CGFloat> = 12...34
    private static let rowY: ClosedRange<CGFloat> = 0...44
    /// The mark's, the title's and the time's parts of a line.
    private static let markX: ClosedRange<CGFloat> = 20...46
    private static let titleX: ClosedRange<CGFloat> = 46...300
    private static let timeX: ClosedRange<CGFloat> = 310...370

    // MARK: Under a thread

    /// How often `view`, on screen, reads the time again when the thread's pager moves the selection: once
    /// or more for each time it is drawn again.
    private static func redraws<V: View>(
      of view: V, _ id: String, in model: WorkspaceModel, presence: ListPresence
    ) async throws -> Int {
      let fixed = model.now()
      let counted = Counter()
      model.now = {
        counted.reads.withLock { $0 += 1 }
        return fixed
      }
      defer { model.now = { fixed } }
      let screen = HostedScreen(
        onPhone(view.environment(\.listPresence, presence)), size: CGSize(width: 390, height: 300))
      defer { screen.close() }
      func settle() async throws {
        var turns = 0
        try await screen.until("a few passes") {
          turns += 1
          return turns > 20
        }
      }
      try await screen.until("the view") { screen.has(id) }
      try await settle()
      let before = counted.reads.withLock { $0 }
      for thread in ["busy", "copy"] {
        model.selectedThreadId = thread
        try await settle()
      }
      model.selectedThreadId = nil
      return counted.reads.withLock { $0 } - before
    }

    /// The pager's frames depend on it: a thread covering the list moves the selection, and no card or
    /// row under it is drawn again. An app that is only not in front still shows its list.
    @Test(arguments: ["thread-card", "thread-row"]) func aCoveredListDoesNotFollowTheSelection(
      _ id: String
    ) async throws {
      let model = try await ListFixture.model()
      let asks = try Self.thread("asks", in: model)
      let quiet = try Self.thread("quiet", in: model)
      func redraws(_ presence: ListPresence) async throws -> Int {
        if id == "thread-card" {
          let card = SidebarCard(
            model: model, thread: asks, project: nil, content: .fallback(reason: "Waiting"))
          return try await Self.redraws(of: card, id, in: model, presence: presence)
        }
        return try await Self.redraws(
          of: SidebarRow(model: model, thread: quiet), id, in: model, presence: presence)
      }
      #expect(try await redraws(ListPresence()) > 0)
      #expect(try await redraws(ListPresence(active: false)) > 0)
      #expect(try await redraws(ListPresence(covered: true)) == 0)
      await model.disconnect()
    }

    /// A covered card keeps the face it had, whether or not the list gives it content, and shows what
    /// changed meanwhile when the list returns.
    @Test(arguments: [true, false]) func aCoveredCardKeepsItsLastFace(givenContent: Bool) async throws {
      let model = try await ListFixture.model()
      let shown = CoveredCard()
      shown.content = givenContent ? .fallback(reason: "The first ask") : nil
      let thread = try Self.thread("asks", in: model)
      let screen = HostedScreen(
        Self.onPhone(CoveredProbe(model: model, thread: thread, shown: shown)),
        size: CGSize(width: 390, height: 300))
      defer { screen.close() }
      try await screen.until("the card") { screen.has("thread-card") }
      let before = try #require(screen.label("thread-card"))
      let frame = try #require(screen.frame("thread-card"))
      #expect(before.contains(givenContent ? "The first ask" : "Waiting for your input"))
      shown.presence.covered = true
      shown.content = .fallback(reason: String(repeating: "A much longer second ask. ", count: 6))
      var turns = 0
      try await screen.until("a few passes") {
        turns += 1
        return turns > 20
      }
      #expect(screen.label("thread-card") == before)
      #expect(screen.frame("thread-card") == frame)
      shown.presence = ListPresence(since: Date())
      try await screen.until("the second ask") { screen.label("thread-card")?.contains("second ask") == true }
      await model.disconnect()
    }

    // MARK: Heights

    @Test func aPhoneRowIsFortyFourPointsTall() async throws {
      var tasked = ListFixture.thread(
        "tasked", "Run the suite", environment: ListFixture.b4app, turn: "t20", status: .terminal,
        outcome: .completed, at: 45)
      tasked.activity?.runningTasks = 2
      let model = try await ListFixture.model(extra: [ListFixture.approving, tasked])
      #expect(!model.accessories(for: try Self.thread("tasked", in: model)).isEmpty)
      #expect(SidebarTime.text(for: try Self.thread("busy", in: model), now: model.now()) == nil)
      for thread in model.threads {
        #expect(Self.height(SidebarRow(model: model, thread: thread)) == 44, "\(thread.id)")
      }
      await model.disconnect()
    }

    /// The padding, the header, the ask under it, Open, and the padding.
    @Test func aPhoneCardAddsUp() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("asks", in: model)
      let parts: [CGFloat] = [12, 22, 4, 20, 12, 44, 12]
      let sum = parts.reduce(0, +)
      #expect(sum == 126)
      #expect(Self.height(Self.card(model, thread)) == sum)
      #expect(Self.height(Self.card(model, thread, project: "hub")) == sum + 19)
      await model.disconnect()
    }

    @Test func theSpacesBetweenPhoneItems() async throws {
      let thread = ListFixture.approving
      let card = SidebarLayout.Item.card(thread, project: nil)
      let row = SidebarLayout.Item.row(thread, rank: .quiet)
      let group = ListLayout.Group(id: "p", title: "Docs", environmentId: "p", threads: [])
      let heading = SidebarLayout.Item.heading(group, collapsed: false, rollup: nil)
      func space(_ item: SidebarLayout.Item, after previous: SidebarLayout.Item?) -> CGFloat {
        SidebarList.space(above: item, after: previous, metrics: .phone)
      }
      #expect(space(card, after: nil) == 0)
      #expect(space(card, after: card) == 10)
      #expect(space(row, after: row) == 0)
      #expect(space(row, after: card) == 0)
      #expect(space(heading, after: row) == 0)
      #expect(space(heading, after: heading) == 0)
      #expect(space(.empty("No threads yet."), after: nil) == 44)
    }

    /// The list itself goes by the environment's numbers: with nothing to show, the empty line at 14 pt,
    /// 44 pt down.
    @Test func thePhonesEmptyLine() async throws {
      let model = try await ListFixture.model()
      let words = "Nothing has finished."
      let list = SidebarList(
        model: model, layout: SidebarLayout(counts: .init(), items: [.empty(words)]),
        collapsed: .constant([]))
      let line = Self.fitted(Text(words).font(LLAFont.sans(14))).height
      #expect(Self.height(list) == 44 + line)
      let drawn = try #require(Self.ink(list, x: 0...390, y: 44...60))
      #expect(
        abs(drawn.upperBound - drawn.lowerBound - (try Self.inkWidth(words, LLAFont.sans(14)))) <= 0.5)
      await model.disconnect()
    }

    // MARK: Columns

    /// The same thread as a card and as a row (its card hidden): marks, titles and times in the same
    /// columns, and the tiles' marks in the marks' column.
    @Test func aPhoneCardAndRowShareTheirEdges() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("asks", in: model)
      let card = Self.card(model, thread)
      let row = SidebarRow(model: model, thread: thread)
      let cardMark = try #require(Self.ink(card, x: Self.markX, y: Self.headerY))
      let rowMark = try #require(Self.ink(row, x: Self.markX, y: Self.rowY))
      #expect(abs(cardMark.lowerBound - rowMark.lowerBound) <= 0.5)
      // Centred in the 14 pt slot from x 28.
      #expect(abs((cardMark.lowerBound + cardMark.upperBound) / 2 - 35) <= 0.5)

      let cardTitle = try #require(Self.ink(card, x: Self.titleX, y: Self.headerY))
      let rowTitle = try #require(Self.ink(row, x: Self.titleX, y: Self.rowY))
      #expect(abs(cardTitle.lowerBound - rowTitle.lowerBound) <= 0.5)
      #expect(cardTitle.lowerBound >= 51 && cardTitle.lowerBound <= 52.5)

      let cardTime = try #require(Self.ink(card, x: Self.timeX, y: Self.headerY))
      let rowTime = try #require(Self.ink(row, x: Self.timeX, y: Self.rowY))
      #expect(abs(cardTime.upperBound - rowTime.upperBound) <= 0.5)
      #expect(abs(rowTime.upperBound - 362) <= 1.5)

      let tiles = SidebarTiles(counts: .init(needYou: 2, working: 0, finished: 2), filter: .constant(nil))
      let tileMark = try #require(Self.ink(tiles, x: Self.markX, y: 10...36))
      #expect(abs(tileMark.lowerBound - cardMark.lowerBound) <= 0.5)
      await model.disconnect()
    }

    /// The time ends where the card's padding begins, where the Mac's × would be, and hiding stays an
    /// action.
    @Test func aPhoneCardHasNoCloseButton() async throws {
      let model = try await ListFixture.model()
      let card = Self.card(model, try Self.thread("asks", in: model))
      let time = try #require(Self.ink(card, x: Self.timeX, y: Self.headerY))
      #expect(abs(time.upperBound - 362) <= 1.5)
      let screen = HostedScreen(Self.onPhone(card), size: CGSize(width: 390, height: 126))
      defer { screen.close() }
      try await screen.until("the card") { screen.has("thread-card") }
      #expect(screen.element("thread-card")?.customActions.map(\.name) == ["Open", "Hide card"])
      await model.disconnect()
    }

    @Test func theOpenButtonFillsTheCardsTextWidth() async throws {
      let model = try await ListFixture.model()
      let card = Self.card(model, try Self.thread("asks", in: model))
      // Across the button's middle, 12 pt and half its height above the card's bottom.
      let middle: CGFloat = 126 - 12 - 22
      let fill = try #require(Self.ink(card, x: 20...370, y: middle - 1...middle + 1))
      #expect(abs(fill.lowerBound - 51) <= 0.5)
      #expect(abs(fill.upperBound - 362) <= 0.5)
      // The 44 pt it is tall: ink just inside its top and bottom, the card's fill just outside.
      let ink = SidebarPixels.RGB(LLA.Palette.ink, .light)
      let bg = SidebarPixels.RGB(LLA.Palette.bg, .light)
      func at(_ y: CGFloat) -> SidebarPixels.RGB? {
        SidebarPixels.rgb(of: Self.onPhone(card), at: CGPoint(x: 100, y: y), scheme: .light)
      }
      #expect(at(middle - 21.5) == ink && at(middle + 21.5) == ink)
      #expect(at(middle - 22.5) == bg && at(middle + 22.5) == bg)
      await model.disconnect()
    }

    /// The wide button's ends are semicircles: its edge is where a 22 pt circle's is. A continuous capsule
    /// differs in the first point under its top, where it is flatter and starts over a point further in.
    @Test func theOpenButtonsEndsAreRound() async throws {
      let model = try await ListFixture.model()
      let card = Self.card(model, try Self.thread("asks", in: model))
      let top: CGFloat = 126 - 12 - 44
      for depth: CGFloat in [0.25, 0.5, 1, 2] {
        let y = top + depth
        let drawn = try #require(Self.ink(card, x: 30...370, y: y...y + 0.25))
        let rise = 22 - (depth + 0.125)
        let inset = 22 - (22 * 22 - rise * rise).squareRoot()
        #expect(abs(drawn.lowerBound - (51 + inset)) <= 0.6, "\(depth) pt down, leading")
        #expect(abs(drawn.upperBound - (362 - inset)) <= 0.6, "\(depth) pt down, trailing")
      }
      await model.disconnect()
    }

    /// A button grows by what its line of text grows, and is never under its height at the default size.
    @Test func aButtonsHeightNeverGoesUnderItsTarget() {
      // xSmall's body is 14 pt, from 17.
      #expect(CardCapsule.height(metrics: .phone, scale: 14 / 17) == 44)
      #expect(CardCapsule.height(metrics: .phone, scale: 1) == 44)
      #expect(CardCapsule.height(metrics: .phone, scale: 2) == 64)
      #expect(CardCapsule.height(metrics: .mac, scale: 1) == 24)
    }

    /// The selected row's fill is 16 pt from each side while the row itself is as wide as the screen.
    @Test func aPhoneRowsFillIsInsetAndItsTargetIsNot() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("quiet", in: model)
      let row = SidebarRow(model: model, thread: thread)
      model.selectedThreadId = nil
      let screen = HostedScreen(Self.onPhone(row), size: CGSize(width: 390, height: 44))
      defer { screen.close() }
      try await screen.until("the row") { screen.has("thread-row") }
      #expect(screen.frame("thread-row")?.width == 390)
      screen.click(at: CGPoint(x: 5, y: 22))
      try await screen.until("a click at the screen's edge to open it") { model.selectedThreadId == "quiet" }
      // Under the text, where the fill is all there is.
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .dark)
      let bg = SidebarPixels.RGB(LLA.Palette.bg, .dark)
      func at(_ x: CGFloat) -> SidebarPixels.RGB? {
        SidebarPixels.rgb(of: Self.onPhone(row), at: CGPoint(x: x, y: 22), scheme: .dark)
      }
      #expect(at(15.5) == bg && at(16.5) == fill)
      #expect(at(373.5) == fill && at(374.5) == bg)
      await model.disconnect()
    }

    // MARK: Tiles

    /// Three equal tiles, 16 pt from the sides and 8 apart; the mark leading and the count trailing on
    /// one 26 pt line, 12 pt in, and the label under it.
    @Test func thePhonesTiles() async throws {
      let tiles = SidebarTiles(counts: .init(needYou: 2, working: 0, finished: 2), filter: .constant(nil))
      let label = Self.fitted(Text("Finished").font(LLAFont.sans(12.5))).height
      #expect(abs(Self.height(tiles) - (10 + 26 + 2 + label + 9)) <= 0.5)
      let wide = (390 - 2 * 16 - 2 * 8) / CGFloat(3)
      // Down the tiles' leading and trailing padding, where only their fills are.
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .dark)
      func at(_ x: CGFloat, _ y: CGFloat = 30) -> SidebarPixels.RGB? {
        SidebarPixels.rgb(of: Self.onPhone(tiles), at: CGPoint(x: x, y: y), scheme: .dark)
      }
      for index in 0..<3 {
        let start = 16 + CGFloat(index) * (wide + 8)
        #expect(at(start + 0.5) == fill && at(start + wide - 0.5) == fill, "\(index)")
        #expect(at(start - 0.5) != fill && at(start + wide + 0.5) != fill, "\(index)")
        let count = try #require(
          Self.ink(tiles, x: start + 40...start + wide - 4, y: 12...34), "\(index)")
        #expect(abs(count.upperBound - (start + wide - 12)) <= 2, "\(index)")
        let words = try #require(
          Self.ink(tiles, x: start + 4...start + wide - 4, y: 38...52), "\(index)")
        #expect(abs(words.lowerBound - (start + 12)) <= 1.5, "\(index)")
      }
      // The corner's radius is 14: a point inside a 10 pt corner is outside it.
      #expect(at(16 + 3, 3) != fill && at(16 + 5, 5) == fill)
    }

    /// The narrowest column the list is drawn in, an iPad's 240 pt: every label and a two-digit count
    /// shrink as they need to and are whole, the count one text size up too.
    @Test func theTilesLabelsFitTheNarrowestColumn() throws {
      let metrics = Self.phone
      let fills = 240 - 2 * metrics.tilesSide - 2 * metrics.tilesSpacing
      let room = fills / 3 - metrics.tilePadding.leading - metrics.tilePadding.trailing
      #expect(room == 40)
      let counts = SidebarLayout.Counts(needYou: 28, working: 28, finished: 28)
      // What is read is above the baseline, where a cut word's ellipsis draws nothing, so a cut one is
      // narrower than the least a whole one shrinks to.
      let least: CGFloat = 0.7
      let tiles = SidebarTiles(counts: counts, filter: .constant(nil))
      for (index, filter) in SidebarFilter.allCases.enumerated() {
        let label = Text(filter.title).font(LLAFont.sans(metrics.tileLabel)).fixedSize()
        #expect(Self.fitted(label).width * least <= room, "\(filter)")
        let start = 16 + CGFloat(index) * (64 + 8)
        let words = try #require(Self.ink(tiles, x: start + 4...start + 60, y: 38...49, width: 240))
        let whole = try Self.inkWidth(filter.title, LLAFont.sans(metrics.tileLabel))
        #expect(words.upperBound - words.lowerBound >= whole * least - 1, "\(filter)")
      }
      // The Mac does not scale text, so xLarge (the body at 19 pt, from 17) is drawn by numbers that much
      // larger.
      for growth: CGFloat in [1, 19 / 17] {
        var grown = metrics
        grown.tileCount *= growth
        grown.markSlot *= growth
        let tiles = tiles.environment(\.sidebarMetrics, grown)
        let whole = try Self.inkWidth("28", LLAFont.sans(grown.tileCount, weight: .semibold))
        for index in 0..<3 {
          let start = 16 + CGFloat(index) * (64 + 8)
          let count = try #require(
            Self.ink(tiles, x: start + 12 + grown.markSlot...start + 60, y: 12...23, width: 240))
          #expect(count.upperBound - count.lowerBound >= whole * least - 1, "\(growth), tile \(index)")
        }
      }
    }

    /// A narrow column shrinks the words that do not fit it, never their tile: the three are one height,
    /// side by side and stacked, at every width and text size.
    @Test(arguments: [240, 264, 290, 390] as [CGFloat], [1, 19 / 17, 23 / 17, 53 / 17] as [CGFloat])
    func theTilesAreOneHeight(width: CGFloat, growth: CGFloat) throws {
      // The Mac does not scale text, so a larger size is drawn by numbers that much larger.
      var metrics = Self.phone
      metrics.tileLabel *= growth
      metrics.tileCount *= growth
      metrics.markSlot *= growth
      metrics.tileLine = metrics.tileLine.map { ($0 * growth).rounded() }
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .dark)
      for size in [DynamicTypeSize.large, .accessibility1] {
        let stacked = size.isAccessibilitySize
        let tiles = SidebarTiles(counts: .init(needYou: 28, working: 0, finished: 3), filter: .constant(nil))
          .environment(\.dynamicTypeSize, size).environment(\.sidebarMetrics, metrics)
        let height = Self.height(tiles, width: width)
        let fills = width - 2 * metrics.tilesSide
        let wide = stacked ? fills : (fills - 2 * metrics.tilesSpacing) / 3
        let tall = stacked ? (height - 2 * metrics.tilesSpacing) / 3 : height
        for (index, filter) in SidebarFilter.allCases.enumerated() {
          let across = stacked ? 0 : CGFloat(index) * (wide + metrics.tilesSpacing)
          let x = metrics.tilesSide + across + wide / 2
          let top = stacked ? CGFloat(index) * (tall + metrics.tilesSpacing) : 0
          for y in [top + 0.75, top + tall - 0.75] {
            #expect(
              SidebarPixels.rgb(
                of: Self.onPhone(tiles, width: width), at: CGPoint(x: x, y: y), scheme: .dark) == fill,
              "\(filter), \(stacked ? "stacked" : "side by side"), at \(y) of \(height)")
          }
        }
      }
    }

    // MARK: Text

    /// Every line of text at the phone's size, read as the width its words are drawn in.
    @Test func theTextIsDrawnAtThePhonesSizes() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("asks", in: model)
      let ask = "Waiting for your answer"
      let card = Self.card(model, thread, project: "Marketing site", ask: ask)
      let row = SidebarRow(model: model, thread: try Self.thread("quiet", in: model))
      let time = try #require(SidebarTime.text(for: thread, now: model.now()))
      let tiles = SidebarTiles(counts: .init(needYou: 28, working: 0, finished: 1), filter: .constant(nil))
      func expect(
        _ words: String, _ font: Font, _ drawn: ClosedRange<CGFloat>?,
        sourceLocation: SourceLocation = #_sourceLocation
      ) throws {
        let drawn = try #require(drawn, sourceLocation: sourceLocation)
        let width = try Self.inkWidth(words, font)
        #expect(
          abs(drawn.upperBound - drawn.lowerBound - width) <= 0.75, "\(words): \(drawn), \(width) wide",
          sourceLocation: sourceLocation)
      }
      let text: ClosedRange<CGFloat> = 46...300
      // The project from y 12, the header from 31, the ask from 57, the button from 89.
      try expect("Marketing site", LLAFont.sans(12.5), Self.ink(card, x: text, y: 12...28))
      try expect(thread.title, LLAFont.sans(17, weight: .medium), Self.ink(card, x: text, y: 31...53))
      try expect(time, LLAFont.mono(12.5), Self.ink(card, x: Self.timeX, y: 31...53))
      try expect(ask, LLAFont.sans(15), Self.ink(card, x: text, y: 57...77))
      try expect("Open", LLAFont.sans(15, weight: .medium), Self.ink(card, x: 150...260, y: 95...127))
      try expect("Mirror outbox review", LLAFont.sans(17), Self.ink(row, x: text, y: Self.rowY))
      try expect("28", LLAFont.sans(22, weight: .semibold), Self.ink(tiles, x: 60...125, y: 12...34))
      try expect("Need you", LLAFont.sans(12.5), Self.ink(tiles, x: 20...125, y: 38...53))
      await model.disconnect()
    }

    /// Radius 18: a point inside a 14 pt corner is outside it.
    @Test func aPhoneCardsCorners() async throws {
      let model = try await ListFixture.model()
      let card = Self.card(model, try Self.thread("asks", in: model))
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .dark)
      func at(_ inset: CGFloat) -> SidebarPixels.RGB? {
        SidebarPixels.rgb(of: Self.onPhone(card), at: CGPoint(x: 16 + inset, y: inset), scheme: .dark)
      }
      #expect(at(4.5) != fill)
      #expect(at(7) == fill)
      await model.disconnect()
    }

    // MARK: Headings

    /// The name at x 28 and 14 pt medium, a chevron 6 pt after it with no pointer over the heading, and
    /// the collapsed project's roll-up ending 28 pt from the trailing edge.
    @Test func aPhoneHeadingAlwaysShowsItsChevron() async throws {
      let model = try await ListFixture.model()
      let threads = model.threads.filter { $0.environmentId == ListFixture.marketing }
      let group = ListLayout.Group(
        id: ListFixture.marketing, title: "Marketing site", environmentId: ListFixture.marketing,
        threads: threads)
      let unread = try Self.thread("unread", in: model)
      let rollup = SidebarLayout.Rollup(thread: unread, state: .finished, needsOwner: false)
      let name = Self.fitted(Text(group.title).font(LLAFont.sans(14, weight: .medium)).fixedSize()).width
      func heading(collapsed: Bool) -> EnvironmentHeading {
        EnvironmentHeading(
          model: model, group: group, isCollapsed: collapsed, rollup: collapsed ? rollup : nil
        ) {}
      }
      var chevrons: [CGFloat] = []
      for collapsed in [false, true] {
        let heading = heading(collapsed: collapsed)
        #expect(Self.height(heading) == 44)
        let title = try #require(Self.ink(heading, x: 20...28 + name + 1, y: 0...44))
        #expect(title.lowerBound >= 28 && title.lowerBound <= 29.5)
        #expect(
          abs(
            title.upperBound - title.lowerBound
              - (try Self.inkWidth(group.title, LLAFont.sans(14, weight: .medium)))) <= 0.75)
        let chevron = try #require(
          Self.ink(heading, x: 28 + name + 2...28 + name + 30, y: 0...44), "collapsed \(collapsed)")
        #expect(chevron.lowerBound >= 28 + name + 5 && chevron.lowerBound <= 28 + name + 8.5)
        chevrons.append(chevron.upperBound - chevron.lowerBound)
      }
      // Down while open, right while collapsed: wide, then narrow.
      #expect(chevrons[0] > chevrons[1] + 1)
      #expect(Self.ink(heading(collapsed: false), x: 320...390, y: 0...44) == nil)
      let mark = try #require(Self.ink(heading(collapsed: true), x: 320...390, y: 0...44))
      #expect(abs(mark.upperBound - 362) <= 2)
      await model.disconnect()
    }

    /// A collapsed project whose roll-up needs the owner: its time at 12.5 pt, 8 pt before the mark, and
    /// a long project name is cut before either.
    @Test func aPhoneHeadingsRollupShowsItsTime() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("asks", in: model)
      let rollup = SidebarLayout.Rollup(thread: thread, state: .reply, needsOwner: true)
      let time = try #require(SidebarTime.text(for: thread, now: model.now()))
      let width = try Self.inkWidth(time, LLAFont.mono(12.5))
      for title in ["Docs", String(repeating: "Marketing site ", count: 8)] {
        let group = ListLayout.Group(id: "p", title: title, environmentId: "p", threads: [thread])
        let heading = EnvironmentHeading(model: model, group: group, isCollapsed: true, rollup: rollup) {}
        #expect(Self.height(heading) == 44)
        let mark = try #require(Self.ink(heading, x: 346...370, y: 0...44), "\(title)")
        #expect(abs(mark.upperBound - 362) <= 2, "\(title)")
        // The mark's 12 pt box starts at x 350.
        let drawn = try #require(Self.ink(heading, x: 322...346, y: 0...44), "\(title)")
        #expect(abs(drawn.upperBound - 342) <= 1.5, "\(title)")
        #expect(abs(drawn.upperBound - drawn.lowerBound - width) <= 0.75, "\(title)")
        // The chevron stays too, and nothing touches the time.
        #expect(Self.ink(heading, x: 318...325, y: 0...44) == nil, "\(title)")
        if title != "Docs" { #expect(Self.ink(heading, x: 295...318, y: 0...44) != nil) }
      }
      await model.disconnect()
    }

    // MARK: The largest text

    /// At an accessibility size the tiles are full-width lines, one under another, with the count at the
    /// trailing edge; and a long title takes up to three lines in a card and a row.
    @Test func atAccessibilitySizesTilesStackAndTitlesWrap() async throws {
      let model = try await ListFixture.model()
      func large<V: View>(_ view: V) -> some View {
        view.environment(\.dynamicTypeSize, .accessibility1)
      }
      let tiles = large(
        SidebarTiles(counts: .init(needYou: 2, working: 0, finished: 2), filter: .constant(nil)))
      let height = Self.height(tiles)
      let each = (height - 2 * 8) / 3
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .dark)
      for index in 0..<3 {
        let middle = CGFloat(index) * (each + 8) + each / 2
        for x in [16.5, 373.5] {
          #expect(
            SidebarPixels.rgb(of: Self.onPhone(tiles), at: CGPoint(x: x, y: middle), scheme: .dark) == fill,
            "tile \(index) at \(x)")
        }
        let count = try #require(
          Self.ink(tiles, x: 300...370, y: middle - 10...middle + 10), "tile \(index)")
        #expect(abs(count.upperBound - 362) <= 2, "tile \(index)")
      }

      var thread = try Self.thread("asks", in: model)
      let card = { Self.height(large(Self.card(model, thread))) }
      let row = { Self.height(large(SidebarRow(model: model, thread: thread))) }
      let (shortCard, shortRow) = (card(), row())
      thread.title = String(repeating: "Approve the migration ", count: 3)
      let (twoCard, twoRow) = (card(), row())
      thread.title = String(repeating: "Approve the migration ", count: 12)
      let (longCard, longRow) = (card(), row())
      #expect(twoCard > shortCard + 15 && twoRow > shortRow + 15)
      #expect(longCard > twoCard + 15 && longRow > twoRow + 15)
      thread.title = String(repeating: "Approve the migration ", count: 24)
      #expect(card() == longCard && row() == longRow)
      // At an ordinary size it stays on one line.
      #expect(Self.height(Self.card(model, thread)) == 126)
      await model.disconnect()
    }
  }

  /// How often the model's time was read.
  private final class Counter: Sendable {
    let reads = Mutex(0)
  }

  /// What `CoveredProbe` gives its card.
  @MainActor @Observable private final class CoveredCard {
    var content: CardContent?
    var presence = ListPresence()
  }

  /// A card whose content, and whether a thread covers its list, a test changes while it is on screen.
  private struct CoveredProbe: View {
    let model: WorkspaceModel
    let thread: ConversationThread
    let shown: CoveredCard

    var body: some View {
      SidebarCard(model: model, thread: thread, project: nil, content: shown.content)
        .environment(\.listPresence, shown.presence)
    }
  }
#endif
