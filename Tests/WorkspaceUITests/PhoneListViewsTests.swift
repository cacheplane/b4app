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

    /// The width a card `width` pt wide leaves its text: inside its sides, its padding and the mark's
    /// column.
    private static func textWidth(_ width: CGFloat) -> CGFloat { width - 2 * 16 - 2 * 12 - 23 }

    private static let allow = CardButton.allowOnce(requestId: "r1")
    private static let deny = CardButton.deny(requestId: "r1")

    private static func command(
      _ command: String = "npm test", columns: Int = CardContent.phoneChipColumns
    ) -> CardContent {
      CardContent(
        ask: "Run the tests?", chip: command, columns: columns, directory: "/Users/dev/app",
        buttons: [allow, deny], requestId: "r1")
    }

    private static func question(_ labels: [String]) -> CardContent {
      CardContent(
        ask: "Pick one", askWhole: true,
        buttons: labels.map { .choice(requestId: "r1", questionId: "q", label: $0) }, requestId: "r1")
    }

    private static func card(
      _ model: WorkspaceModel, _ thread: ConversationThread, _ content: CardContent, held: Bool = false
    ) -> SidebarCard {
      SidebarCard(
        model: model, thread: thread, project: nil, content: content, edge: .rest, answersHeld: held)
    }

    /// Gives the model a routing identity for `r1`, as a brief's read does, so its answers are live.
    private static func route(_ thread: ConversationThread, in model: WorkspaceModel) {
      let pending = RuntimeRequest(
        id: "r1", nativeRequestId: "n-r1", threadId: thread.id, adapterGeneration: 1, kind: .commandApproval,
        state: .pending, payload: ["answerable": true], createdAt: ListFixture.stamp(50),
        updatedAt: ListFixture.stamp(50))
      model.recordRequestTargets(of: thread.id, from: [pending])
    }

    /// The buttons alone, as a card draws them, one with its progress.
    private static func buttons(_ buttons: [CardButton], pressed: CardButton? = nil) -> CardButtons {
      CardButtons(
        buttons: buttons.map { DrawnButton(button: $0, disabled: false, progress: $0 == pressed) },
        gap: phone.buttonGap, press: { _ in })
    }

    /// The card's header line, under its padding, and a row's whole height.
    private static let headerY: ClosedRange<CGFloat> = 12...34
    private static let rowY: ClosedRange<CGFloat> = 0...44
    /// The mark's, the title's and the time's parts of a line.
    private static let markX: ClosedRange<CGFloat> = 20...46
    private static let titleX: ClosedRange<CGFloat> = 46...300
    private static let timeX: ClosedRange<CGFloat> = 310...370

    // MARK: Under a thread

    /// What a view does as the thread's pager moves the selection twice: how often it reads the time again,
    /// and how many of the two moves asked its window for a drawing at once, which is all a covered row that
    /// follows the selection shows, since its line is not drawn again with it.
    private struct Following: Equatable {
      var reads = 0
      var asked = 0
    }

    private static func following<V: View>(
      of view: V, _ id: String, in model: WorkspaceModel, presence: ListPresence
    ) async throws -> Following {
      let fixed = model.now()
      let counted = Counter()
      model.now = {
        counted.reads.withLock { $0 += 1 }
        return fixed
      }
      defer { model.now = { fixed } }
      let screen = HostedScreen(
        onPhone(
          view.environment(\.listPresence, presence)
            // Many of a covered list's minutes pass in here, as one can on a slow machine: none may count.
            .environment(\.listMinute, presence.covered ? 0.01 : 60)),
        size: CGSize(width: 390, height: 300))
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
      let host = screen.window.host
      var asked = 0
      for thread in ["busy", "copy"] {
        try await screen.until("nothing left to draw") { !host.needsLayout }
        // Nothing else runs between the move and the question, so what is asked for is the move's own.
        model.selectedThreadId = thread
        if host.needsLayout { asked += 1 }
        try await settle()
      }
      model.selectedThreadId = nil
      return Following(reads: counted.reads.withLock { $0 } - before, asked: asked)
    }

    /// The pager's frames depend on it: a thread covering the list moves the selection, and no card or
    /// row under it is drawn again. An app that is only not in front still shows its list.
    @Test(arguments: ["thread-card", "thread-row"]) func aCoveredListDoesNotFollowTheSelection(
      _ id: String
    ) async throws {
      // Each on a model of its own: a card or row of a closed window can outlive it, and would be counted.
      func following(_ presence: ListPresence) async throws -> Following {
        let model = try await ListFixture.model()
        let count: Following
        if id == "thread-card" {
          let card = SidebarCard(
            model: model, thread: try Self.thread("asks", in: model), project: nil,
            content: .fallback(reason: "Waiting"))
          count = try await Self.following(of: card, id, in: model, presence: presence)
        } else {
          let row = SidebarRow(model: model, thread: try Self.thread("quiet", in: model))
          count = try await Self.following(of: row, id, in: model, presence: presence)
        }
        await model.disconnect()
        return count
      }
      for shown in [ListPresence(), ListPresence(active: false)] {
        let follows = try await following(shown)
        #expect(follows.reads > 0)
        #expect(follows.asked == 2)
      }
      #expect(try await following(CoveredCard.covered) == Following())
    }

    /// The times are read again each minute while the list shows, the app in front or not, never under a
    /// thread, and again once the list is back.
    @Test(arguments: ["thread-card", "thread-row", "environment-header"])
    func aCoveredListsTimesWaitForItsReturn(_ id: String) async throws {
      let model = try await ListFixture.model()
      let counted = Self.countsReads(of: model)
      let shown = CoveredCard()
      shown.minute = 0.01
      let screen = HostedScreen(
        Self.onPhone(try Self.timed(id, in: model, shown: shown)), size: CGSize(width: 390, height: 300))
      defer { screen.close() }
      func ticks(_ what: String) async throws {
        let first = counted.count
        try await screen.until(what) { counted.count >= first + 5 }
      }
      try await screen.until("the view") { screen.has(id) }
      try await ticks("minutes with the list in front")
      shown.presence = ListPresence(active: false)
      try await ticks("minutes with the app away")

      shown.presence = CoveredCard.covered
      try await Self.settle(screen)
      let covered = counted.count
      let start = ContinuousClock.now
      try await screen.until("thirty minutes") { .now - start > .milliseconds(300) }
      #expect(counted.count == covered)

      shown.presence = ListPresence(since: Date())
      try await ticks("minutes with the list back")
      await model.disconnect()
    }

    /// The system tells every view in a window again what it already knew: its screen, the power state, the
    /// accessibility settings. None of it changes what a covered list draws, so none may draw it again, nor
    /// may the shell around it being drawn again (`inTheShell`).
    @Test(arguments: ["thread-card", "thread-row", "environment-header"], [true, false])
    func aCoveredListIgnoresNewsThatChangesNothing(_ id: String, inTheShell: Bool) async throws {
      let model = try await ListFixture.model()
      let counted = Self.countsReads(of: model)
      let shown = CoveredCard()
      shown.presence = CoveredCard.covered
      let told = Counter()
      let turns = ShellProbe<AnyView>.Turns()
      let part = try Self.timed(id, in: model, shown: shown)
      let list = VStack {
        part
        NewsProbe(told: told)
      }
      let screen = HostedScreen(
        Self.onPhone(inTheShell ? AnyView(ShellProbe(turns: turns) { AnyView(list) }) : AnyView(list)),
        size: CGSize(width: 390, height: 300))
      defer { screen.close() }
      try await screen.until("the view") { screen.has(id) }
      try await Self.settle(screen)
      let covered = counted.count
      for _ in 0..<3 {
        let before = told.count
        NotificationCenter.default.post(
          name: NSWindow.didChangeScreenNotification, object: screen.window.window)
        try await screen.until("the news") { told.count > before }
        try await Self.settle(screen)
      }
      #expect(counted.count == covered)
      if inTheShell {
        let drawn = turns.drawn.count
        turns.count += 1
        try await screen.until("the shell drawn again") { turns.drawn.count > drawn }
        try await Self.settle(screen)
        #expect(counted.count == covered)
      }
      await model.disconnect()
    }

    /// A row or a card that is opened moves the iPhone to the thread's column.
    @Test func showDetailMovesToTheDetailColumn() {
      var column = NavigationSplitViewColumn.sidebar
      ShowDetail(column: Binding(get: { column }, set: { column = $0 }))()
      #expect(column == .detail)
    }

    /// The list's return reads the times at once: the next minute is an hour away here.
    @Test(arguments: ["thread-card", "thread-row", "environment-header"])
    func aReturningListReadsItsTimesAtOnce(_ id: String) async throws {
      let model = try await ListFixture.model()
      let counted = Self.countsReads(of: model)
      let shown = CoveredCard()
      shown.minute = 3600
      shown.presence = CoveredCard.covered
      let screen = HostedScreen(
        Self.onPhone(try Self.timed(id, in: model, shown: shown)), size: CGSize(width: 390, height: 300))
      defer { screen.close() }
      try await screen.until("the view") { screen.has(id) }
      try await Self.settle(screen)
      let covered = counted.count
      shown.presence = ListPresence(since: Date())
      try await screen.until("the time") { counted.count > covered }
      await model.disconnect()
    }

    /// Covering a list and coming back keeps what it draws: the same views, with their state.
    @Test func whatDrawsATimeStaysTheSameViewUnderAThread() async throws {
      let shown = CoveredCard()
      let appeared = Counter()
      let drawn = Counter()
      let screen = HostedScreen(
        Self.onPhone(
          ListProbe(shown: shown) {
            DrawsTime {
              drawn.add()
              return Text("4m").onAppear { appeared.add() }
            }
          }), size: CGSize(width: 390, height: 44))
      defer { screen.close() }
      try await screen.until("the time") { appeared.count == 1 }
      for presence in [CoveredCard.covered, ListPresence(since: Date())] {
        let before = drawn.count
        shown.presence = presence
        try await screen.until("another drawing") { drawn.count > before }
        try await Self.settle(screen)
      }
      #expect(appeared.count == 1)
    }

    private static func countsReads(of model: WorkspaceModel) -> Counter {
      let fixed = model.now()
      let counted = Counter()
      model.now = {
        counted.add()
        return fixed
      }
      return counted
    }

    /// The part of the list `id` names, one that draws a time, in the list `shown` describes.
    private static func timed(
      _ id: String, in model: WorkspaceModel, shown: CoveredCard
    ) throws -> some View {
      let asks = try thread("asks", in: model)
      return ListProbe(shown: shown) {
        switch id {
        case "thread-card":
          SidebarCard(model: model, thread: asks, project: nil, content: .fallback(reason: "Waiting"))
        case "thread-row": SidebarRow(model: model, thread: asks)
        default:
          EnvironmentHeading(
            model: model,
            group: ListLayout.Group(id: "p", title: "Docs", environmentId: "p", threads: [asks]),
            isCollapsed: true, rollup: SidebarLayout.Rollup(thread: asks, state: .reply, needsOwner: true)
          ) {}
        }
      }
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
      shown.presence = CoveredCard.covered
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

    /// A covered card draws its buttons from what it last drew too: an answer going out, or the model
    /// becoming busy, changes nothing on it until the list returns.
    @Test func aCoveredCardsButtonsKeepTheirLook() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("asks", in: model)
      Self.route(thread, in: model)
      let shown = CoveredCard()
      shown.content = Self.command()
      let window = SnapshotWindow(
        rootView: Self.onPhone(CoveredProbe(model: model, thread: thread, shown: shown, edge: .rest)),
        untitled: true, size: CGSize(width: 390, height: 260))
      defer { window.close() }
      func drawn() throws -> Data {
        for _ in 0..<20 {
          RunLoop.main.run(until: Date().addingTimeInterval(0.01))
          window.host.layoutSubtreeIfNeeded()
        }
        window.window.displayIfNeeded()
        let rep = try #require(window.host.bitmapImageRepForCachingDisplay(in: window.host.bounds))
        window.host.cacheDisplay(in: window.host.bounds, to: rep)
        return try #require(rep.tiffRepresentation)
      }
      let live = try drawn()
      #expect(try drawn() == live)
      shown.presence = CoveredCard.covered
      #expect(try drawn() == live)
      model.answerStates["r1"] = .waiting
      #expect(!model.canRespond(requestId: "r1"))
      #expect(try drawn() == live)
      shown.presence = ListPresence(since: Date())
      #expect(try drawn() != live)
      await model.disconnect()
    }

    /// A card first drawn under a thread has asked the model nothing, so its answers are disabled.
    @Test func aCardFirstDrawnUnderAThreadAnswersNothing() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("asks", in: model)
      Self.route(thread, in: model)
      let shown = CoveredCard()
      shown.content = Self.command()
      shown.presence = CoveredCard.covered
      let screen = HostedScreen(
        Self.onPhone(CoveredProbe(model: model, thread: thread, shown: shown)),
        size: CGSize(width: 390, height: 184))
      defer { screen.close() }
      try await screen.until("the card") { screen.has("thread-card") }
      // Allow once's middle, then the same once the list is back.
      let button = CGPoint(x: 100, y: 184 - 12 - 22)
      screen.click(at: button)
      try await Self.settle(screen)
      #expect(model.answerStates["r1"] == nil && model.selectedThreadId == nil)
      shown.presence = ListPresence(since: Date())
      try await Self.settle(screen)
      screen.click(at: button)
      try await screen.until("the answer") { model.answerStates["r1"] != nil }
      await model.disconnect()
    }

    private static func settle(_ screen: HostedScreen) async throws {
      var turns = 0
      try await screen.until("a few passes") {
        turns += 1
        return turns > 40
      }
    }

    // MARK: Heights

    /// Its spinner stays first, and the strip ends where the row's content does. At the accessibility sizes
    /// the title keeps the room.
    @Test func aPhoneRowsPlanFollowsItsTitle() async throws {
      let model = try await ListFixture.model()
      var thread = try Self.thread("busy", in: model)
      func alpha(_ from: CGFloat, _ to: CGFloat, _ size: DynamicTypeSize = .large) -> CGFloat {
        let row = SidebarRow(model: model, thread: thread).environment(\.sidebarMetrics, .phone)
          .environment(\.dynamicTypeSize, size).frame(width: 390)
        return SidebarPixels.maxAlpha(of: row, in: CGRect(x: from, y: 20.5, width: to - from, height: 3))
      }
      #expect(alpha(322, 362) == 0)
      thread.activity?.planProgress = .init(done: 3, total: 5)
      #expect(alpha(28, 42) > 0.2, "the spinner")
      #expect(alpha(322.5, 324) > 0.2 && alpha(360, 361.5) > 0.2)
      #expect(alpha(314, 321.5) == 0 && alpha(362.5, 389) == 0)
      #expect(alpha(322, 362, .accessibility2) == 0)
      #expect(Self.height(SidebarRow(model: model, thread: thread)) == 44)
      await model.disconnect()
    }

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

    /// The chip, 8 pt under the ask, is a line of 18 in 6 above and below; the directory is a line of
    /// 16, 4 under it.
    @Test func aPhoneCardWithACommandAddsUp() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("asks", in: model)
      let sum: CGFloat = 126 + (8 + 18 + 12) + (4 + 16)
      #expect(sum == 184)
      #expect(Self.height(Self.card(model, thread, Self.command())) == sum)
      var more = Self.command()
      more.more = 2
      #expect(Self.height(Self.card(model, thread, more)) == sum + 3 + 16)
      let two = Self.command("swift test --filter PhoneListViewsTests")
      #expect(two.chipLines?.count == 2)
      #expect(Self.height(Self.card(model, thread, two)) == sum + 18)
      await model.disconnect()
    }

    /// While an answer from the phone is on its way its words stand under the buttons, where a refusal
    /// does, and are spoken. The Mac's own answer has no such wait, so its card stays as tall.
    @Test func theWaitingLineIsDrawnOnThePhoneOnly() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("asks", in: model)
      Self.route(thread, in: model)
      let card = Self.card(model, thread, Self.command())
      func onMac() -> CGFloat {
        Self.fitted(card.environment(\.sidebarMetrics, .mac).frame(width: 240)).height
      }
      func spoken() -> String {
        SidebarCard.accessibilityLabel(model: model, thread: thread, content: Self.command())
      }
      let mac = onMac()
      let phone = Self.height(card)
      model.answerStates["r1"] = .waiting
      #expect(onMac() == mac)
      #expect(!spoken().contains("Waiting for your Mac"))
      model.accountSource = .host
      #expect(Self.height(card) == phone + 8 + 16)
      #expect(spoken().hasSuffix(", Waiting for your Mac\u{2026}"))
      model.answerStates["r1"] = .failed("The agent is not running.")
      #expect(Self.height(card) == phone + 8 + 16)
      #expect(spoken().hasSuffix(", The agent is not running."))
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

    /// The time ends where the card's padding begins, and hiding stays an action.
    @Test func aPhoneCardHasNoHideButton() async throws {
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

    // MARK: Answers

    /// A line as wide as the chip's columns allow, of the widest characters, is drawn whole on its one
    /// line in the narrowest card and the widest.
    @Test(arguments: [240, 320, 375, 390, 430] as [CGFloat])
    func aFullPhoneChipLineFitsItsCard(width: CGFloat) {
      let columns = Self.phone.chipColumns(rowWidth: width, scale: 1)
      for character in ["W", "@"] {
        let line = String(repeating: character, count: columns)
        #expect(CardContent.chipWrap(line, columns: columns) == [line])
        let chip = SidebarCard.chip(line, lines: [line]).environment(\.sidebarMetrics, .phone)
        let whole = Self.fitted(chip.fixedSize())
        let inCard = Self.fitted(chip.frame(maxWidth: Self.textWidth(width), alignment: .leading))
        #expect(whole.width <= Self.textWidth(width), "\(character): \(whole.width)")
        #expect(whole.height == 18 + 2 * 6 && inCard.height == whole.height, "\(character)")
      }
    }

    @Test func twoButtonsShareAPhoneCardsWidth() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("asks", in: model)
      Self.route(thread, in: model)
      let card = Self.card(model, thread, Self.command())
      let middle: CGFloat = 184 - 12 - 22
      func at(_ x: CGFloat, _ y: CGFloat) -> SidebarPixels.RGB? {
        SidebarPixels.rgb(of: Self.onPhone(card), at: CGPoint(x: x, y: y), scheme: .light)
      }
      let bg = SidebarPixels.RGB(LLA.Palette.bg, .light)
      let ink = SidebarPixels.RGB(LLA.Palette.ink, .light)
      let raised = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .light)
      // 311 pt of text width less the 8 between them: 151.5 each.
      #expect(at(50.5, middle) == bg && at(51.75, middle) == ink)
      #expect(at(202, middle) == ink && at(203.25, middle) == bg)
      #expect(at(209.75, middle) == bg && at(211, middle) == raised)
      #expect(at(361.5, middle) == raised && at(362.5, middle) == bg)
      for (x, fill) in [(CGFloat(90), ink), (250, raised)] {
        #expect(at(x, middle - 21.5) == fill && at(x, middle + 21.5) == fill, "\(x)")
        #expect(at(x, middle - 22.5) == bg && at(x, middle + 22.5) == bg, "\(x)")
      }
      await model.disconnect()
    }

    /// Three choices at the most the card offers, 16 characters: side by side where each label fits its
    /// share, and one to a line, each as wide as the text, where one would not.
    @Test func aLabelThatWouldBeCutStacksTheButtons() async throws {
      let model = try await ListFixture.model()
      let thread = try Self.thread("asks", in: model)
      Self.route(thread, in: model)
      let card = Self.card(model, thread, Self.question(["Today", "Later", "Never!"]))
      #expect(Self.height(card, width: 390) == 126)
      let stacked: CGFloat = 126 + 2 * (44 + 8)
      #expect(Self.height(card, width: 240) == stacked)
      let bg = SidebarPixels.RGB(LLA.Palette.bg, .light)
      let raised = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .light)
      func at(_ x: CGFloat, _ y: CGFloat) -> SidebarPixels.RGB? {
        SidebarPixels.rgb(of: Self.onPhone(card, width: 240), at: CGPoint(x: x, y: y), scheme: .light)
      }
      for index in 0..<3 {
        let top = 126 - 12 - 44 + CGFloat(index) * 52
        #expect(at(51.75, top + 22) == raised && at(211.25, top + 22) == raised, "\(index)")
        #expect(at(50.5, top + 22) == bg && at(212.5, top + 22) == bg, "\(index)")
        #expect(at(80, top + 0.5) == raised && at(80, top + 43.5) == raised, "\(index)")
        #expect(at(80, top - 0.5) == bg && at(80, top + 44.5) == bg, "\(index)")
      }
      await model.disconnect()
    }

    @Test func buttonsStackOnceOneIsWiderThanItsShare() {
      func stacks(_ ideals: [CGFloat], _ width: CGFloat) -> Bool {
        CardButtonRow.stacks(ideals, width: width, gap: 8)
      }
      #expect(!stacks([100, 100], 208) && !stacks([20, 100], 208))
      #expect(stacks([100, 100.5], 208) && stacks([20, 101], 208))
      #expect(!stacks([90, 90, 90], 286) && stacks([90, 90, 91], 286))
      #expect(!stacks([], 100))
    }

    /// At the accessibility sizes the buttons stack however much room there is.
    @Test func atAccessibilitySizesTheButtonsStack() {
      let pair = Self.buttons([Self.allow, Self.deny])
      #expect(Self.height(pair) == 44)
      #expect(Self.height(pair.environment(\.dynamicTypeSize, .xxxLarge)) == 44)
      #expect(Self.height(pair.environment(\.dynamicTypeSize, .accessibility1)) == 96)
    }

    /// A label too long for the whole of a narrow card's line takes two, and its button is taller by the
    /// second: it is never cut.
    @Test func aLabelWiderThanTheCardWraps() {
      let label = "Move everything now"
      let width = Self.textWidth(240)
      let choice = CardButton.choice(requestId: "r1", questionId: "q", label: label)
      let font = LLAFont.sans(15, weight: .medium)
      let line = Self.fitted(Text(label).font(font).fixedSize())
      #expect(line.width + 2 * 10 + CardCapsule.spinnerSide + LLA.Space.xs > width)
      let one = Self.height(Self.buttons([.deny(requestId: "r1")]), width: width)
      let two = Self.height(Self.buttons([choice]), width: width)
      #expect(one == 44)
      #expect(abs(two - (24 + 2 * line.height)) <= 1)
      #expect(Self.height(Self.buttons([choice], pressed: choice), width: width) == two)
    }

    /// A wrapped label's button keeps the corners of a one-line one, and takes a press wherever it is
    /// drawn: a click on one of its corners answers rather than opening the thread under it.
    @Test func aWrappedButtonTakesAPressOnItsCorner() async throws {
      let transport = ScriptedTransport()
      transport.script(.requestRespond, [.hold])
      let model = try await ListFixture.model(transport)
      let thread = try Self.thread("asks", in: model)
      Self.route(thread, in: model)
      let card = Self.card(model, thread, Self.question(["Move everything now"]))
      let height = Self.height(card, width: 240)
      let button = height - 12 - (126 - 12 - 44)
      #expect(button > 60)
      let screen = HostedScreen(
        Self.onPhone(card, width: 240), size: CGSize(width: 240, height: height))
      defer { screen.close() }
      try await screen.until("the card") { screen.has("thread-card") }
      // Inside a corner of radius 22, and outside one of half the button's height.
      let corner = CGPoint(x: 51 + 7.5, y: 126 - 12 - 44 + 7.5)
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .light)
      #expect(SidebarPixels.rgb(of: Self.onPhone(card, width: 240), at: corner, scheme: .light) == fill)
      screen.click(at: corner)
      try await screen.until("the answer") {
        model.answerStates["r1"] != nil || model.selectedThreadId != nil
      }
      #expect(model.answerStates["r1"] != nil && model.selectedThreadId == nil)
      await model.disconnect()
    }

    /// A button is measured with room for its spinner whether or not it shows, so the press that draws it
    /// never stacks the buttons, whatever the card's width.
    @Test func pressingNeverRearrangesTheButtons() {
      let choices = ["Keep it", "Drop it"].map {
        CardButton.choice(requestId: "r1", questionId: "q", label: $0)
      }
      for buttons in [[Self.allow, Self.deny], choices] {
        var heights: Set<CGFloat> = []
        for width in stride(from: CGFloat(240), through: 430, by: 1) {
          let still = Self.height(Self.buttons(buttons), width: Self.textWidth(width))
          heights.insert(still)
          for pressed in buttons {
            let busy = Self.height(Self.buttons(buttons, pressed: pressed), width: Self.textWidth(width))
            #expect(busy == still, "\(pressed.title) at \(width)")
          }
        }
        // Both arrangements are among those widths.
        #expect(heights == [44, 96])
      }
    }

    /// The card's actions are its buttons, then Hide card; on the phone the menu's follow them. While the
    /// list holds the answers they do nothing.
    @Test func aPhoneCardsAnswersAreActions() async throws {
      let transport = ScriptedTransport()
      transport.script(.requestRespond, [.hold])
      let model = try await ListFixture.model(transport)
      let thread = try Self.thread("asks", in: model)
      Self.route(thread, in: model)
      func perform(_ name: String, in screen: HostedScreen) throws {
        let actions = try #require(screen.element("thread-card")).customActions
        #expect(actions.map(\.name) == ["Allow once", "Deny", "Hide card"])
        let action = try #require(actions.first { $0.name == name })
        if let handler = action.handler {
          #expect(handler())
        } else {
          let target = try #require(action.target as? NSObject)
          target.perform(action.selector, with: action)
        }
      }
      for held in [true, false] {
        let screen = HostedScreen(
          Self.onPhone(Self.card(model, thread, Self.command(), held: held)),
          size: CGSize(width: 390, height: 184))
        defer { screen.close() }
        try await screen.until("the card") { screen.has("thread-card") }
        for name in held ? ["Allow once", "Deny"] : ["Allow once"] {
          try perform(name, in: screen)
          try await Self.settle(screen)
          #expect((model.answerStates["r1"] != nil) == !held, "\(name), held \(held)")
        }
      }
      #expect(model.selectedThreadId == nil)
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
      // The chip's text from y 72, its fill's 8 pt in; the directory from 100.
      let asking = Self.card(model, thread, Self.command())
      try expect("npm test", LLAFont.mono(13), Self.ink(asking, x: 56...300, y: 73...91))
      try expect("in /Users/dev/app", LLAFont.sans(12.5), Self.ink(asking, x: text, y: 101...116))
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

    // MARK: A held row's preview

    /// Stores a brief of `thread` as a read of its details would.
    private static func store(
      _ thread: ConversationThread, in model: WorkspaceModel, requests: [RuntimeRequest] = [],
      excerpt: String? = nil
    ) {
      model.recordRequestTargets(of: thread.id, from: requests)
      model.briefs[thread.id] = StoredBrief(
        requests: requests, key: BriefKey(lastActivityAt: thread.activity?.lastActivityAt, epoch: 0),
        details: BriefDetails(turn: nil, steps: [], excerpt: excerpt))
    }

    /// A model whose own reads never answer, so none takes the place of a brief a test stores.
    private static func unread(extra: [ConversationThread] = []) async throws -> WorkspaceModel {
      let transport = ScriptedTransport()
      transport.script(.threadBrief, Array(repeating: .hold, count: 8))
      return try await ListFixture.model(transport, extra: extra)
    }

    /// The row's preview as the row gives it, at an iPhone's width.
    private static func preview(_ model: WorkspaceModel, _ thread: ConversationThread) -> SidebarPreview {
      let columns = phone.previewColumns(listWidth: 402, scale: 1)
      let held = HeldRow(model: model, thread: thread, columns: columns)
      return SidebarPreview(
        model: model, thread: thread, held: held, width: 370, columns: columns)
    }

    /// The preview's height, read as it is laid out.
    private final class Laid { var height: CGFloat = 0 }

    private static func open(_ preview: SidebarPreview, _ laid: Laid) -> HostedScreen {
      HostedScreen(
        preview.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { laid.height = $0 },
        size: CGSize(width: 402, height: 400))
    }

    private static func says(_ screen: HostedScreen, _ words: String) -> Bool {
      screen.elements.contains { $0.label == words }
    }

    private static let long = String(repeating: "The reply goes on and on. ", count: 16)

    /// The status, the title and the project's line take 16, 25 and 24 pt inside 16 on each side; four
    /// lines of a reply take 84 more, 181 in all, and one 24.
    @Test func aPreviewKeepsTheHeightItOpensWith() async throws {
      for words in ["One line.", Self.long] {
        let model = try await Self.unread()
        let thread = try Self.thread("unread", in: model)
        let laid = Laid()
        let screen = Self.open(Self.preview(model, thread), laid)
        try await screen.until("the preview") { Self.says(screen, "Hub retention question") }
        #expect(abs(laid.height - 181) < 0.1)
        Self.store(thread, in: model, excerpt: words)
        try await screen.until("the words") { Self.says(screen, words) }
        try await Self.settle(screen)
        #expect(abs(laid.height - 181) < 0.1, "\(words)")
        screen.close()
        await model.disconnect()
      }
      let model = try await Self.unread()
      let thread = try Self.thread("unread", in: model)
      Self.store(thread, in: model, excerpt: "One line.")
      let laid = Laid()
      let screen = Self.open(Self.preview(model, thread), laid)
      defer { screen.close() }
      try await screen.until("the words") { Self.says(screen, "One line.") }
      #expect(abs(laid.height - 121) < 0.1)
      await model.disconnect()
    }

    @Test func aPreviewIgnoresWhatComesAfterItsWords() async throws {
      for readBefore in [true, false] {
        let model = try await Self.unread()
        let thread = try Self.thread("unread", in: model)
        if readBefore { Self.store(thread, in: model, excerpt: "The first.") }
        let screen = Self.open(Self.preview(model, thread), Laid())
        if !readBefore {
          try await screen.until("the preview") { Self.says(screen, "Hub retention question") }
          Self.store(thread, in: model, excerpt: "The first.")
        }
        try await screen.until("the words") { Self.says(screen, "The first.") }
        Self.store(thread, in: model, excerpt: "The second.")
        try await Self.settle(screen)
        #expect(Self.says(screen, "The first.") && !Self.says(screen, "The second."))
        screen.close()
        await model.disconnect()
      }
    }

    /// A preview that is open wants its thread's details, and lets go of them as it closes.
    @Test func aPreviewPeeksWhileItIsOpen() async throws {
      let model = try await Self.unread()
      let thread = try Self.thread("unread", in: model)
      let shown = CoveredCard()
      let preview = Self.preview(model, thread)
      let screen = HostedScreen(
        PreviewProbe(preview: preview, shown: shown), size: CGSize(width: 402, height: 400))
      defer { screen.close() }
      try await screen.until("the peek") { model.isPeeked(thread.id) }
      shown.presence = CoveredCard.covered
      try await screen.until("its end") { !model.isPeeked(thread.id) }
      await model.disconnect()
    }

    /// A preview notes the answers to what it opened with, which a later pass of its row does not change; a
    /// row under a thread has worked none out, so its preview notes none.
    @Test func aPreviewNotesWhatItOpenedWith() async throws {
      let model = try await Self.unread(extra: [ListFixture.approving])
      let thread = try Self.thread("approving", in: model)
      func held(_ command: String) -> HeldRow {
        Self.store(
          thread, in: model,
          requests: [
            RuntimeRequest(
              id: "r1", nativeRequestId: "n-r1", threadId: thread.id, adapterGeneration: 1,
              kind: .commandApproval, state: .pending,
              payload: ["answerable": true, "request": ["command": .string(command)]],
              createdAt: ListFixture.stamp(56), updatedAt: ListFixture.stamp(56))
          ])
        model.dismissCard(thread)
        return HeldRow(model: model, thread: thread, columns: 32)
      }
      let previewed = PreviewedAnswers()
      let opened = held("npm test")
      let row = HeldProbe.Row(held: opened)
      let screen = HostedScreen(
        HeldProbe(model: model, thread: thread, row: row, previewed: previewed),
        size: CGSize(width: 402, height: 400))
      let first = try #require(row.held?.answers)
      try await screen.until("the preview") { Self.says(screen, "npm test") }
      #expect(previewed.speaks(for: first))
      row.held = held("rm -r build")
      try await Self.settle(screen)
      let second = try #require(row.held?.answers)
      #expect(Self.says(screen, "npm test") && !previewed.speaks(for: second))
      screen.close()

      // Were the system to open it again over what it first opened with, which no host here does.
      let (drawn, answers) = SidebarPreview.drawn(opened: opened, held: row.held) { held("ls") }
      #expect(drawn.answers == first && answers == first)

      let next = HostedScreen(
        HeldProbe(model: model, thread: thread, row: row, previewed: previewed),
        size: CGSize(width: 402, height: 400))
      try await next.until("the next preview") { Self.says(next, "rm -r build") }
      #expect(previewed.speaks(for: second))
      next.close()

      let covered = HostedScreen(
        HeldProbe(model: model, thread: thread, row: .init(held: nil), previewed: previewed),
        size: CGSize(width: 402, height: 400))
      try await covered.until("a covered row's") { Self.says(covered, "rm -r build") }
      #expect(!previewed.speaks(for: second))
      covered.close()
      await model.disconnect()
    }

    /// The menu's answers are to the very command the preview draws whole, at every width: the same
    /// columns go to both.
    @Test func aHeldRowOffersWhatItsPreviewSays() async throws {
      let model = try await Self.unread(extra: [ListFixture.approving])
      let thread = try Self.thread("approving", in: model)
      Self.store(
        thread, in: model,
        requests: [
          RuntimeRequest(
            id: "r1", nativeRequestId: "n-r1", threadId: thread.id, adapterGeneration: 1,
            kind: .commandApproval, state: .pending,
            payload: ["answerable": true, "request": ["command": "npm run deploy --workspace site"]],
            createdAt: ListFixture.stamp(56), updatedAt: ListFixture.stamp(56))
        ])
      model.dismissCard(thread)
      var offered: Set<Bool> = []
      for columns in [8, 16, 24, 32] {
        let held = HeldRow(model: model, thread: thread, columns: columns)
        let ask = try #require(held.ask)
        let answers = try #require(held.answers)
        #expect(ask.columns == columns && answers.content == ask)
        #expect(answers.buttons.contains(Self.allow) == (ask.chipLines != nil))
        offered.insert(answers.buttons.contains(Self.allow))
      }
      #expect(offered == [true, false])
      await model.disconnect()
    }

    /// On a phone held sideways the system gives a preview about three quarters of what it asks for: all
    /// of it is drawn there, smaller, and none is cut.
    @Test func aPreviewWithLessRoomIsDrawnWhole() throws {
      let drawn = DrawnWhole {
        ZStack {
          LLA.Color.bg
          HStack {
            LLA.Color.ink.frame(width: 4)
            Spacer()
            LLA.Color.ink.frame(width: 4)
          }
          .padding(.horizontal, 20)
        }
        .frame(width: 370, height: 188)
      }
      let sizes: [(room: CGSize, ink: ClosedRange<CGFloat>)] = [
        (CGSize(width: 370, height: 188), 20...350), (CGSize(width: 281, height: 143), 15.2...265.8),
        (CGSize(width: 370, height: 94), 102.5...267.5), (CGSize(width: 500, height: 400), 85...415),
      ]
      for (room, ink) in sizes {
        let found = try #require(
          SidebarPixels.inkColumns(
            of: drawn.frame(width: room.width, height: room.height).background(LLA.Color.bg),
            in: CGRect(origin: .zero, size: room)))
        #expect(abs(found.lowerBound - ink.lowerBound) <= 1, "\(room): \(found)")
        #expect(abs(found.upperBound - ink.upperBound) <= 1, "\(room): \(found)")
      }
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

    /// At an accessibility size the clock never adds or removes a line of a title, which would move the
    /// buttons under a thumb: the time takes one width, whatever it says.
    @Test func theClockNeverRewrapsATitle() async throws {
      let model = try await ListFixture.model()
      var thread = try Self.thread("asks", in: model)
      let ages: [(String, TimeInterval)] = [
        ("now", 0), ("1m", 60), ("9m", 540), ("10m", 600), ("59m", 3540), ("1h", 3600), ("2d", 172_800),
        ("10w", 6_048_000),
      ]
      var heights: Set<CGFloat> = []
      // The Mac draws every size's text alike, so the widths stand in for the phone's larger letters.
      for width in stride(from: CGFloat(200), through: 300, by: 2) {
        var drawn: [String: CGFloat] = [:]
        for (text, age) in ages {
          thread.activity?.lastActivityAt = Timestamp.string(from: model.now().addingTimeInterval(-age))
          try #require(SidebarTime.text(for: thread, now: model.now()) == text)
          drawn[text] = Self.height(
            Self.card(model, thread).environment(\.dynamicTypeSize, .accessibility3), width: width)
        }
        heights.formUnion(drawn.values)
        #expect(Set(drawn.values).count == 1, "at \(width): \(drawn)")
      }
      #expect(heights.count > 1, "The title wraps at some of the widths")
      await model.disconnect()
    }
  }

  /// How often the model's time was read.
  private final class Counter: Sendable {
    let reads = Mutex(0)
    nonisolated var count: Int { reads.withLock { $0 } }
    nonisolated func add() { reads.withLock { $0 += 1 } }
  }

  /// What `CoveredProbe` gives its card, and `ListProbe` its part of the list.
  @MainActor @Observable private final class CoveredCard {
    var content: CardContent?
    var presence = ListPresence()
    /// How long the list's minute is.
    var minute: TimeInterval = 60
    /// Under an open thread.
    static let covered = ListPresence(onScreen: false, compact: true)
  }

  /// A preview whose row is drawn again with what a test gives it.
  private struct HeldProbe: View {
    @MainActor @Observable final class Row {
      var held: HeldRow?
      init(held: HeldRow?) { self.held = held }
    }

    let model: WorkspaceModel
    let thread: ConversationThread
    let row: Row
    let previewed: PreviewedAnswers

    var body: some View {
      SidebarPreview(
        model: model, thread: thread, held: row.held, previewed: previewed, width: 370, columns: 32)
    }
  }

  /// A preview until the list is covered.
  private struct PreviewProbe: View {
    let preview: SidebarPreview
    let shown: CoveredCard

    var body: some View { if !shown.presence.covered { preview } }
  }

  /// A card whose content, and whether a thread covers its list, a test changes while it is on screen.
  private struct CoveredProbe: View {
    let model: WorkspaceModel
    let thread: ConversationThread
    let shown: CoveredCard
    /// A fixed edge, for a test that compares pictures.
    var edge: CalloutEdgeFrame?

    var body: some View {
      SidebarCard(model: model, thread: thread, project: nil, content: shown.content, edge: edge)
        .environment(\.listPresence, shown.presence)
    }
  }

  /// Gives its content `showDetail` as `WorkspaceShell` does, and is drawn again when `turns` counts.
  private struct ShellProbe<Content: View>: View {
    @MainActor @Observable final class Turns {
      var count = 0
      @ObservationIgnored let drawn = Counter()
    }

    let turns: Turns
    @ViewBuilder let content: Content
    @State private var column = NavigationSplitViewColumn.sidebar

    var body: some View {
      let _ = turns.count
      let _ = turns.drawn.add()
      content.environment(\.showDetail, ShowDetail(column: $column))
    }
  }

  /// Counts what the window tells its views: it is drawn again each time, since its value never equals
  /// itself.
  private struct NewsProbe: View {
    let told: Counter
    @Environment(\.news) private var news

    var body: some View {
      let _ = told.add()
      let _ = news
      Color.clear.frame(height: 1)
    }
  }

  extension EnvironmentValues {
    @Entry fileprivate var news: @MainActor @Sendable () -> Void = {}
  }

  /// Part of a list whose presence a test changes while it is on screen.
  private struct ListProbe<Content: View>: View {
    let shown: CoveredCard
    @ViewBuilder let content: Content

    var body: some View {
      content.environment(\.listPresence, shown.presence).environment(\.listMinute, shown.minute)
    }
  }
#endif
