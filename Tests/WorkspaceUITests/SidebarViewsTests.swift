#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Testing
  import WorkspaceMirror
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The Mac sidebar's views: the plain 30 pt row, the three tiles that filter and the eased list.
  @Suite(.serialized) @MainActor struct SidebarViewsTests {
    /// A row as the sidebar draws it: the column's 12 pt margin around it, 240 pt wide.
    private static func inColumn(_ row: SidebarRow) -> some View {
      row.padding(.horizontal, SidebarRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth)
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

    @Test func theRowSpeaksItsLabel() async throws {
      let model = try await ListFixture.model(extra: [ListFixture.approving])
      for id in ["approving", "unread", "busy", "quiet"] {
        let thread = try #require(model.threads.first { $0.id == id })
        let screen = HostedScreen(
          Self.inColumn(SidebarRow(model: model, thread: thread)), size: CGSize(width: 240, height: 30))
        defer { screen.close() }
        try await screen.until("the row") { screen.has("thread-row") }
        #expect(
          screen.label("thread-row") == SidebarRow.accessibilityLabel(model: model, thread: thread), "\(id)")
        #expect(screen.value("thread-row") == model.threadState(thread).rawValue, "\(id)")
      }
      await model.disconnect()
    }

    // MARK: A plan's progress

    /// `busy`, with a plan `progress` far along.
    private static func planned(
      _ model: WorkspaceModel, _ progress: PlanProgress?, title: String? = nil, tasks: Int = 0
    ) throws -> ConversationThread {
      var thread = try #require(model.threads.first { $0.id == "busy" })
      thread.activity?.planProgress = progress
      thread.activity?.runningTasks = tasks
      if let title { thread.title = title }
      return thread
    }

    /// The strip takes the spinner's place, 40 pt wide and ending on the margin whatever is done, and moves
    /// neither the title nor the row's height.
    @Test func aWorkingRowsPlanIsAStripInTheMarksPlace() async throws {
      let model = try await ListFixture.model()
      func row(_ progress: PlanProgress?) throws -> some View {
        Self.inColumn(SidebarRow(model: model, thread: try Self.planned(model, progress)))
      }
      func alpha(_ progress: PlanProgress?, _ from: CGFloat, _ to: CGFloat) throws -> CGFloat {
        SidebarPixels.maxAlpha(
          of: try row(progress), in: CGRect(x: from, y: 13.5, width: to - from, height: 3))
      }
      let title = CGRect(x: 0, y: 0, width: 120, height: 30)
      let plain = SidebarPixels.inkColumns(of: try row(nil).background(LLA.Color.bg), in: title)
      for (done, total) in [(0, 2), (1, 2), (3, 8), (7, 8), (0, 30), (15, 30), (29, 30)] {
        let progress = PlanProgress(done: done, total: total)
        #expect(try alpha(progress, 188.5, 190) > 0.2, "\(progress)")
        #expect(try alpha(progress, 226, 227.5) > 0.2, "\(progress)")
        #expect(try alpha(progress, 184, 187.5) == 0 && alpha(progress, 228.5, 236) == 0, "\(progress)")
        let host = NSHostingView(rootView: try row(progress))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height == 30)
        #expect(SidebarPixels.inkColumns(of: try row(progress).background(LLA.Color.bg), in: title) == plain)
      }
      #expect(try alpha(nil, 188.5, 190) == 0)
      await model.disconnect()
    }

    /// Not when the turn has ended and its agents still work, nor when the thread waits for the owner.
    @Test func onlyARunningTurnHasAStrip() async throws {
      let model = try await ListFixture.model()
      let progress = PlanProgress(done: 3, total: 5)
      var thread = try Self.planned(model, progress)
      #expect(SidebarRow.progress(of: thread) == progress)
      thread.activity?.latestTurnStatus = .waitingForUser
      #expect(SidebarRow.progress(of: thread) == nil)
      thread.activity?.latestTurnStatus = .terminal
      thread.activity?.openWork = 1
      #expect(Attention.state(of: thread) == .working && SidebarRow.progress(of: thread) == nil)
      await model.disconnect()
    }

    @Test func aRowSpeaksItsStepOnce() async throws {
      let model = try await ListFixture.model()
      let plain = SidebarRow.accessibilityLabel(model: model, thread: try Self.planned(model, nil))
      let spoken = SidebarRow.accessibilityLabel(
        model: model, thread: try Self.planned(model, .init(done: 3, total: 5)))
      #expect(!plain.contains("step"))
      #expect(spoken.components(separatedBy: "step 4 of 5").count == 2)
      #expect(spoken.contains("Working"))
      await model.disconnect()
    }

    /// A plan that moves on moves nothing in the list, so the cards' answers stay live and nothing eases.
    @Test func aStepFinishingHoldsNothing() async throws {
      let transport = ScriptedTransport()
      let busy = ListFixture.thread(
        "busy", "Pricing page research", environment: nil, turn: "t6", status: .running, at: 50)
      let model = try await ListFixture.model(transport, extra: [ListFixture.approving])
      func motion(_ progress: PlanProgress?) -> SidebarList.Motion {
        var threads = model.threads.filter { $0.id != "busy" }
        var moved = busy
        moved.activity?.planProgress = progress
        threads.append(moved)
        let items: [SidebarLayout.Item] = threads.map { .row($0, rank: Attention.state(of: $0)) }
        return SidebarList.motion(items, contents: [:])
      }
      #expect(motion(nil) == motion(.init(done: 1, total: 5)))
      #expect(motion(.init(done: 1, total: 5)) == motion(.init(done: 2, total: 5)))
      await model.disconnect()
    }

    /// The same in the hosted list: the step moves on and the card's Allow once takes the press that follows it.
    @Test func anAnswerIsTakenRightAfterAStepFinishes() async throws {
      let transport = ScriptedTransport()
      transport.script(.requestRespond, [.hold])
      let (model, _) = try await Self.briefed(transport)
      var busy = ListFixture.thread(
        "busy", "Pricing page research", environment: nil, turn: "t6", status: .running, at: 50)
      busy.activity?.planProgress = .init(done: 1, total: 5)
      model.threads.append(busy)
      let peek = SidebarPeek()
      let screen = HostedScreen(
        ListProbe(model: model, peek: peek, holdInterval: 0.3), size: CGSize(width: 240, height: 500))
      defer { screen.close() }
      func says(_ step: String) -> Bool {
        screen.elements.contains { $0.identifier == "thread-row" && $0.label?.contains(step) == true }
      }
      try await screen.until("the hold's end") { !peek.listHeld && says("step 2 of 5") }
      let index = try #require(model.threads.firstIndex { $0.id == "busy" })
      model.threads[index].activity?.planProgress = .init(done: 2, total: 5)
      try screen.layout("the next step") { says("step 3 of 5") }
      #expect(!peek.listHeld)
      #expect(try Self.perform("Allow once", in: screen, on: "thread-card"))
      #expect(await Self.answerStarted(model, transport))
      await model.disconnect()
    }

    /// Pictures of the strip in the rows, with `B4APP_SNAPSHOT_DIR` set.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] != nil))
    func planPictures() async throws {
      let directory = try #require(ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"])
      let model = try await ListFixture.model()
      let long = "Compare the timings with last month's and write them down"
      let rows: [(PlanProgress?, String, Int)] = [
        (nil, "No plan", 0), (.init(done: 1, total: 2), "Two steps", 0),
        (.init(done: 3, total: 5), "Five", 0),
        (.init(done: 4, total: 8), "Eight", 0), (.init(done: 4, total: 9), "Nine", 0),
        (.init(done: 21, total: 30), "Thirty", 0), (.init(done: 2, total: 6), long, 0),
        (.init(done: 2, total: 6), "With two tasks", 2),
      ]
      for scheme in [ColorScheme.light, .dark] {
        let name = scheme == .dark ? "dark" : "light"
        let threads = try rows.map { try Self.planned(model, $0.0, title: $0.1, tasks: $0.2) }
        func list(_ width: CGFloat) -> some View {
          VStack(spacing: 1) {
            ForEach(Array(threads.enumerated()), id: \.offset) {
              SidebarRow(model: model, thread: $0.element)
            }
          }
          .frame(width: width)
        }
        try SidebarPixels.write(
          list(216).padding(12).background(LLA.Color.surface), scheme: scheme,
          to: "\(directory)/plan-mac-\(name).png")
        try SidebarPixels.write(
          list(390).environment(\.sidebarMetrics, .phone).background(LLA.Color.bg), scheme: scheme,
          to: "\(directory)/plan-phone-\(name).png")
        try SidebarPixels.write(
          list(390).environment(\.sidebarMetrics, .phone).environment(\.dynamicTypeSize, .accessibility2)
            .background(LLA.Color.bg), scheme: scheme, to: "\(directory)/plan-phone-large-\(name).png")
      }
      model.selectedThreadId = "busy"
      for scheme in [ColorScheme.light, .dark] {
        let row = SidebarRow(model: model, thread: try Self.planned(model, .init(done: 3, total: 5)))
        try SidebarPixels.write(
          row.frame(width: 216).padding(12).background(LLA.Color.surface), scheme: scheme,
          to: "\(directory)/plan-selected-\(scheme == .dark ? "dark" : "light").png")
      }
      await model.disconnect()
    }

    /// The pointer as the window sends it, through the tracking areas SwiftUI asks for.
    @Test func aRowReportsItsHover() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "unread" })
      var hovers: [Bool] = []
      var frame: CGRect?
      let row = SidebarRow(
        model: model, thread: thread, onHover: { hovers.append($0) }, onFrame: { frame = $0 })
      let screen = HostedScreen(
        Self.inColumn(row).frame(height: 100, alignment: .top), size: CGSize(width: 240, height: 100))
      defer { screen.close() }
      try await screen.until("the row's frame") { frame != nil }
      #expect(frame == CGRect(x: 4, y: 0, width: 232, height: 30))
      screen.move(to: CGPoint(x: 100, y: 15))
      try await screen.until("the enter") { hovers == [true] }
      screen.move(to: CGPoint(x: 100, y: 80))
      try await screen.until("the leave") { hovers == [true, false] }
      await model.disconnect()
    }

    /// A row that goes from under a pointer at rest reports a leave, so nothing waits for one.
    @Test func aRowThatGoesUnderThePointerReportsALeave() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "unread" })
      var hovers: [Bool] = []
      let shown = RowShown()
      let screen = HostedScreen(
        RowProbe(model: model, thread: thread, shown: shown) { hovers.append($0) },
        size: CGSize(width: 240, height: 100))
      defer { screen.close() }
      try await screen.until("the row") { screen.has("thread-row") }
      screen.move(to: CGPoint(x: 100, y: 15))
      try await screen.until("the enter") { hovers == [true] }
      shown.row = false
      try await screen.until("the leave") { hovers.last == false }
      await model.disconnect()
    }

    /// An earlier item is drawn over a later one (`SidebarList.order`); it is still read first.
    @Test func theListIsReadFromTheTop() async throws {
      let model = try await ListFixture.model()
      let screen = HostedScreen(
        ListProbe(model: model, peek: SidebarPeek()), size: CGSize(width: 240, height: 700))
      defer { screen.close() }
      let items: Set<String> = ["thread-card", "thread-row"]
      try await screen.until("the list") {
        screen.elements.filter { items.contains($0.identifier ?? "") }.count > 4
      }
      // The tree counts from the bottom.
      let tops = screen.elements.filter { items.contains($0.identifier ?? "") }.compactMap { $0.frame?.maxY }
      #expect(tops == tops.sorted(by: >), "\(tops)")
      #expect(Set(tops).count > 4)
      await model.disconnect()
    }

    @Test func aRowThatLeftTheListClosesItsPopover() async throws {
      let model = try await ListFixture.model()
      let peek = SidebarPeek()
      let screen = HostedScreen(
        ListProbe(model: model, peek: peek), size: CGSize(width: 240, height: 500))
      defer { screen.close() }
      try await screen.until("the rows") { peek.rowFrames["quiet"] != nil }

      peek.hover.toggle("quiet", selected: nil)
      // Its thread is selected.
      model.selectedThreadId = "quiet"
      try await screen.until("the selection to close it") { peek.hover.shown == nil }
      // Another selection leaves another row's open.
      peek.hover.toggle("copy", selected: "quiet")
      model.selectedThreadId = "loose"
      let later = Date.now.addingTimeInterval(0.1)
      try await screen.until("a few passes") { Date.now > later }
      #expect(peek.hover.shown == "copy")

      // Its thread becomes a card.
      let index = try #require(model.threads.firstIndex { $0.id == "copy" })
      model.threads[index].activity?.pendingRequests = 1
      try await screen.until("the card to close it") { peek.hover.shown == nil }

      // Its row is archived.
      peek.hover.toggle("quiet", selected: "loose")
      let quiet = try #require(model.threads.firstIndex { $0.id == "quiet" })
      model.threads[quiet].archived = true
      try await screen.until("the archive to close it") { peek.hover.shown == nil }
      await model.disconnect()
    }

    /// A shown thread that changes state leaves its old place and enters its new one: its popover stays
    /// and its row's place is the new row's once the list has settled.
    @Test func aRowThatMovesTakesItsPopoverAlong() async throws {
      let model = try await ListFixture.model()
      let peek = SidebarPeek()
      let screen = HostedScreen(
        ListProbe(model: model, peek: peek), size: CGSize(width: 240, height: 500))
      defer { screen.close() }
      try await screen.until("the rows") { peek.rowFrames["busy"] != nil }
      let before = try #require(peek.rowFrames["busy"])
      peek.hover.toggle("busy", selected: nil)
      let index = try #require(model.threads.firstIndex { $0.id == "busy" })
      model.threads[index].activity?.latestTurnStatus = .terminal
      model.threads[index].activity?.latestTurnOutcome = .completed
      let settled = Date.now.addingTimeInterval(0.8)
      try await screen.until("the list to settle") { Date.now > settled }
      #expect(peek.hover.shown == "busy")
      let rows = screen.elements.filter { $0.identifier == "thread-row" }
      let title = try #require(model.threads.first { $0.id == "busy" }?.title)
      let row = try #require(rows.first { $0.label?.hasPrefix(title) == true }?.frame)
      let window = try #require(screen.elements.first?.frame)
      let frame = try #require(peek.rowFrames["busy"])
      #expect(frame.minY != before.minY)
      #expect(abs(window.maxY - row.maxY - frame.minY) < 0.5, "row \(row), reported \(frame)")
      await model.disconnect()
    }

    /// The hosted list tells the popover when it holds its answers.
    @Test func theListsHoldReachesThePopover() async throws {
      let model = try await ListFixture.model()
      let peek = SidebarPeek()
      let screen = HostedScreen(
        ListProbe(model: model, peek: peek, holdInterval: 0.3), size: CGSize(width: 240, height: 500))
      defer { screen.close() }
      try await screen.until("the hold's end") { !peek.listHeld && peek.rowFrames["quiet"] != nil }
      model.dismissCard(try #require(model.threads.first { $0.id == "asks" }))
      try screen.layout("the change's hold") { peek.listHeld }
      try await screen.until("its end") { !peek.listHeld }
      await model.disconnect()
    }

    /// The row answers, so it first says what it would answer, in its card's words. With no need of the
    /// owner it speaks as it always has, whatever brief is still kept.
    @Test func aRowThatNeedsTheOwnerSpeaksItsCardsLabel() async throws {
      let (model, thread) = try await Self.briefed()
      let first = try #require(model.brief(for: thread.id)?.requests.first)
      let requests = ["r1", "r2", "r3"].map { id in
        var request = first
        request.id = id
        return request
      }
      model.briefs[thread.id]?.requests = requests
      func label<V: View>(_ view: V, _ id: String) async throws -> String? {
        let screen = HostedScreen(view.frame(width: 240), size: CGSize(width: 240, height: 200))
        defer { screen.close() }
        try await screen.until("the view") { screen.has(id) }
        return screen.label(id)
      }
      let plain = SidebarRow.accessibilityLabel(model: model, thread: thread)
      let row = try await label(SidebarRow(model: model, thread: thread), "thread-row")
      #expect(row == "\(plain), Wants to run a command., npm test, in /Users/dev/app, and 2 more")
      let card = SidebarCard(
        model: model, thread: thread, project: nil, content: model.cardContent(for: thread))
      #expect(try await label(card, "thread-card") == row)

      var quiet = thread
      quiet.activity = nil
      #expect(
        try await label(SidebarRow(model: model, thread: quiet), "thread-row")
          == SidebarRow.accessibilityLabel(model: model, thread: quiet))
      await model.disconnect()
    }

    /// The row draws no refusal, so it speaks it: the one place it is said without the popover.
    @Test func aRowSpeaksARefusalOfItsAnswer() async throws {
      let transport = ScriptedTransport()
      let words = "The runtime refused the answer."
      transport.script(.requestRespond, [.failure(WorkspaceError(.unsupportedCapability, words))])
      let (model, thread) = try await Self.briefed(transport)
      let screen = HostedScreen(
        Self.inColumn(SidebarRow(model: model, thread: thread, holdInterval: 0)),
        size: CGSize(width: 240, height: 30))
      defer { screen.close() }
      try await screen.until("the row") { screen.has("thread-row") }
      #expect(screen.label("thread-row")?.contains(words) == false)
      #expect(try Self.perform("Allow once", in: screen, on: "thread-row"))
      try await waitUntil("the refusal") {
        model.shownAnswerState(requestId: "r1") != nil
      }
      let drawn = Date.now.addingTimeInterval(0.3)
      try await screen.until("a few passes") { Date.now > drawn }
      let label = try #require(screen.label("thread-row"))
      #expect(label.contains(words), "\(label)")
      #expect(label.contains("npm test"), "\(label)")
      await model.disconnect()
    }

    @Test func aRowSpeaksItsPopoversActions() async throws {
      let transport = ScriptedTransport()
      transport.script(.requestRespond, [.hold])
      let (model, thread) = try await Self.briefed(transport)
      var details = 0
      func hosted(
        _ thread: ConversationThread, held: Bool = false, interval: TimeInterval = 0
      ) async throws -> HostedScreen {
        let screen = HostedScreen(
          Self.inColumn(
            SidebarRow(
              model: model, thread: thread, answersHeld: held, holdInterval: interval,
              onDetails: { details += 1 })),
          size: CGSize(width: 240, height: 30))
        try await screen.until("the row") { screen.has("thread-row") }
        return screen
      }
      func names(_ screen: HostedScreen) -> [String] {
        screen.element("thread-row")?.customActions.map(\.name) ?? []
      }

      let needs = try await hosted(thread)
      #expect(names(needs) == ["Show details", "Allow once", "Deny"])
      #expect(try Self.perform("Show details", in: needs, on: "thread-row"))
      #expect(details == 1)
      needs.close()
      // The list's hold, then the row's own.
      for (held, interval) in [(true, 0.0), (false, 3600.0)] {
        let screen = try await hosted(thread, held: held, interval: interval)
        #expect(try Self.perform("Allow once", in: screen, on: "thread-row"))
        #expect(await !Self.answerStarted(model, transport), "\(held) \(interval)")
        screen.close()
      }
      let live = try await hosted(thread)
      #expect(try Self.perform("Allow once", in: live, on: "thread-row"))
      #expect(await Self.answerStarted(model, transport))
      live.close()

      var quiet = thread
      quiet.activity = nil
      let other = try await hosted(quiet)
      #expect(names(other) == ["Show details", "Archive"])
      #expect(try Self.perform("Archive", in: other, on: "thread-row"))
      for _ in 0..<200 where transport.calls(.threadUpdate).isEmpty { await Task.yield() }
      #expect(transport.calls(.threadUpdate).first?["archived"]?.boolValue == true)
      other.close()
      // The selected thread has no popover to show.
      model.selectedThreadId = thread.id
      let selected = try await hosted(quiet)
      #expect(names(selected) == ["Archive"])
      selected.close()
      await model.disconnect()
    }

    /// The click itself closes the popover, before the thread it opens is selected.
    @Test func clickingARowDismissesItsPopover() async throws {
      let model = try await ListFixture.model()
      let peek = SidebarPeek()
      let screen = HostedScreen(WindowProbe(model: model, peek: peek), size: WindowProbe.size)
      defer { screen.close() }
      try await screen.until("the rows") { peek.rowFrames["unread"] != nil }
      let row = try #require(peek.rowFrames["unread"])
      peek.hover.toggle("unread", selected: nil)
      try await screen.until("the popover") { screen.has("thread-popover") }
      screen.click(at: CGPoint(x: row.midX, y: row.midY))
      #expect(peek.hover.shown == nil)
      #expect(model.selectedThreadId == nil)
      try await screen.until("the thread") { model.selectedThreadId == "unread" }
      #expect(!screen.has("thread-popover"))
      await model.disconnect()
    }

    /// The list's rows reach the window's popover: the pointer resting on one opens it, and a row's "Show
    /// details" opens its own.
    @Test func aListsRowsReachTheWindowsPopover() async throws {
      let model = try await ListFixture.model()
      let peek = SidebarPeek()
      let screen = HostedScreen(WindowProbe(model: model, peek: peek), size: WindowProbe.size)
      defer { screen.close() }
      try await screen.until("the rows") { peek.rowFrames["quiet"] != nil }
      let row = try #require(peek.rowFrames["unread"])
      screen.move(to: CGPoint(x: row.midX, y: row.midY))
      #expect(peek.hover.shown == nil)
      #expect(peek.hover.deadline != nil)
      try await screen.until("the popover") { screen.has("thread-popover") }
      #expect(peek.hover.shown == "unread")

      let title = try #require(model.threads.first { $0.id == "quiet" }?.title)
      let quiet = try #require(
        screen.elements.first { $0.identifier == "thread-row" && $0.label?.hasPrefix(title) == true })
      let details = try #require(quiet.customActions.first { $0.name == "Show details" })
      #expect(try Self.perform(details))
      #expect(peek.hover.shown == "quiet")
      await model.disconnect()
    }

    /// A scroll of the sidebar takes the rows from under the pointer and closes the popover.
    @Test func scrollingTheSidebarClosesThePopover() async throws {
      let model = try await ListFixture.model()
      let peek = SidebarPeek()
      let screen = HostedScreen(
        SidebarView(model: model).frame(width: LLA.Metrics.sidebarWidth).environment(peek),
        size: CGSize(width: 240, height: 320))
      defer { screen.close() }
      try await screen.until("the rows") { peek.rowFrames["unread"] != nil }
      peek.hover.toggle("unread", selected: nil)
      let drawn = Date.now.addingTimeInterval(0.3)
      try await screen.until("a few passes") { Date.now > drawn }
      #expect(peek.hover.shown == "unread")
      try screen.scroll(by: 40)
      let late = Date.now.addingTimeInterval(5)
      try await screen.until("the close") { peek.hover.shown == nil || Date.now > late }
      #expect(peek.hover.shown == nil)
      await model.disconnect()
    }

    /// Allow once pressed in a popover: the popover stays while its row still counts the request, and is
    /// gone in the pass that draws the thread as done, so Archive never stands where Allow once was.
    @Test func anAnsweredPopoverClosesOnceItsThreadIsDone() async throws {
      let transport = ScriptedTransport()
      transport.script(.requestRespond, [.hold])
      let (model, thread) = try await Self.briefed(transport)
      model.dismissCard(thread)
      let peek = SidebarPeek()
      let screen = HostedScreen(
        WindowProbe(model: model, peek: peek, holdInterval: 0), size: WindowProbe.size)
      defer { screen.close() }
      try await screen.until("the row") { peek.rowFrames[thread.id] != nil }
      peek.hover.toggle(thread.id, selected: nil)
      func button(_ title: String) -> HostedScreen.Element? {
        screen.elements.first { $0.role == .button && $0.label == title }
      }
      func allows() -> Bool { (button("Allow once")?.object.isAccessibilityEnabled?() as Bool?) == true }
      try await screen.until("Allow once live") { allows() }
      _ = button("Allow once")?.object.accessibilityPerformPress?()
      #expect(await Self.answerStarted(model, transport))
      try await screen.until("the answer on its way") { !allows() }
      #expect(peek.hover.shown == thread.id)

      let index = try #require(model.threads.firstIndex { $0.id == thread.id })
      var done = model.threads[index]
      done.activity?.pendingRequests = 0
      done.activity?.pendingApprovals = 0
      done.activity?.latestTurnStatus = .terminal
      done.activity?.latestTurnOutcome = .completed
      model.threads[index] = done
      var offeredArchive = false
      let late = Date.now.addingTimeInterval(2)
      try await screen.until("the popover to go") {
        if button("Archive") != nil { offeredArchive = true }
        return !screen.has("thread-popover") || Date.now > late
      }
      #expect(!screen.has("thread-popover"))
      #expect(!offeredArchive)
      #expect(screen.has("thread-row"))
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
      #expect(SidebarTiles.accessibilityHint(on: false) == "Shows only these threads")
      #expect(SidebarTiles.accessibilityHint(on: true) == "Shows every thread")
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
      #expect(EnvironmentValues().cardGrowthDuration == SidebarMotion.height)
      #expect(SidebarMotion.opacity == 0.24)
      #expect(SidebarMotion.reduced == 0.2)
    }

    /// Under Reduce Motion no change animates the layout, so nothing slides: the list's animation is
    /// zero-length, an entering item fades in over 0.2 s and a leaving one goes at once. Without Reduce
    /// Motion, 0.32 s for the layout and 0.24 s fades both ways.
    @Test func underReduceMotionNothingMovesAndOnlyEnteringItemsFade() {
      #expect(SidebarMotion.animation(reduceMotion: true) == .linear(duration: 0))
      #expect(SidebarMotion.insertionFade(reduceMotion: true) == .easeOut(duration: 0.2))
      #expect(SidebarMotion.removalFade(reduceMotion: true) == nil)
      #expect(SidebarMotion.animation(reduceMotion: false) == .easeOut(duration: 0.32))
      #expect(SidebarMotion.insertionFade(reduceMotion: false) == .easeOut(duration: 0.24))
      #expect(SidebarMotion.removalFade(reduceMotion: false) == .easeOut(duration: 0.24))
    }

    /// Needs you first over the fixture: three cards 6 pt apart, 8 pt, the finished row, 14 pt, two
    /// working rows, 14 pt, three quiet rows; rows 1 pt apart.
    @Test func theListDrawsItsRowsAndGaps() async throws {
      let model = try await ListFixture.model(extra: [ListFixture.approving])
      let layout = model.sidebarLayout(filter: nil, collapsed: [])
      #expect(
        layout.items.map(\.id) == [
          "card-approving", "card-asks", "card-failed", "gap-cards", "row-unread", "gap-working",
          "row-pinned", "row-busy", "gap-quiet", "row-quiet", "row-copy", "row-loose",
        ])
      let rows: CGFloat = 6 * SidebarRow.height + 3 * SidebarMetrics.mac.rowGap
      #expect(Self.height(model, layout) == Self.cardsHeight(model, layout) + 8 + rows + 14 + 14)
      // Filtered to the working threads: two rows.
      let working = model.sidebarLayout(filter: .working, collapsed: [])
      #expect(Self.height(model, working) == 2 * SidebarRow.height + SidebarMetrics.mac.rowGap)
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
      let cards = Self.cardsHeight(model, layout)
      let headings = 3 * EnvironmentHeading.height + 6 + 6
      let rows = 3 * SidebarRow.height + SidebarMetrics.mac.rowGap
      #expect(Self.height(model, layout) == cards + 8 + 6 + headings + rows)
      await model.disconnect()
    }

    /// A model whose one thread waits on a command approval, with its brief read.
    private static func briefed(
      _ transport: ScriptedTransport = ScriptedTransport(), command: String = "npm test"
    ) async throws -> (WorkspaceModel, ConversationThread) {
      let thread = ListFixture.approving
      let request = RuntimeRequest(
        id: "r1", nativeRequestId: "n-r1", threadId: thread.id, adapterGeneration: 1, kind: .commandApproval,
        state: .pending,
        payload: ["answerable": true, "request": ["command": .string(command), "cwd": "/Users/dev/app"]],
        createdAt: ListFixture.stamp(50), updatedAt: ListFixture.stamp(50))
      transport.set(
        connections: [Connection(id: "c1", kind: .codex, label: "Codex", target: "codex", status: .ready)],
        threads: [thread])
      transport.script(
        .threadBrief,
        [.result(try JSONValue(encoding: ThreadBrief.Result(threadId: thread.id, requests: [request])))])
      let model = WorkspaceModel(transportProvider: { transport })
      let now = Date(timeIntervalSince1970: ListFixture.base + 60 * 60)
      model.now = { now }
      model.connect()
      let link = await model.settledLink()
      try #require(link == .ready)
      try await waitUntil("brief stored") { model.brief(for: thread.id)?.requests == [request] }
      return (model, try #require(model.threads.first { $0.id == thread.id }))
    }

    /// The list can be drawn once more from a layout made before its threads moved on. A card in it
    /// whose thread no longer needs the owner is on its way out: it is given no content, so it leaves
    /// with the face it had and never as the fallback's words and Open. A card whose thread still
    /// needs the owner is given its content, a fallback included.
    @Test func aCardWhoseThreadMovedOnIsGivenNoContent() async throws {
      let (model, thread) = try await Self.briefed()
      let items = model.sidebarLayout(filter: nil, collapsed: []).items
      let identity = try #require(
        items.first { $0.id == SidebarLayout.Item.card(thread, project: nil).id }?.identity)
      #expect(SidebarList.contents(model: model, items: items)[identity]?.chip == "npm test")

      // Still blocked, its brief gone: the fallback.
      model.briefs = [:]
      #expect(SidebarList.contents(model: model, items: items)[identity]?.buttons == [.open])

      // The thread finished; the items are the ones laid out before it did.
      var finished = thread
      finished.activity?.pendingRequests = 0
      finished.activity?.pendingApprovals = 0
      finished.activity?.latestTurnStatus = .terminal
      finished.activity?.latestTurnOutcome = .completed
      model.threads = [finished]
      #expect(!Attention.needsOwner(finished))
      #expect(SidebarList.contents(model: model, items: items)[identity] == nil)

      // A thread the model no longer lists at all.
      model.threads = []
      #expect(SidebarList.contents(model: model, items: items)[identity] == nil)
      await model.disconnect()
    }

    /// A thread the owner archives while it still waits on him leaves the cards too: its card is given no
    /// content, so it keeps its face and does not take the fallback and Open as it leaves.
    @Test func anArchivedThreadsCardIsGivenNoContent() async throws {
      let (model, thread) = try await Self.briefed()
      let items = model.sidebarLayout(filter: nil, collapsed: []).items
      #expect(SidebarList.contents(model: model, items: items).count == 1)
      var archived = thread
      archived.archived = true
      #expect(Attention.needsOwner(archived))
      model.threads = [archived]
      model.briefs = [:]
      #expect(SidebarList.contents(model: model, items: items).isEmpty)
      await model.disconnect()
    }

    /// A card whose content changes (the fallback, then its brief's command) changes the value the
    /// list's animation watches, so its neighbours move with the list's easing.
    @Test func theListEasesWhenACardsContentChanges() async throws {
      let (model, thread) = try await Self.briefed()
      let items = model.sidebarLayout(filter: nil, collapsed: []).items
      let brief = model.cardContent(for: thread)
      #expect(brief.chip == "npm test")
      let fallback = CardContent.fallback(reason: model.reasonLine(for: thread))
      #expect(
        SidebarList.motion(items, contents: ["card-\(thread.id)": fallback])
          != SidebarList.motion(items, contents: ["card-\(thread.id)": brief]))
      #expect(
        SidebarList.motion(items, contents: ["card-\(thread.id)": brief])
          == SidebarList.motion(items, contents: ["card-\(thread.id)": brief]))
      await model.disconnect()
    }

    /// A refusal appearing on a card, or clearing, changes the value the list's animation watches; a
    /// waiting answer, which draws no words on the Mac, does not.
    @Test func theListEasesWhenACardsRefusalChanges() async throws {
      let (model, thread) = try await Self.briefed()
      let items = model.sidebarLayout(filter: nil, collapsed: [])
      let contents = SidebarList.contents(model: model, items: items.items)
      func watched() -> SidebarList.Motion {
        SidebarList.motion(
          items.items, contents: contents, refusals: SidebarList.refusals(model: model, contents: contents))
      }
      let plain = watched()
      #expect(plain.refusals.isEmpty)
      model.answerStates["r1"] = .waiting
      #expect(watched() == plain)
      model.answerStates["r1"] = .failed("The runtime refused the answer.")
      #expect(watched() != plain)
      #expect(watched().refusals == ["card-\(thread.id)": "The runtime refused the answer."])
      model.answerStates["r1"] = nil
      #expect(watched() == plain)
      await model.disconnect()
    }

    /// Each card gets the model's content for its thread, and the list draws it: the list is as tall as
    /// the card drawn with that content.
    @Test func theListGivesEachCardItsModelsContent() async throws {
      let (model, thread) = try await Self.briefed()
      let layout = model.sidebarLayout(filter: nil, collapsed: [])
      #expect(layout.items.map(\.id) == ["card-\(thread.id)"])
      let contents = SidebarList.contents(model: model, items: layout.items)
      #expect(contents == ["card-\(thread.id)": model.cardContent(for: thread)])
      let host = NSHostingView(
        rootView: SidebarCard(
          model: model, thread: thread, project: nil, content: model.cardContent(for: thread), edge: .rest
        )
        .padding(.horizontal, SidebarRow.sidebarPadding)
        .frame(width: LLA.Metrics.sidebarWidth))
      host.layoutSubtreeIfNeeded()
      let card = host.fittingSize.height
      let fallback = NSHostingView(
        rootView: SidebarCard(
          model: model, thread: thread, project: nil,
          content: .fallback(reason: model.reasonLine(for: thread)), edge: .rest
        )
        .padding(.horizontal, SidebarRow.sidebarPadding)
        .frame(width: LLA.Metrics.sidebarWidth))
      fallback.layoutSubtreeIfNeeded()
      #expect(card > fallback.fittingSize.height)
      #expect(Self.height(model, layout) == card)
      await model.disconnect()
    }

    /// A card's project line, drawn only under "By environment", is part of what the list watches:
    /// with the same cards in the same order, changing the arrangement still moves each card's buttons
    /// and every card under it, so it eases with the list and starts the answers' hold again.
    @Test func aCardsProjectLineIsPartOfWhatTheListWatches() async throws {
      let (model, thread) = try await Self.briefed()
      let identity = "card-\(thread.id)"
      let contents = [identity: model.cardContent(for: thread)]
      let plain = SidebarList.motion([.card(thread, project: nil)], contents: contents)
      let named = SidebarList.motion([.card(thread, project: "app")], contents: contents)
      #expect(plain.projects.isEmpty)
      #expect(named.projects == [identity: "app"])
      #expect(plain.identities == named.identities)
      #expect(plain != named)
      #expect(named != SidebarList.motion([.card(thread, project: "site")], contents: contents))
      #expect(named == SidebarList.motion([.card(thread, project: "app")], contents: contents))

      let start = Date(timeIntervalSince1970: 1_800_000_000)
      var hold = AnswerHold()
      hold.note(plain, now: start)
      let later = start.addingTimeInterval(5)
      #expect(!hold.holds(now: later))
      hold.note(named, now: later)
      #expect(hold.holds(now: later))
      #expect(!hold.holds(now: later.addingTimeInterval(1)))
      await model.disconnect()
    }

    // MARK: The answer hold

    private static func watched(
      _ identities: [String], _ contents: [String: CardContent] = [:], refusals: [String: String] = [:]
    ) -> SidebarList.Motion {
      SidebarList.Motion(identities: identities, contents: contents, refusals: refusals)
    }

    private static func approval(_ requestId: String) -> CardContent {
      CardContent(
        ask: "Wants to run a command.", chip: "ls -la", directory: "/tmp",
        buttons: [.allowOnce(requestId: requestId), .deny(requestId: requestId)], requestId: requestId)
    }

    /// Any change to what the list draws holds the answer buttons for one second, and drawing the same
    /// again does not start the second again: a brief replacing the fallback, the next request taking a
    /// card's place, a card or a row leaving (so the items under it slide up), a new order, a refusal.
    @Test func anyChangeToTheListHoldsTheAnswersForOneSecond() {
      #expect(AnswerHold.interval == 1)
      let start = Date(timeIntervalSince1970: 1_800_000_000)
      let fallback = CardContent.fallback(reason: "Waiting for your approval")
      var hold = AnswerHold()
      #expect(!hold.holds(now: start))
      let first = Self.watched(
        ["row-x", "card-a", "card-b"], ["card-a": fallback, "card-b": Self.approval("r1")])
      hold.note(first, now: start)
      #expect(hold.holds(now: start))
      #expect(hold.holds(now: start.addingTimeInterval(0.999)))
      #expect(!hold.holds(now: start.addingTimeInterval(1)))
      hold.note(first, now: start.addingTimeInterval(5))
      #expect(!hold.holds(now: start.addingTimeInterval(5)))

      let changes: [(String, SidebarList.Motion)] = [
        (
          "a brief replaces the fallback",
          Self.watched(
            ["row-x", "card-a", "card-b"], ["card-a": Self.approval("r0"), "card-b": Self.approval("r1")])
        ),
        (
          "the next request takes a card's place",
          Self.watched(
            ["row-x", "card-a", "card-b"], ["card-a": Self.approval("r2"), "card-b": Self.approval("r1")])
        ),
        ("a card leaves", Self.watched(["row-x", "card-b"], ["card-b": Self.approval("r1")])),
        ("a row above leaves", Self.watched(["card-b"], ["card-b": Self.approval("r1")])),
        (
          "a card arrives",
          Self.watched(["card-c", "card-b"], ["card-c": fallback, "card-b": Self.approval("r1")])
        ),
        (
          "the order changes",
          Self.watched(["card-b", "card-c"], ["card-c": fallback, "card-b": Self.approval("r1")])
        ),
        (
          "a refusal appears",
          Self.watched(
            ["card-b", "card-c"], ["card-c": fallback, "card-b": Self.approval("r1")],
            refusals: ["card-b": "The runtime refused the answer."])
        ),
      ]
      var at = start.addingTimeInterval(10)
      for (what, change) in changes {
        #expect(!hold.holds(now: at), "\(what)")
        hold.note(change, now: at)
        #expect(hold.changedAt == at, "\(what)")
        #expect(hold.holds(now: at), "\(what)")
        #expect(hold.holds(now: at.addingTimeInterval(0.999)), "\(what)")
        #expect(!hold.holds(now: at.addingTimeInterval(1)), "\(what)")
        // A second change inside the second starts it again.
        at = at.addingTimeInterval(0.5)
        hold.note(first, now: at)
        #expect(hold.holds(now: at.addingTimeInterval(0.999)), "\(what)")
        at = at.addingTimeInterval(10)
      }
    }

    /// The views around the list are part of what the hold watches: with the list itself unchanged, a
    /// notice above it or in the footer, or the error banner, appearing, changing its words or going each
    /// hold the answers for a second, and drawing the same again does not.
    @Test func aChangeAroundTheListHoldsTheAnswersForOneSecond() {
      let list = Self.watched(["card-a"], ["card-a": Self.approval("r1")])
      let offline = HostNoticeMessage(kind: .offline, text: "Studio is offline")
      let leftHub = HostNoticeMessage(kind: .leftHub, text: "Studio left")
      let changes: [(String, SidebarList.Around)] = [
        ("the account's notice appears", .init(accountNotice: "One session was left open.")),
        ("its words change", .init(accountNotice: "Two sessions were left open.")),
        ("it goes", .init()),
        ("the Mac's notice appears", .init(listNotice: offline)),
        ("its words change", .init(listNotice: leftHub)),
        ("it goes", .init()),
        ("the error banner appears", .init(error: "Could not archive.")),
        ("its words change", .init(error: "Could not rename.")),
        ("it goes", .init()),
        (
          "a notice in the footer appears",
          .init(footer: [.init(kind: .host, text: "The background agent is off.")])
        ),
        ("its words change", .init(footer: [.init(kind: .host, text: "The background agent is on.")])),
        (
          "it gains an action",
          .init(footer: [.init(kind: .host, text: "The background agent is on.", actionTitle: "Open")])
        ),
        ("it goes", .init()),
        ("the list is hidden", .init(hidden: true)),
        ("it is back in view", .init()),
      ]
      var at = Date(timeIntervalSince1970: 1_800_000_000)
      var hold = AnswerHold()
      hold.note(list, now: at)
      for (what, around) in changes {
        at = at.addingTimeInterval(10)
        #expect(!hold.holds(now: at), "\(what)")
        hold.note(list, around: around, now: at)
        #expect(hold.changedAt == at, "\(what)")
        #expect(hold.holds(now: at.addingTimeInterval(0.999)), "\(what)")
        hold.note(list, around: around, now: at.addingTimeInterval(0.5))
        #expect(hold.changedAt == at, "\(what)")
        #expect(!hold.holds(now: at.addingTimeInterval(1)), "\(what)")
      }
    }

    /// The room the list has, which moves every button without changing a word, and what only the phone's
    /// hold watches: the sync banner's words, the line about the link, the text size and the cards' titles.
    @Test func aBannerChangingItsWordsHoldsTheAnswers() {
      let list = Self.watched(["card-a"], ["card-a": Self.approval("r1")])
      let upright = ListRoom(width: 402, scale: 1)
      let changes: [(String, SidebarList.Around)] = [
        ("the banner appears", .init(banner: "Not synced yet. Retrying\u{2026}")),
        ("its words change", .init(banner: "Last synced 14:02. Retrying\u{2026}")),
        ("it goes", .init()),
        ("the link's line appears", .init(connecting: RelayCopy.connecting)),
        ("it goes", .init()),
        ("the field under the list is off", .init(dock: RelayCopy.connecting)),
        ("it is on again", .init()),
        ("the width is known", .init(room: upright)),
        ("the phone turns", .init(room: ListRoom(width: 750, scale: 1))),
        ("the text grows", .init(room: ListRoom(width: 750, scale: 1.35))),
        ("a card's title is known", .init(titles: ["card-a": "Fix the login bug"])),
        ("it is renamed", .init(titles: ["card-a": "Fix the login bug on the settings page"])),
      ]
      var at = Date(timeIntervalSince1970: 1_800_000_000)
      var hold = AnswerHold()
      hold.note(list, now: at)
      for (what, around) in changes {
        at = at.addingTimeInterval(10)
        hold.note(list, around: around, now: at)
        #expect(hold.holds(now: at.addingTimeInterval(0.999)), "\(what)")
        hold.note(list, around: around, now: at.addingTimeInterval(0.5))
        #expect(!hold.holds(now: at.addingTimeInterval(1)), "\(what)")
      }
    }

    /// The chips' lines are shortened with the list and lengthened a hold later: while the phone turns,
    /// the system draws a card on its way to its new width.
    @Test func longerLinesWaitForTheHold() {
      let width = ChipWidth()
      #expect(width.note(402, held: false) == 402, "the first width counts at once")
      #expect(width.note(750, held: false) == 402, "the pass that widens the list")
      #expect(width.note(750, held: true) == 402, "while the answers are held for it")
      #expect(width.note(750, held: false) == 750, "drawn again when the hold ends")
      #expect(width.note(402, held: false) == 402, "the pass that narrows it")
      #expect(width.note(402, held: true) == 402)
      #expect(width.note(402, held: false) == 402)
      #expect(width.note(278, held: false) == 278, "a turn's own passing layout")
      #expect(width.note(750, held: true) == 402, "and where it ends")
      #expect(width.note(750, held: false) == 750)
    }

    /// The footer draws its notices from this one list, which is also what the hold watches: the link's
    /// line, the host's note, a failed log-out and a version mismatch, each with its action's words.
    @Test func theFootersNoticesAreOneList() async throws {
      let store = try MirrorStore.inMemory()
      let transport = MirrorTransport(store: store, version: "0.2.0")
      let model = WorkspaceModel(transportProvider: { transport })
      model.connect()
      try #require(await model.settledLink() == .ready)
      await model.refreshDiagnostics()
      #expect(AccountNotices.shown(in: model).isEmpty)
      model.hostNote = "The background agent is off."
      #expect(
        AccountNotices.shown(in: model) == [.init(kind: .host, text: "The background agent is off.")])
      model.hostActionTitle = "Open Login Items"
      model.logOutFailure = "The hub could not be reached."
      model.expectedCoordinatorVersion = "0.3.0"
      let mismatch = try #require(model.versionMismatch)
      #expect(
        AccountNotices.shown(in: model) == [
          .init(kind: .host, text: "The background agent is off.", actionTitle: "Open Login Items"),
          .init(kind: .logOutFailure, text: "The hub could not be reached.", actionTitle: "OK"),
          .init(kind: .version, text: mismatch),
        ])
      model.restartCoordinator = {}
      #expect(AccountNotices.shown(in: model).last?.actionTitle == "Restart coordinator")

      let offline = WorkspaceModel(
        transportProvider: { throw WorkspaceError(.endpointUnavailable, "offline") })
      offline.connect()
      _ = await offline.settledLink()
      let link = try #require(AccountNotices.shown(in: offline).first)
      #expect(link.id == "link-note")
      #expect(link.text.hasPrefix("Coordinator unavailable: "))
      #expect(link.actionTitle == "Retry")
      await model.disconnect()
    }

    /// Performs the hosted card's (or row's) named accessibility action.
    private static func perform(
      _ name: String, in screen: HostedScreen, on id: String = "thread-card"
    ) throws -> Bool {
      let card = try #require(screen.element(id))
      return try perform(try #require(card.customActions.first { $0.name == name }))
    }

    private static func perform(_ action: NSAccessibilityCustomAction) throws -> Bool {
      if let handler = action.handler { return handler() }
      guard let target = action.target as? NSObject, let selector = action.selector else { return false }
      target.perform(selector, with: action)
      return true
    }

    /// Whether the model started an answer, once what a press started has had its turn.
    private static func answerStarted(_ model: WorkspaceModel, _ transport: ScriptedTransport) async -> Bool {
      for _ in 0..<200 where model.answerStates["r1"] == nil { await Task.yield() }
      return model.answerStates["r1"] != nil || !transport.recorded(.requestRespond).isEmpty
    }

    /// The model marks the answer waiting before the client sends it. ScriptedTransport wakes
    /// waitUntil when the call reaches its log, even if that happens on a later actor turn.
    private static func expectOneAnswer(_ transport: ScriptedTransport) async throws {
      try await waitUntil("the sidebar answer to reach the transport") {
        !transport.recorded(.requestRespond).isEmpty
      }
      #expect(transport.recorded(.requestRespond).count == 1)
    }

    /// The card's accessibility action goes through the same guard as a click: while the list holds the
    /// answers, Allow once sends nothing; once it does not, the same action sends the answer.
    @Test func aHeldCardsAccessibilityActionSendsNothing() async throws {
      let transport = ScriptedTransport()
      transport.script(.requestRespond, [.hold])
      let (model, thread) = try await Self.briefed(transport)
      let content = model.cardContent(for: thread)
      #expect(content.buttons == [.allowOnce(requestId: "r1"), .deny(requestId: "r1")])
      for held in [true, false] {
        let screen = HostedScreen(
          SidebarCard(
            model: model, thread: thread, project: nil, content: content, edge: .rest, answersHeld: held
          )
          .padding(.horizontal, SidebarRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth),
          size: CGSize(width: 240, height: 200))
        defer { screen.close() }
        try await screen.until("the card") { screen.has("thread-card") }
        #expect(try Self.perform("Allow once", in: screen))
        if held {
          #expect(await !Self.answerStarted(model, transport))
        } else {
          try await Self.expectOneAnswer(transport)
        }
      }
      await model.disconnect()
    }

    /// A `List` does not draw a card again that it is moving off the screen, so the card's buttons still look
    /// live. A press asks the list's hold itself: noted since the card was drawn, it lets nothing be sent.
    @Test func aCardNotDrawnAgainStillAsksTheHold() async throws {
      let transport = ScriptedTransport()
      transport.script(.requestRespond, [.hold])
      let (model, thread) = try await Self.briefed(transport)
      let content = model.cardContent(for: thread)
      for changed in [true, false] {
        let hold = AnswerHoldBox(interval: 3600)
        let screen = HostedScreen(
          SidebarCard(
            model: model, thread: thread, project: nil, content: content, edge: .rest, answersHeld: false,
            hold: hold
          )
          .padding(.horizontal, SidebarRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth),
          size: CGSize(width: 240, height: 200))
        defer { screen.close() }
        try await screen.until("the card") { screen.has("thread-card") }
        if changed { hold.note(.list(SidebarList.motion([], contents: [:]), around: .init())) }
        #expect(try Self.perform("Allow once", in: screen))
        if changed {
          #expect(await !Self.answerStarted(model, transport))
        } else {
          try await Self.expectOneAnswer(transport)
        }
      }
      await model.disconnect()
    }

    /// A card that has yet to come to its height holds the answers past the interval, until it has. Each
    /// card owes for itself, once however often it says so.
    @Test func anOwedGrowthHoldsTheAnswers() {
      final class Card {}
      let (one, other) = (Card(), Card())
      let hold = AnswerHoldBox(interval: 0)
      hold.note(.list(SidebarList.motion([], contents: [:]), around: .init()))
      #expect(!hold.holds)
      hold.growths.add(ObjectIdentifier(one))
      hold.growths.add(ObjectIdentifier(one))
      hold.growths.add(ObjectIdentifier(other))
      #expect(hold.holds)
      hold.growths.remove(ObjectIdentifier(one))
      #expect(hold.holds, "The other still grows")
      hold.growths.remove(ObjectIdentifier(other))
      hold.growths.remove(ObjectIdentifier(other))
      #expect(!hold.holds)
    }

    /// So do the phone's rows until they have moved, whatever the cards owe. They are no growth.
    @Test func rowsThatMoveHoldTheAnswers() {
      let card = NSObject()
      let hold = AnswerHoldBox(interval: 0)
      hold.note(.list(SidebarList.motion([], contents: [:]), around: .init()))
      let growths = OwedGrowths.total
      hold.growths.rowsMove = true
      #expect(hold.holds)
      #expect(OwedGrowths.total == growths)
      hold.growths.add(ObjectIdentifier(card))
      hold.growths.remove(ObjectIdentifier(card))
      #expect(hold.holds, "The rows still move")
      hold.growths.add(ObjectIdentifier(card))
      hold.growths.rowsMove = false
      #expect(hold.holds, "The card still grows")
      hold.growths.remove(ObjectIdentifier(card))
      #expect(!hold.holds)
    }

    /// The list holds its cards' answers from the pass that draws a change: with a long interval the
    /// card's Allow once sends nothing, and with none it sends the answer.
    @Test func theListHoldsItsCardsAnswers() async throws {
      for (interval, held) in [(3600.0, true), (0.0, false)] {
        let transport = ScriptedTransport()
        transport.script(.requestRespond, [.hold])
        let (model, _) = try await Self.briefed(transport)
        let layout = model.sidebarLayout(filter: nil, collapsed: [])
        let screen = HostedScreen(
          SidebarList(model: model, layout: layout, collapsed: .constant([]), holdInterval: interval)
            .padding(.horizontal, SidebarRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth),
          size: CGSize(width: 240, height: 300))
        defer { screen.close() }
        try await screen.until("the card") { screen.has("thread-card") }
        #expect(try Self.perform("Allow once", in: screen))
        #expect(await Self.answerStarted(model, transport) == !held, "interval \(interval)")
        await model.disconnect()
      }
    }

    /// What the sidebar draws above its list while the cards can be answered. The notice about the Mac
    /// is not here: while it shows no card offers an answer to press.
    enum AboveTheList: String, CaseIterable {
      case accountNotice, errorBanner

      @MainActor func show(in model: WorkspaceModel) {
        switch self {
        case .accountNotice: model.accountNotice = "That session was left open there."
        case .errorBanner: model.lastError = "The environment could not be saved."
        }
      }

      var identifier: String {
        switch self {
        case .accountNotice: "account-notice"
        case .errorBanner: "sidebar-error"
        }
      }
    }

    /// Through the real sidebar: a notice or the error banner appearing above the list moves every card,
    /// so the pass that draws it holds a card whose Allow once was live. The press lands in that same
    /// pass, before anything else runs, and sends nothing; once the hold has run out it sends the answer.
    @Test(arguments: AboveTheList.allCases)
    func aViewAppearingAboveTheListHoldsTheAnswers(_ above: AboveTheList) async throws {
      let transport = ScriptedTransport()
      transport.script(.requestRespond, [.hold])
      let (model, _) = try await Self.briefed(transport)
      let screen = HostedScreen(
        SidebarView(model: model).frame(width: LLA.Metrics.sidebarWidth),
        size: CGSize(width: 240, height: 500))
      defer { screen.close() }
      try await screen.until("the card") { screen.has("thread-card") }
      let before = try #require(screen.frame("thread-card"))
      // The first drawing's own hold runs out, and the list is drawn again with its answers live.
      let live = Date.now.addingTimeInterval(AnswerHold.interval + 0.5)
      try await screen.until("the first hold's end") { Date.now > live }

      above.show(in: model)
      try screen.layout("the view above the list") { screen.has(above.identifier) }
      #expect(try Self.perform("Allow once", in: screen))
      #expect(await !Self.answerStarted(model, transport))
      // Screen coordinates: y grows upward, so a card pushed down has a smaller y.
      #expect(try #require(screen.frame("thread-card")).maxY < before.maxY)

      try await screen.until("the answers are live again") {
        _ = try? Self.perform("Allow once", in: screen)
        return model.answerStates["r1"] != nil
      }
      try await Self.expectOneAnswer(transport)
      await model.disconnect()
    }

    /// Through the real sidebar: a notice coming to the footer or leaving it can move the cards (the list
    /// scrolled to its end moves with the footer's height), so the pass that draws either holds a card
    /// whose Allow once was live.
    @Test func aNoticeComingOrLeavingTheFooterHoldsTheAnswers() async throws {
      let transport = ScriptedTransport()
      transport.script(.requestRespond, [.hold])
      let (model, _) = try await Self.briefed(transport)
      let screen = HostedScreen(
        SidebarView(model: model).frame(width: LLA.Metrics.sidebarWidth),
        size: CGSize(width: 240, height: 500))
      defer { screen.close() }
      try await screen.until("the card") { screen.has("thread-card") }
      for note in ["The background agent is off.", nil] {
        let live = Date.now.addingTimeInterval(AnswerHold.interval + 0.5)
        try await screen.until("the hold's end") { Date.now > live }
        model.hostNote = note
        try screen.layout("the footer's change") { screen.has("host-note") == (note != nil) }
        #expect(try Self.perform("Allow once", in: screen))
        #expect(await !Self.answerStarted(model, transport), "\(note ?? "gone")")
      }
      try await screen.until("the answers are live again") {
        _ = try? Self.perform("Allow once", in: screen)
        return model.answerStates["r1"] != nil
      }
      await model.disconnect()
    }

    // MARK: A sidebar of any width

    /// Whether the card offers Allow once, held or not.
    private static func offersAllow(_ screen: HostedScreen) -> Bool {
      screen.element("thread-card")?.customActions.contains { $0.name == "Allow once" } == true
    }

    /// A command the default sidebar cuts, which gets no Allow once, is shown whole and answered in a wide
    /// one; in the pass that narrows the list again, before anything else runs, Allow once is gone.
    @Test func aWiderSidebarShowsALongerCommandWhole() async throws {
      let transport = ScriptedTransport()
      let command = "./" + String(repeating: "a", count: 28)
      let (model, _) = try await Self.briefed(transport, command: command)
      let side = Side()
      let screen = HostedScreen(SideProbe(model: model, side: side), size: SideProbe.size)
      defer { screen.close() }
      try await screen.until("the narrow card") { screen.has("thread-card") }
      let drawn = Date.now.addingTimeInterval(0.3)
      try await screen.until("a few passes") { Date.now > drawn }
      #expect(!Self.offersAllow(screen))
      side.width = 400
      try await screen.until("Allow once in the wide list") { Self.offersAllow(screen) }
      // Never drawn narrow with the wide list's line, which would be cut beside Allow once.
      side.width = 240
      var cut = false
      try screen.layout("the narrow list") {
        guard let card = screen.frame("thread-card"), card.width < 240 else { return false }
        if Self.offersAllow(screen) { cut = true }
        return !Self.offersAllow(screen)
      }
      #expect(!cut)
      await model.disconnect()
    }

    /// The pass that changes the list's width holds the answers, each change starts the second again, and
    /// a card whose lines stay the same has its answers back a second after the last one.
    @Test func resizingTheSidebarHoldsTheAnswers() async throws {
      let transport = ScriptedTransport()
      transport.script(.requestRespond, [.hold])
      let (model, _) = try await Self.briefed(transport)
      let side = Side()
      let screen = HostedScreen(SideProbe(model: model, side: side), size: SideProbe.size)
      defer { screen.close() }
      try await screen.until("live answers") { Self.offersAllow(screen) && !side.peek.listHeld }

      side.width = 250
      try screen.layout("the first change") { side.peek.listHeld }
      #expect(try Self.perform("Allow once", in: screen))
      #expect(await !Self.answerStarted(model, transport))

      var last = Date.now
      for width in stride(from: CGFloat(260), through: 400, by: 10) {
        let before = try #require(screen.frame("thread-card")).width
        last = .now
        side.width = width
        try screen.layout("the next step") { (screen.frame("thread-card")?.width ?? 0) > before }
      }
      // A slow machine only makes this longer. That the wider list's columns start no second hold is
      // `SidebarCardTests.columnsThatChangeNoLineChangeNoContent`.
      try await screen.until("the answers are live again") { Self.offersAllow(screen) && !side.peek.listHeld }
      #expect(Date.now.timeIntervalSince(last) >= AnswerHold.interval)
      await model.disconnect()
    }

    /// A hidden list that comes back is held for a second from then.
    @Test func aListBackInViewIsHeldForASecond() async throws {
      let transport = ScriptedTransport()
      transport.script(.requestRespond, [.hold])
      let (model, _) = try await Self.briefed(transport)
      let side = Side()
      side.shown = false
      let screen = HostedScreen(SideProbe(model: model, side: side), size: SideProbe.size)
      defer { screen.close() }
      try await screen.until("live answers") { Self.offersAllow(screen) && !side.peek.listHeld }
      side.shown = true
      let back = Date.now
      try screen.layout("the list in view") { side.peek.listHeld }
      #expect(try Self.perform("Allow once", in: screen))
      #expect(await !Self.answerStarted(model, transport))
      try await screen.until("the answers are live again") { Self.offersAllow(screen) && !side.peek.listHeld }
      #expect(Date.now.timeIntervalSince(back) >= AnswerHold.interval)
      await model.disconnect()
    }

    /// A Mac set to always show scroll bars gives the bar some of the list's width. A command that fits the
    /// chip without the bar is cut with it: from the pass that draws the bar it is not offered Allow once,
    /// and the answers are held. The chip's room is read from the card as it is drawn.
    @Test(arguments: [(220.0, 24), (240.0, 27), (260.0, 30), (270.0, 32)])
    func aScrollBarNarrowsTheChip(_ width: Double, _ longest: Int) async throws {
      func scroller(_ view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap(scroller).first
      }
      for count in [18, longest] {
        let line = String(repeating: "a", count: count)
        let (model, _) = try await Self.briefed(command: line)
        let side = Side()
        side.width = width
        // Shorter than the card and the tiles, so the list scrolls.
        let screen = HostedScreen(SideProbe(model: model, side: side), size: CGSize(width: 420, height: 180))
        defer { screen.close() }
        try await screen.until("the card") { screen.has("thread-card") }
        let scroll = try #require(scroller(screen.window.host))
        func show(_ style: NSScroller.Style) {
          scroll.scrollerStyle = style
          scroll.autohidesScrollers = style == .overlay
          scroll.hasVerticalScroller = true
          scroll.tile()
        }
        show(.overlay)
        try await screen.until("live answers without a bar") {
          Self.offersAllow(screen) && !side.peek.listHeld
        }
        let before = try #require(screen.frame("thread-card")).width

        let chip = NSHostingView(rootView: SidebarCard.chip(line, lines: [line])).fittingSize.width
        let m = SidebarMetrics.mac
        /// What the drawn card leaves its chip, less the chip.
        func spare() -> CGFloat {
          (screen.frame("thread-card")?.width ?? 0) - 2 * m.cardPadding - chip
        }
        #expect(spare() >= 0)
        show(.legacy)
        try screen.layout("the bar") { (screen.frame("thread-card")?.width ?? before) < before - 10 }
        #expect(side.peek.listHeld)
        #expect(!Self.offersAllow(screen) || spare() >= 0, "\(count) characters: \(spare())")
        try await screen.until("the hold's end") { !side.peek.listHeld }
        #expect(!Self.offersAllow(screen) || spare() >= 0, "\(count) characters: \(spare())")
        #expect(Self.offersAllow(screen) == (count == 18))
        await model.disconnect()
      }
    }

    /// The divider's own step, in the real window: the wider list closes its row's popover.
    @Test func aWidthChangeClosesThePopover() async throws {
      let model = try await ListFixture.model()
      let peek = SidebarPeek()
      let size = CGSize(width: 1000, height: 640)
      let screen = HostedScreen(MacShell(model: model).environment(peek), size: size)
      defer { screen.close() }
      try await screen.until("the rows") { peek.rowFrames["quiet"] != nil }
      let before = try #require(screen.frame("sidebar-column")).width
      peek.hover.toggle("quiet", selected: nil)
      #expect(peek.hover.shown == "quiet")
      let divider = try #require(screen.element("sidebar-resize"))
      _ = divider.object.accessibilityPerformIncrement?()
      try await screen.until("the wider list") { screen.frame("sidebar-column")?.width == before + 20 }
      try await screen.until("the popover to close") { peek.hover.shown == nil }
      await model.disconnect()
    }

    /// The layout's cards, each measured as the sidebar draws it, and the 6 pt between them.
    private static func cardsHeight(_ model: WorkspaceModel, _ layout: SidebarLayout) -> CGFloat {
      var heights: [CGFloat] = []
      for case .card(let thread, let project) in layout.items {
        let host = NSHostingView(
          rootView: SidebarCard(
            model: model, thread: thread, project: project, content: model.cardContent(for: thread),
            edge: .rest
          )
          .padding(.horizontal, SidebarRow.sidebarPadding)
          .frame(width: LLA.Metrics.sidebarWidth))
        host.layoutSubtreeIfNeeded()
        heights.append(host.fittingSize.height)
      }
      return heights.reduce(0, +) + CGFloat(max(heights.count - 1, 0)) * SidebarMetrics.mac.cardGap
    }

    private static func height(_ model: WorkspaceModel, _ layout: SidebarLayout) -> CGFloat {
      let host = NSHostingView(
        rootView: SidebarList(model: model, layout: layout, collapsed: .constant([]))
          .padding(.horizontal, SidebarRow.sidebarPadding)
          .frame(width: LLA.Metrics.sidebarWidth))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.height
    }
  }

  /// The width and the showing that `SideProbe` gives the sidebar, as a window's left column does.
  @MainActor @Observable private final class Side {
    var width = LLA.Metrics.sidebarWidth
    var shown = true
    /// The window's popover, which the list tells whether its answers are held.
    let peek = SidebarPeek()
  }

  private struct SideProbe: View {
    static let size = CGSize(width: 420, height: 500)
    let model: WorkspaceModel
    let side: Side

    var body: some View {
      SidebarView(model: model).environment(\.sidebarShown, side.shown).environment(side.peek)
        .frame(width: side.width)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  /// Whether `RowProbe` draws its row.
  @MainActor @Observable private final class RowShown {
    var row = true
  }

  private struct RowProbe: View {
    let model: WorkspaceModel
    let thread: ConversationThread
    let shown: RowShown
    let onHover: (Bool) -> Void

    var body: some View {
      VStack(spacing: 0) {
        if shown.row { SidebarRow(model: model, thread: thread, onHover: onHover) }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, SidebarRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth)
    }
  }

  /// The list at a window's leading edge with the popover's layer over both, as in a key window.
  private struct WindowProbe: View {
    static let size = CGSize(width: 700, height: 500)
    let model: WorkspaceModel
    let peek: SidebarPeek
    var holdInterval = AnswerHold.interval

    var body: some View {
      ListProbe(model: model, peek: peek, holdInterval: holdInterval)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { SidebarPopoverLayer(model: model, peek: peek) }
        .environment(\.controlActiveState, .key)
    }
  }

  /// The list drawn from its model as the sidebar draws it, with a window's popover to report to.
  private struct ListProbe: View {
    let model: WorkspaceModel
    let peek: SidebarPeek
    var holdInterval = AnswerHold.interval

    var body: some View {
      SidebarList(
        model: model, layout: model.sidebarLayout(filter: nil, collapsed: []), collapsed: .constant([]),
        holdInterval: holdInterval
      )
      .padding(.horizontal, SidebarRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth)
      .frame(maxHeight: .infinity, alignment: .top)
      .environment(peek)
    }
  }
#endif
