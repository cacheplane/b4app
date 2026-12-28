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
        .frame(width: 400, height: 20, alignment: .leading).background(Color.white)
      return try #require(
        SidebarPixels.inkColumns(of: drawn, in: CGRect(x: 0, y: 0, width: 400, height: 20)))
    }

    private static func ink<V: View>(
      _ view: V, from x: CGFloat = 0, to end: CGFloat = width
    ) -> ClosedRange<CGFloat>? {
      SidebarPixels.inkColumns(
        of: view, in: CGRect(x: x, y: line.minY, width: end - x, height: line.height))
    }

    private static func near(_ value: CGFloat?, _ expected: CGFloat, display: CGFloat = 2) -> Bool {
      SidebarPixels.isNear(value, expected, display: display)
    }

    /// A Retina display's pixels to a point, and another's. The symbols' own margins (`TopRow.toggleInset`
    /// and the like) are measured on the first; on the second they still end within a pixel of the margin.
    private nonisolated static let displays: [CGFloat] = [2, 1]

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
            id: "tasks", priority: 0, symbol: .backgroundTasksAccessory, text: "2", tint: .running,
            spokenLabel: ""),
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

    @MainActor private final class Wall {
      var now: Date
      init(_ now: Date) { self.now = now }
    }

    /// VoiceOver still hears how long ago a thread replied or failed, which no longer has a time drawn beside
    /// it: a row's words and a card's follow the clock with nothing else changed.
    @Test func aSpokenTimeFollowsTheClock() async throws {
      let model = try await ListFixture.model()
      // Moved with nothing announced, as real time is; setting the model's `now` is a change of the model.
      let clock = Wall(model.now())
      model.now = { MainActor.assumeIsolated { clock.now } }
      let replied = try Self.thread("unread", in: model)
      let failed = try Self.thread("failed", in: model)
      let screen = HostedScreen(
        VStack {
          SidebarRow(model: model, thread: replied)
          SidebarCard(model: model, thread: failed, project: nil, content: .turnFailed, edge: .rest)
        }.environment(\.listMinute, 0.05),
        size: CGSize(width: Self.width, height: 200))
      defer { screen.close() }
      func says(_ minutes: Int) -> Bool {
        (screen.label("thread-row") ?? "").contains("Replied \(minutes) min. ago")
          && (screen.label("thread-card") ?? "").contains("Failed \(minutes + 17) min. ago")
      }
      try await screen.until("the first words") { says(3) }
      clock.now += 120
      try await screen.until("the words two minutes on") { says(5) }
      await model.disconnect()
    }

    private final class Tally { var count = 0 }

    /// The words are read again once a tick and no more: a reading must not start the clock anew, whose
    /// first tick would ask for another.
    @Test func aSpokenTimeIsReadOnceATick() async throws {
      let interval: TimeInterval = 0.5
      let reads = Tally()
      let label = SpokenLabel(
        label: {
          reads.count += 1
          return "Replied"
        }, timed: true)
      let start = Date.now
      let screen = HostedScreen(
        Text("Hub").modifier(label).environment(\.listMinute, interval), size: CGSize(width: 100, height: 40))
      defer { screen.close() }
      try await screen.until("the first reading") { reads.count > 0 }
      let first = reads.count
      try await screen.until("four more") { reads.count >= first + 4 }
      // A late tick is dropped, not made up for, so a busy machine only makes fewer. Two more allow for
      // SwiftUI reading once or twice of its own accord; the fault this guards against read 14 a tick.
      let ticks = Int(Date.now.timeIntervalSince(start) / interval)
      #expect(reads.count - first <= ticks + 2, "\(reads.count - first) readings in \(ticks) ticks")
    }

    /// The Mac's rows and cards are drawn by no clock. What they draw is in a `DrawsTime`, with no timeline
    /// around it or beside it, and that has one only where a time is drawn.
    @Test func theMacsRowsAndCardsAreDrawnByNoClock() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("unread", in: model)
      let row = String(reflecting: type(of: SidebarRow(model: model, thread: thread).body))
      let card = String(
        reflecting: type(of: SidebarCard(model: model, thread: thread, project: nil, edge: .rest).body))
      for body in [row, card] {
        #expect(body.contains("DrawsTime") && !body.contains("TimelineView"), "\(body)")
      }

      let (mac, phone, unspoken) = (Tally(), Tally(), Tally())
      func drawn(_ tally: Tally, _ metrics: SidebarMetrics) -> some View {
        DrawsTime {
          tally.count += 1
          return Text("Hub")
        }.environment(\.sidebarMetrics, metrics)
      }
      let untimed = SpokenLabel(
        label: {
          unspoken.count += 1
          return "Hub"
        }, timed: false)
      let screen = HostedScreen(
        VStack {
          drawn(mac, .mac)
          drawn(phone, .phone)
          Text("Hub").modifier(untimed)
        }.environment(\.listMinute, 0.05), size: CGSize(width: 100, height: 100))
      defer { screen.close() }
      try await screen.until("the first drawing") { mac.count > 0 && phone.count > 0 && unspoken.count > 0 }
      let first = (mac.count, unspoken.count)
      let ticked = phone.count + 5
      try await screen.until("five ticks where a time is drawn") { phone.count >= ticked }
      #expect(mac.count == first.0 && unspoken.count == first.1, "\(mac.count), \(unspoken.count)")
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
    @Test(arguments: ["p-docs", nil], displays)
    func aHeadingsButtonsEndOnTheMargin(_ environmentId: String?, _ display: CGFloat) async throws {
      let model = try await ListFixture.model()
      #expect(model.newThreadEntryReason == nil)
      let group = ListLayout.Group(id: "group", title: "Hub", environmentId: environmentId, threads: [])
      let screen = HostedScreen(
        Self.inColumn(EnvironmentHeading(model: model, group: group, isCollapsed: false, rollup: nil) {})
          .frame(height: 60, alignment: .top),
        size: CGSize(width: Self.width, height: 60), scale: display)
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
      #expect(
        Self.near(ink?.upperBound, Self.width - Self.margin, display: display), "\(ink?.upperBound ?? -1)")
      await model.disconnect()
    }

    // MARK: Every width

    /// The narrowest and the widest sidebar (`WindowColumns.leftRange`): the same margins as at 240.
    @Test(arguments: [CGFloat(220), 400])
    func theMarginsHoldAtEveryWidth(_ width: CGFloat) async throws {
      let model = try await ListFixture.model()
      let edge = width - Self.margin
      let row = Self.inColumn(
        SidebarRow(model: model, thread: try Self.thread("unread", in: model)), width: width)
      let bearing = try Self.ink(of: "Hub", font: Self.title).lowerBound
      let ink = Self.ink(row, to: width)
      #expect(Self.near(ink?.lowerBound, Self.margin + bearing), "\(ink?.lowerBound ?? -1)")
      #expect(Self.near(ink?.upperBound, edge), "\(ink?.upperBound ?? -1)")

      let card = Self.inColumn(
        SidebarCard(
          model: model, thread: try Self.thread("asks", in: model), project: nil, content: Self.content,
          edge: .rest), width: width)
      let raised = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .dark)
      let white = SidebarPixels.RGB(red: 255, green: 255, blue: 255)
      for (x, expected) in [
        (Self.margin - 0.5, white), (Self.margin + 0.75, raised), (edge - 0.75, raised), (edge + 0.5, white),
      ] {
        #expect(
          SidebarPixels.rgb(of: card, at: CGPoint(x: x, y: 30), scheme: .dark) == expected, "card \(x)")
      }

      let screen = try await HostedScreen.sidebar(model, width: width)
      defer { screen.close() }
      try Self.expectBox(
        from: "new-thread-toolbar", to: "view-options", of: screen, width: width, "the buttons")
      try Self.expectBox(
        from: "sidebar-tile-needYou", to: "sidebar-tile-finished", of: screen, width: width, "the tiles")
      await model.disconnect()
    }

    /// The fill of the box `first` starts on the left margin, and that of the one `last` ends on the right.
    private static func expectBox(
      from first: String, to last: String, of screen: HostedScreen, width: CGFloat, _ what: String
    ) throws {
      let y = try screen.place(first).midY
      #expect(abs(try screen.place(last).midY - y) <= 0.5)
      let points = [margin - 0.5, margin + 0.5, width - margin - 0.5, width - margin + 0.5].map {
        CGPoint(x: $0, y: y)
      }
      let drawn = SidebarPixels.rgb(of: screen.window.host, at: points)
      #expect(drawn[0] == drawn[3] && drawn[1] == drawn[2] && drawn[0] != drawn[1], "\(what): \(drawn)")
    }

    /// The three labels are whole at every width, at one size: the largest of the metrics' that all fit at.
    @Test(arguments: [CGFloat(220), 230, 240, 400], displays)
    func theTilesLabelsAreWhole(_ width: CGFloat, _ display: CGFloat) async throws {
      let model = try await ListFixture.model()
      let screen = try await HostedScreen.sidebar(model, width: width, scale: display)
      defer { screen.close() }
      let drawn = try SidebarFilter.allCases.map { filter in
        let tile = try screen.place("sidebar-tile-\(filter.rawValue)")
        let ink = try #require(
          SidebarPixels.inkColumns(
            of: screen.window.host,
            in: CGRect(x: tile.minX + 1, y: tile.maxY - 20, width: tile.width - 2, height: 12)))
        // Inside the tile's padding, or a text cut at its edge.
        #expect(ink.lowerBound >= tile.minX + 10 && ink.upperBound <= tile.maxX - 10, "\(filter) \(ink)")
        return ink.upperBound - ink.lowerBound
      }
      let fonts: [(size: CGFloat, font: Font)] =
        [(SidebarMetrics.mac.tileLabel, LLAFont.sans(SidebarMetrics.mac.tileLabel))]
        + SidebarMetrics.mac.tileLabelNarrow.map { ($0, LLAFont.sans(fixed: $0)) }
      let sizes = try fonts.filter { _, font in
        try zip(SidebarFilter.allCases, drawn).allSatisfy { filter, drawn in
          let whole = try Self.ink(of: filter.title, font: font)
          return Self.near(drawn, whole.upperBound - whole.lowerBound, display: display)
        }
      }.map(\.size)
      #expect(sizes == [width >= 240 ? 10.5 : width >= 230 ? 10 : 9.5], "\(sizes): \(drawn)")
      await model.disconnect()
    }

    // MARK: Notices and the footer

    @Test(arguments: [CGFloat(220), 240, 400])
    func aNoticesBoxSitsOnBothMargins(_ width: CGFloat) async throws {
      let model = try await ListFixture.model()
      model.accountNotice = "That session was left open there."
      let screen = try await HostedScreen.sidebar(model, width: width)
      defer { screen.close() }
      try await screen.until("the notice") { screen.has("account-notice") }
      try Self.expectBox(
        from: "account-notice", to: "account-notice", of: screen, width: width, "the notice")
      // It stands clear of the buttons under it.
      let notice = try screen.place("account-notice")
      let button = try screen.place("new-thread-toolbar")
      #expect(button.minY == notice.maxY + 8)
      await model.disconnect()
    }

    @Test func aHostNoticesBoxSitsOnBothMargins() throws {
      let notice = HostNotice(
        message: HostNoticeMessage(kind: .leftHub, text: "Left"), box: SidebarMetrics.mac.notice
      ).frame(width: Self.width).background(Color.white)
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .dark)
      let white = SidebarPixels.RGB(red: 255, green: 255, blue: 255)
      for (x, expected) in [(11.5, white), (12.5, fill), (227.5, fill), (228.5, white)] {
        #expect(SidebarPixels.rgb(of: notice, at: CGPoint(x: x, y: 16), scheme: .dark) == expected, "\(x)")
      }
    }

    @Test(arguments: [CGFloat(220), 240, 400], displays)
    func theFooterSitsOnBothMargins(_ width: CGFloat, _ display: CGFloat) async throws {
      func near(_ value: CGFloat?, _ expected: CGFloat) -> Bool {
        Self.near(value, expected, display: display)
      }
      let model = try await ListFixture.model()
      model.logOutFailure = "Hub"
      let screen = try await HostedScreen.sidebar(model, width: width, scale: display)
      defer { screen.close() }
      try await screen.until("the notice") { screen.has("logout-failure") }
      // The avatar's disc, then the chevrons; short of the column's own edges.
      func ink(_ id: String) throws -> ClosedRange<CGFloat>? {
        let line = try screen.place(id)
        return SidebarPixels.inkColumns(
          of: screen.window.host,
          in: CGRect(x: 7, y: line.midY - 5, width: width - 14, height: 10))
      }
      let profile = try ink("profile-button")
      #expect(near(profile?.lowerBound, Self.margin), "\(profile?.lowerBound ?? -1)")
      #expect(near(profile?.upperBound, width - Self.margin), "\(profile?.upperBound ?? -1)")
      let text = try screen.place("logout-failure")
      let notice = SidebarPixels.inkColumns(
        of: screen.window.host, in: CGRect(x: 7, y: text.maxY - 13, width: width - 14, height: 12))
      let bearing = try Self.ink(of: "Hub", font: LLAFont.caption).lowerBound
      #expect(near(notice?.lowerBound, Self.margin + bearing), "\(notice?.lowerBound ?? -1)")
      #expect(near(notice?.upperBound, width - Self.margin), "\(notice?.upperBound ?? -1)")
      await model.disconnect()
    }

    // MARK: Top rows

    /// The window's columns, `middle` wide between the sides that show.
    private static func shell(
      _ model: WorkspaceModel, middle: CGFloat, left: Bool, right: Bool, fullScreen: Bool = false,
      display: CGFloat = 2
    ) async throws -> HostedScreen {
      SidebarState(isOpen: left).save(to: model.preferences)
      InspectorState(isOpen: right).save(to: model.preferences)
      let width = middle + (left ? 240 : 0) + (right ? 300 : 0)
      let screen = HostedScreen(
        MacShell(model: model).environment(SidebarPeek()).environment(\.windowIsFullScreen, fullScreen),
        size: CGSize(width: width, height: 600), scale: display)
      screen.window.appearance = NSAppearance(named: .aqua)
      try await screen.until("the columns") {
        screen.has("sidebar-column") == left && screen.has("inspector-panel") == right
          && screen.frame("thread-column")?.width == middle && screen.has("command-center")
      }
      return screen
    }

    /// The ink of the button `id` in a top row, across its 28 pt square, a badge's dot included.
    private static func glyph(_ id: String, in screen: HostedScreen) throws -> ClosedRange<CGFloat>? {
      let frame = try screen.place(id)
      #expect(frame.height == 28 && frame.width >= 28, "\(id) \(frame)")
      return SidebarPixels.inkColumns(
        of: screen.window.host, in: CGRect(x: frame.minX, y: 13, width: frame.width, height: 26))
    }

    @Test(arguments: [false, true], displays)
    func theSidebarTogglesGlyphEndsOnTheMargin(_ fullScreen: Bool, _ display: CGFloat) async throws {
      let model = try await ListFixture.model()
      let shown = try await Self.shell(
        model, middle: 900, left: true, right: false, fullScreen: fullScreen, display: display)
      defer { shown.close() }
      let ink = try Self.glyph("sidebar-toggle", in: shown)
      #expect(Self.near(ink?.upperBound, 240 - Self.margin, display: display), "\(ink?.upperBound ?? -1)")
      for id in ["asks", "failed"] { model.dismissCard(try #require(model.threads.first { $0.id == id })) }
      // Hidden, and with no thread to count, it starts the middle's row: on the margin with no traffic lights, and past them with.
      let hidden = try await Self.shell(
        model, middle: 900, left: false, right: false, fullScreen: fullScreen, display: display)
      defer { hidden.close() }
      if fullScreen {
        let start = try Self.glyph("sidebar-toggle", in: hidden)?.lowerBound
        #expect(Self.near(start, Self.margin, display: display), "\(start ?? -1)")
      } else {
        #expect(try hidden.place("sidebar-toggle").minX == TopRow.lights)
      }
      await model.disconnect()
    }

    /// Open and closed, and under each badge: the plain glyph, a failure's dot, which hangs off the glyph,
    /// and a count. What reaches furthest right ends on the margin.
    @Test(arguments: [(0, 0), (0, 1), (2, 0)], displays)
    func whatThePanelsToggleDrawsEndsOnTheMargin(_ badge: (Int, Int), _ display: CGFloat) async throws {
      let (running, failed) = badge
      let model = try await ListFixture.model()
      model.threads = [try Self.thread("busy", running: running, failed: failed, in: model)]
      model.selectedThreadId = "busy"
      for open in [true, false] {
        let screen = try await Self.shell(
          model, middle: 700, left: false, right: open, display: display)
        defer { screen.close() }
        // A count's box ends there, as the task marker's does in a row.
        let count = try Self.ink(of: "2", font: LLAFont.badgeCount).upperBound
        let after = running > 0 ? LLAFont.monoAdvance(11) - count : 0
        let edge = screen.window.host.bounds.width - Self.margin - after
        let ink = try Self.glyph("inspector-toggle", in: screen)
        #expect(
          Self.near(ink?.upperBound, edge, display: display),
          "open \(open): \(ink?.upperBound ?? -1) of \(edge)")
      }
      await model.disconnect()
    }

    /// A model with a thread open whose finished turn draws an activity line, from one edge of the
    /// transcript's words to the other; `then` is a turn after it.
    private static func modelWithAnOpenThread(then turn: Turn? = nil) async throws -> WorkspaceModel {
      let transport = ScriptedTransport()
      let model = try await ListFixture.model(transport)
      let thread = try #require(model.threads.first { $0.id == "quiet" })
      func item(
        _ id: String, _ role: DisplayItemRole, _ type: String, _ payload: [String: JSONValue], _ sequence: Int
      ) -> DisplayItem {
        DisplayItem(
          id: id, threadId: "quiet", turnId: "t5", nativeItemId: id, role: role, type: type,
          payload: .object(payload.merging(["status": .string("completed")]) { old, _ in old }),
          sequence: sequence, provenance: .live)
      }
      transport.setRead(
        ThreadRead.Result(
          thread: thread,
          turns: [
            Turn(id: "t5", threadId: "quiet", operationId: "op", status: .terminal, outcome: .completed)
          ] + (turn.map { [$0] } ?? []),
          items: [
            item("u1", .user, "userMessage", ["text": .string("Run it")], 1),
            item("c1", .tool, "commandExecution", ["command": .string("true")], 2),
            item("a1", .assistant, "agentMessage", ["text": .string("Done")], 3),
          ], requests: []))
      await model.openThread(id: "quiet")
      return model
    }

    /// With no button beside it the search has the transcript's edges, 24 pt in until the words are as wide
    /// as they get.
    @Test(arguments: displays) func theSearchSitsOnTheTranscriptsEdges(_ display: CGFloat) async throws {
      let model = try await Self.modelWithAnOpenThread()
      for (middle, margin) in [(CGFloat(660), CGFloat(24)), (720, 24), (760, 44), (1000, 164)] {
        let screen = try await Self.shell(model, middle: middle, left: true, right: true, display: display)
        defer { screen.close() }
        try await screen.until("the transcript") { screen.has("activity-line") }
        let column = try screen.place("thread-column").minX
        let words = try screen.place("activity-line").offsetBy(dx: -column, dy: 0)
        let search = try screen.place("command-center").offsetBy(dx: -column, dy: 0)
        #expect(words.minX == margin && words.maxX == middle - margin, "\(middle): \(words)")
        #expect(search.minX == words.minX && search.maxX == words.maxX, "\(middle): \(search), \(words)")
      }
      await model.disconnect()
    }

    /// The search's prompt is whole: the long one where it fits, else the short one. ⌘K is always there.
    @Test(arguments: displays) func theSearchsPromptIsWhole(_ display: CGFloat) async throws {
      let model = try await ListFixture.model()
      // The window at its narrowest with the right side open: the middle at its floor, and the hidden
      // sidebar's toggle beside the search.
      for (middle, left, prompt) in [
        (WindowColumns.middleFloor, false, PaletteModel.shortFindPrompt),
        (1000, true, PaletteModel.findPrompt),
      ] {
        let screen = try await Self.shell(model, middle: middle, left: left, right: true, display: display)
        defer { screen.close() }
        let search = try screen.place("command-center")
        let keys = try Self.keys(in: screen, search)
        // After the glyph and its gap, up to the key.
        let start = search.minX + 38
        let ink = SidebarPixels.inkColumns(
          of: screen.window.host, in: CGRect(x: start, y: 13, width: keys - start - 1, height: 26))
        let whole = try Self.ink(of: prompt, font: LLAFont.body)
        let width = ink.map { $0.upperBound - $0.lowerBound }
        #expect(
          Self.near(width, whole.upperBound - whole.lowerBound, display: display),
          "\(middle): \(width ?? -1), \(whole)")
        #expect(screen.label("command-center") == "Search or run a command")
      }
      await model.disconnect()
    }

    /// Where the key's caps start in the search at `frame`: as far from its end as `KeyCaps` is wide.
    private static func keys(in screen: HostedScreen, _ frame: CGRect) throws -> CGFloat {
      let caps = NSHostingView(
        rootView: KeyCaps(label: CommandCatalog.definition(.find).shortcutLabel ?? "").fixedSize()
      ).fittingSize.width
      let start = frame.maxX - LLA.Space.l - caps
      let ink = SidebarPixels.inkColumns(
        of: screen.window.host, in: CGRect(x: start, y: 16, width: caps, height: 20))
      #expect(ink != nil, "no key")
      return start
    }

    /// A model with a thread open whose background tasks can be stopped.
    private static func modelWithTasks(running: Int, failed: Int) async throws -> WorkspaceModel {
      let transport = ScriptedTransport()
      var thread = ListFixture.thread(
        "tasks", "Start the dev server", environment: ListFixture.b4app, turn: "t20", status: .terminal,
        outcome: .completed, read: "t20", at: 59)
      thread.activity?.runningTasks = running
      thread.activity?.failedTasks = failed
      let model = try await ListFixture.model(transport, extra: [thread])
      let tasks = (0..<running).map { BackgroundTaskFixture.task("r\($0)", thread: "tasks") }
      transport.setRead(
        ThreadRead.Result(thread: thread, turns: [], items: [], requests: [], backgroundTasks: tasks))
      await model.openThread(id: "tasks")
      return model
    }

    /// The right column's heading is whole at every width it can have: its title and its count, and at the
    /// narrowest, beside Stop all and a failure's dot, the number alone.
    @Test(arguments: [(CGFloat(260), 3, 1), (260, 12, 1), (260, 12, 0), (420, 3, 1)], displays)
    func thePanelsHeadingIsWhole(_ row: (CGFloat, Int, Int), _ display: CGFloat) async throws {
      let (width, running, failed) = row
      let model = try await Self.modelWithTasks(running: running, failed: failed)
      let screen = HostedScreen(
        InspectorTopRow(model: model, paneId: "tasks") {}.frame(width: width),
        size: CGSize(width: width, height: TopRow.height), scale: display)
      screen.window.appearance = NSAppearance(named: .aqua)
      defer { screen.close() }
      try await screen.until("the row") {
        screen.has("background-stop-all") && screen.has("inspector-header")
      }
      let stop = try screen.place("background-stop-all").minX
      let ink = SidebarPixels.inkColumns(
        of: screen.window.host, in: CGRect(x: 8, y: 13, width: stop - 10, height: 26))
      let words = width == 260 ? "Background \u{00B7} \(running)" : "Background \u{00B7} \(running) running"
      let whole = try Self.ink(of: words, font: LLAFont.smallStrong)
      #expect(
        Self.near(ink?.upperBound, Self.margin + whole.upperBound, display: display),
        "\(ink?.upperBound ?? -1), \(whole)")
      // Spoken whole at any width.
      #expect(screen.label("inspector-header") == "Background \u{00B7} \(running) running")
      await model.disconnect()
    }

    /// The thread's title starts, and the state at the end of its line ends, where the transcript's words do.
    @Test(arguments: displays)
    func theThreadsHeaderSitsOnTheTranscriptsEdges(_ display: CGFloat) async throws {
      let model = try await Self.modelWithAnOpenThread(
        then: Turn(id: "t6", threadId: "quiet", operationId: "op-2", status: .waitingForUser))
      for (middle, margin) in [(CGFloat(480), CGFloat(24)), (720, 24), (724, 26), (760, 44), (1000, 164)] {
        let screen = try await Self.shell(model, middle: middle, left: true, right: true, display: display)
        defer { screen.close() }
        try await screen.until("the transcript") { screen.has("activity-line") && screen.has("turn-status") }
        let column = try screen.place("thread-column").minX
        let words = try screen.place("activity-line").offsetBy(dx: -column, dy: 0)
        #expect(words.minX == margin && words.maxX == middle - margin, "\(middle): \(words)")
        let title = try screen.place("thread-title").offsetBy(dx: -column, dy: 0)
        let badge = try screen.place("turn-status").offsetBy(dx: -column, dy: 0)
        #expect(title.minX == words.minX, "\(middle): \(title), \(words)")
        #expect(badge.maxX == words.maxX, "\(middle): \(badge), \(words)")
        let actions = try screen.place("thread-actions").offsetBy(dx: -column, dy: 0)
        #expect(
          actions.minX == title.maxX + LLA.Space.s && actions.maxX < badge.minX, "\(middle): \(actions)")
      }
      await model.disconnect()
    }

    /// A title too long for its line is cut so that the thread's actions end where the transcript's words do.
    @Test(arguments: displays)
    func aLongTitlesActionsEndOnTheTranscriptsEdge(_ display: CGFloat) async throws {
      let model = try await Self.modelWithAnOpenThread()
      let index = try #require(model.threads.firstIndex { $0.id == "quiet" })
      model.threads[index].title = String(repeating: "A long title ", count: 20)
      for middle in [CGFloat(480), 724, 1000] {
        let screen = try await Self.shell(model, middle: middle, left: true, right: true, display: display)
        defer { screen.close() }
        try await screen.until("the transcript") {
          screen.has("activity-line") && screen.has("thread-actions")
        }
        let words = try screen.place("activity-line")
        let actions = try screen.place("thread-actions")
        let end = "\(middle): \(actions), \(words)"
        #expect(actions.maxX <= words.maxX && actions.maxX > words.maxX - 2 * LLA.Space.m, "\(end)")
      }
      await model.disconnect()
    }

    @Test func theSearchStaysCentredBesideTheHiddenSidebarsToggle() async throws {
      let model = try await ListFixture.model()
      let screen = try await Self.shell(model, middle: 900, left: false, right: true)
      defer { screen.close() }
      let search = try screen.place("command-center")
      let toggle = try screen.place("sidebar-toggle")
      #expect(search.midX == 450 && search.minX >= toggle.maxX, "\(search), \(toggle)")
      await model.disconnect()
    }
  }
#endif
