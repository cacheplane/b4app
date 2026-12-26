#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The Mac sidebar's margins, read from what is drawn: a row's or a heading's words start 12 pt from the
  /// column's left edge and its mark ends 12 pt from the right one.
  @Suite(.serialized) @MainActor struct SidebarGridTests {
    private static let margin: CGFloat = 12
    private static let width = LLA.Metrics.sidebarWidth
    /// Every device pixel of a 30 pt row but its fill's rounded corners.
    private static let line = CGRect(x: 0, y: 8, width: width, height: 14)

    /// A view as the sidebar's list draws it, on white.
    private static func inColumn<V: View>(_ view: V, width: CGFloat = width) -> some View {
      view.padding(.horizontal, SidebarRow.sidebarPadding).frame(width: width).background(Color.white)
    }

    private static func row(
      _ model: WorkspaceModel, _ thread: ConversationThread, metrics: SidebarMetrics = .mac
    ) -> some View {
      inColumn(SidebarRow(model: model, thread: thread).environment(\.sidebarMetrics, metrics))
    }

    /// The fixture's thread, with a title whose first letter's stem and last letter's edge are close to
    /// its text's own edges.
    private static func thread(
      _ id: String, _ title: String = "Hub", running: Int = 0, failed: Int = 0, in model: WorkspaceModel
    ) throws -> ConversationThread {
      var thread = try #require(model.threads.first { $0.id == id })
      thread.title = title
      thread.activity?.runningTasks = running
      thread.activity?.failedTasks = failed
      return thread
    }

    /// Where the ink of `text`, drawn by itself from x 0, starts and ends: a letter's own side bearings.
    private static func ink(of text: String, font: Font) throws -> ClosedRange<CGFloat> {
      let drawn = Text(text).font(font).foregroundStyle(LLA.Color.ink).fixedSize()
        .frame(width: 200, height: 20, alignment: .leading).background(Color.white)
      return try #require(
        SidebarPixels.inkColumns(of: drawn, in: CGRect(x: 0, y: 0, width: 200, height: 20)))
    }

    private static func ink<V: View>(
      _ view: V, from x: CGFloat = 0, to end: CGFloat = width
    ) -> ClosedRange<CGFloat>? {
      SidebarPixels.inkColumns(
        of: view, in: CGRect(x: x, y: line.minY, width: end - x, height: line.height))
    }

    private static func near(_ value: CGFloat?, _ expected: CGFloat) -> Bool {
      value.map { abs($0 - expected) <= 0.5 } ?? false
    }

    private static let title = LLAFont.sans(SidebarMetrics.mac.titleSize, weight: .regular)

    // MARK: Rows

    @Test func aRowsTitleStartsOnTheLeftMargin() async throws {
      let model = try await ListFixture.model()
      let bearing = try Self.ink(of: "Hub", font: Self.title).lowerBound
      #expect(bearing < 1.5)
      for id in ["busy", "unread", "quiet"] {
        let start = Self.ink(Self.row(model, try Self.thread(id, in: model)))?.lowerBound
        #expect(Self.near(start, Self.margin + bearing), "\(id): \(start ?? -1)")
      }
      await model.disconnect()
    }

    @Test func aRowsMarkEndsOnTheRightMargin() async throws {
      let model = try await ListFixture.model(extra: [ListFixture.approving])
      for id in ["busy", "unread", "asks", "approving", "failed"] {
        let ink = Self.ink(Self.row(model, try Self.thread(id, in: model)), from: 100)
        #expect(Self.near(ink?.upperBound, Self.width - Self.margin), "\(id): \(ink?.upperBound ?? -1)")
        // The mark alone, whole.
        #expect(Self.near(ink?.lowerBound, Self.width - Self.margin - MarkMetrics.mac.disc), "\(id)")
      }
      await model.disconnect()
    }

    @Test func aQuietRowDrawsNothingAtTheRight() async throws {
      let model = try await ListFixture.model()
      let end = Self.margin + (try Self.ink(of: "Hub", font: Self.title).upperBound)
      let row = Self.row(model, try Self.thread("quiet", in: model))
      #expect(Self.near(Self.ink(row)?.upperBound, end))
      #expect(Self.ink(row, from: end + 1) == nil)
      await model.disconnect()
    }

    /// A quiet thread of half an hour ago, and a finished one of three minutes: the same rows with the time
    /// draw it.
    @Test func aRowDrawsNoTime() async throws {
      let model = try await ListFixture.model()
      var timed = SidebarMetrics.mac
      timed.showsTime = true
      let quiet = try Self.thread("quiet", in: model)
      #expect(SidebarTime.text(for: quiet, now: model.now()) == "30m")
      #expect(Self.ink(Self.row(model, quiet), from: 60) == nil)
      #expect(Self.ink(Self.row(model, quiet, metrics: timed), from: 60) != nil)
      // Left of the mark.
      let finished = try Self.thread("unread", in: model)
      let mark = Self.width - Self.margin - MarkMetrics.mac.disc - 1
      #expect(Self.ink(Self.row(model, finished), from: 60, to: mark) == nil)
      #expect(Self.ink(Self.row(model, finished, metrics: timed), from: 60, to: mark) != nil)
      await model.disconnect()
    }

    @Test func theSelectedRowsFillReachesEightPointsPastEachMargin() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("quiet", in: model)
      model.selectedThreadId = thread.id
      let row = Self.row(model, thread)
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .light)
      let white = SidebarPixels.RGB(red: 255, green: 255, blue: 255)
      for (x, expected) in [(3.5, white), (4.5, fill), (235.5, fill), (236.5, white)] {
        #expect(SidebarPixels.rgb(of: row, at: CGPoint(x: x, y: 15), scheme: .light) == expected, "\(x)")
      }
      await model.disconnect()
    }

    @Test func aTaskMarkerSitsBeforeTheMark() async throws {
      let model = try await ListFixture.model()
      let count = try Self.ink(of: "2", font: LLAFont.rowAccessory)
      // The count's box ends where the marker does.
      let after = LLAFont.monoAdvance(ThreadAccessoryMetrics.mac.text) - count.upperBound
      let edge = Self.width - Self.margin
      let mark = edge - MarkMetrics.mac.disc
      let busy = Self.row(model, try Self.thread("busy", running: 2, in: model))
      let marker = Self.ink(busy, from: 100, to: mark - 1)
      #expect(Self.near(marker?.upperBound, mark - 8 - after), "\(marker?.upperBound ?? -1)")
      #expect(Self.near(Self.ink(busy, from: 100)?.upperBound, edge))

      let quiet = Self.ink(
        Self.row(model, try Self.thread("quiet", running: 2, in: model)), from: 100)
      #expect(Self.near(quiet?.upperBound, edge - after), "\(quiet?.upperBound ?? -1)")
      // A failure is its glyph alone.
      let failed = Self.ink(
        Self.row(model, try Self.thread("quiet", failed: 1, in: model)), from: 100)
      #expect(Self.near(failed?.upperBound, edge), "\(failed?.upperBound ?? -1)")
      #expect((failed?.lowerBound ?? 0) >= edge - ThreadAccessoryMetrics.mac.glyph - 0.5)
      await model.disconnect()
    }

    @Test func aLongTitleIsCutBeforeTheMarker() async throws {
      let model = try await ListFixture.model()
      let long = String(repeating: "Hub retention ", count: 5).prefix(60)
      #expect(long.count == 60)
      let edge = Self.width - Self.margin
      let mark = edge - MarkMetrics.mac.disc
      let marker =
        mark - 8
        - ThreadAccessoryLayout.width(
          of: ThreadAccessory(
            id: "tasks", priority: 0, symbol: "play.fill", text: "2", tint: .running, spokenLabel: ""),
          metrics: .mac)
      let short = Self.row(model, try Self.thread("busy", running: 2, in: model))
      let cut = Self.row(model, try Self.thread("busy", String(long), running: 2, in: model))
      // The same marker and mark beside either title.
      #expect(Self.ink(cut, from: marker - 1) == Self.ink(short, from: marker - 1))
      #expect(
        Self.ink(cut, from: marker - 1, to: mark - 1) == Self.ink(short, from: marker - 1, to: mark - 1))
      #expect(Self.near(Self.ink(cut, from: marker - 1)?.upperBound, edge))
      // The title comes up to the gap before the marker and no further.
      let title = Self.ink(cut, to: marker - 1)?.upperBound ?? 0
      #expect(title <= marker - 7.5 && title > marker - 30, "\(title)")
      await model.disconnect()
    }

    /// A Mac set to always show scroll bars takes the bar's width from the list: the margins are the
    /// narrower list's own.
    @Test func aScrollBarKeepsTheMargins() async throws {
      func scroller(_ view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap(scroller).first
      }
      let model = try await ListFixture.model()
      // Rows alone, the finished one first, in a list longer than the window is tall.
      model.threads = try ["unread", "busy", "pinned", "quiet", "copy", "loose"].map {
        try Self.thread($0, in: model)
      }
      let peek = SidebarPeek()
      let screen = HostedScreen(
        SidebarView(model: model).frame(width: Self.width).background(Color.white).environment(peek),
        size: CGSize(width: Self.width, height: 240))
      defer { screen.close() }
      screen.window.appearance = NSAppearance(named: .aqua)
      try await screen.until("the rows") { peek.rowFrames["loose"] != nil }
      let scroll = try #require(scroller(screen.window.host))
      scroll.scrollerStyle = .legacy
      scroll.autohidesScrollers = false
      scroll.hasVerticalScroller = true
      scroll.tile()
      try screen.layout("the bar") { (peek.rowFrames["unread"]?.width ?? 232) < 225 }
      let list = scroll.contentView.bounds.width
      #expect(list < Self.width - 10)
      let frame = try #require(peek.rowFrames["unread"])
      #expect(frame.minX == 4 && frame.maxX == list - 4)
      let ink = SidebarPixels.inkColumns(
        of: screen.window.host, in: CGRect(x: 5, y: frame.minY + 8, width: list - 10, height: 14))
      let bearing = try Self.ink(of: "Hub", font: Self.title).lowerBound
      #expect(Self.near(ink?.lowerBound, Self.margin + bearing), "\(ink?.lowerBound ?? -1)")
      #expect(Self.near(ink?.upperBound, list - Self.margin), "\(ink?.upperBound ?? -1) of \(list)")
      await model.disconnect()
    }

    // MARK: Cards

    private static let content = CardContent(
      ask: "Hub", chip: "Hub", buttons: [.open], requestId: "r1")

    private static func card(
      _ model: WorkspaceModel, _ thread: ConversationThread, metrics: SidebarMetrics = .mac
    ) -> some View {
      inColumn(
        SidebarCard(model: model, thread: thread, project: nil, content: content, edge: .rest)
          .environment(\.sidebarMetrics, metrics))
    }

    /// The ink inside the card between `x` and `end`, on the line `height` tall whose top is `y`.
    private static func ink<V: View>(
      inCard card: V, y: CGFloat, height: CGFloat, from x: CGFloat = 14, to end: CGFloat = 226
    ) -> ClosedRange<CGFloat>? {
      SidebarPixels.inkColumns(of: card, in: CGRect(x: x, y: y, width: end - x, height: height))
    }

    private static let m = SidebarMetrics.mac
    private static let cardText = margin + 10

    @Test func aCardsBoxSitsOnBothMargins() async throws {
      let model = try await ListFixture.model()
      let card = Self.card(model, try Self.thread("asks", in: model))
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .dark)
      let white = SidebarPixels.RGB(red: 255, green: 255, blue: 255)
      // Half a point inside is past the edge's line.
      for (x, expected) in [(11.5, white), (12.75, fill), (227.25, fill), (228.5, white)] {
        #expect(SidebarPixels.rgb(of: card, at: CGPoint(x: x, y: 30), scheme: .dark) == expected, "\(x)")
      }
      await model.disconnect()
    }

    @Test func aCardsTextStartsAtItsPadding() async throws {
      let model = try await ListFixture.model()
      let card = Self.card(model, try Self.thread("asks", in: model))
      func bearing(_ font: Font) throws -> CGFloat { try Self.ink(of: "Hub", font: font).lowerBound }

      let title = Self.ink(inCard: card, y: 10, height: Self.m.headerLine)?.lowerBound
      let titleBearing = try bearing(LLAFont.sans(Self.m.titleSize, weight: .medium))
      #expect(Self.near(title, Self.cardText + titleBearing), "\(title ?? -1)")

      var y = 10 + Self.m.headerLine + Self.m.askSpacing
      let ask = Self.ink(inCard: card, y: y, height: Self.m.askLine)?.lowerBound
      #expect(Self.near(ask, Self.cardText + (try bearing(LLAFont.sans(Self.m.askSize)))), "\(ask ?? -1)")

      // The chip's box, by its fill, and its words inside its padding.
      y += Self.m.askLine + Self.m.chipSpacing
      let chip = 2 * Self.m.chipPadding.height + Self.m.chipLine
      let surface = SidebarPixels.RGB(LLA.Palette.surface, .light)
      let bg = SidebarPixels.RGB(LLA.Palette.bg, .light)
      for (x, expected) in [(Self.cardText - 0.5, bg), (Self.cardText + 0.5, surface)] {
        let drawn = SidebarPixels.rgb(of: card, at: CGPoint(x: x, y: y + chip / 2), scheme: .light)
        #expect(drawn == expected, "\(x)")
      }

      y += chip + Self.m.buttonsSpacing
      let button = Self.ink(inCard: card, y: y, height: Self.m.buttonHeight)?.lowerBound
      #expect(Self.near(button, Self.cardText), "\(button ?? -1)")
      await model.disconnect()
    }

    @Test func aCardDrawsNoMarkTimeOrCross() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("asks", in: model)
      #expect(SidebarTime.text(for: thread, now: model.now()) != nil)
      let title = try Self.ink(of: "Hub", font: LLAFont.sans(Self.m.titleSize, weight: .medium))
      let drawn = Self.ink(
        inCard: Self.card(model, thread), y: 10, height: Self.m.headerLine)
      // The title's ink is all there is on its line.
      #expect(Self.near(drawn?.lowerBound, Self.cardText + title.lowerBound), "\(drawn?.lowerBound ?? -1)")
      #expect(Self.near(drawn?.upperBound, Self.cardText + title.upperBound), "\(drawn?.upperBound ?? -1)")
      await model.disconnect()
    }

    /// The task marker is alone at the right of the title's line, ending at the card's padding.
    @Test func aCardWithATaskKeepsItsMarker() async throws {
      let model = try await ListFixture.model()
      let edge = Self.width - Self.cardText
      let failed = Self.ink(
        inCard: Self.card(model, try Self.thread("asks", failed: 1, in: model)), y: 10,
        height: Self.m.headerLine, from: 100)
      #expect(Self.near(failed?.upperBound, edge), "\(failed?.upperBound ?? -1)")
      #expect((failed?.lowerBound ?? 0) >= edge - ThreadAccessoryMetrics.mac.glyph - 0.5)

      let count = try Self.ink(of: "2", font: LLAFont.rowAccessory)
      let after = LLAFont.monoAdvance(ThreadAccessoryMetrics.mac.text) - count.upperBound
      let long = String(repeating: "Hub retention ", count: 5)
      for title in ["Hub", long] {
        let running = Self.card(model, try Self.thread("asks", title, running: 2, in: model))
        let marker = Self.ink(
          inCard: running, y: 10, height: Self.m.headerLine, from: title == long ? 200 : 100)
        #expect(Self.near(marker?.upperBound, edge - after), "\(marker?.upperBound ?? -1)")
      }
      await model.disconnect()
    }

    // MARK: Headings

    @Test func aHeadingSitsOnBothMargins() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let group = ListLayout.Group(id: ListFixture.docs, title: "Hub", threads: [thread])
      let rollup = SidebarLayout.Rollup(thread: thread, state: .reply, needsOwner: true)
      func heading(collapsed: Bool, metrics: SidebarMetrics = .mac) -> some View {
        Self.inColumn(
          EnvironmentHeading(
            model: model, group: group, isCollapsed: collapsed, rollup: collapsed ? rollup : nil
          ) {}
          .environment(\.sidebarMetrics, metrics))
      }
      let bearing = try Self.ink(
        of: "Hub", font: LLAFont.sans(SidebarMetrics.mac.headingSize, weight: .medium)
      ).lowerBound
      let edge = Self.width - Self.margin
      for collapsed in [true, false] {
        let ink = Self.ink(heading(collapsed: collapsed))
        #expect(Self.near(ink?.lowerBound, Self.margin + bearing), "\(ink?.lowerBound ?? -1)")
      }
      let mark = Self.ink(heading(collapsed: true), from: 100)
      #expect(Self.near(mark?.upperBound, edge), "\(mark?.upperBound ?? -1)")
      // The mark alone: no time before it.
      #expect(Self.near(mark?.lowerBound, edge - MarkMetrics.mac.disc), "\(mark?.lowerBound ?? -1)")
      var timed = SidebarMetrics.mac
      timed.showsTime = true
      let time = Self.ink(heading(collapsed: true, metrics: timed), from: 100)?.lowerBound
      #expect((time ?? edge) < edge - 2 * MarkMetrics.mac.disc)
      await model.disconnect()
    }

    /// Under the pointer a heading's buttons end where the marks do: the last one's glyph, an
    /// environment's edit or "No folder"'s new thread, on the margin.
    @Test(arguments: ["p-docs", nil])
    func aHeadingsButtonsEndOnTheMargin(_ environmentId: String?) async throws {
      let model = try await ListFixture.model()
      #expect(model.newThreadEntryReason == nil)
      let group = ListLayout.Group(id: "group", title: "Hub", environmentId: environmentId, threads: [])
      let screen = HostedScreen(
        Self.inColumn(EnvironmentHeading(model: model, group: group, isCollapsed: false, rollup: nil) {})
          .frame(height: 60, alignment: .top),
        size: CGSize(width: Self.width, height: 60))
      defer { screen.close() }
      screen.window.appearance = NSAppearance(named: .aqua)
      try await screen.until("the heading") { screen.has("environment-header") }
      screen.move(to: CGPoint(x: 100, y: 14))
      // VoiceOver is not given the buttons, so they are waited for by what is drawn.
      var ink: ClosedRange<CGFloat>?
      try await screen.until("the buttons") {
        ink = SidebarPixels.inkColumns(
          of: screen.window.host, in: CGRect(x: 100, y: 1, width: Self.width - 100, height: 26))
        return ink != nil
      }
      #expect(Self.near(ink?.upperBound, Self.width - Self.margin), "\(ink?.upperBound ?? -1)")
      await model.disconnect()
    }
  }
#endif
