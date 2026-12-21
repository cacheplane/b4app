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
      let rows: CGFloat = 6 * SidebarRow.height + 3 * LLA.Metrics.rowGap
      #expect(Self.height(model, layout) == Self.cardsHeight(model, layout) + 8 + rows + 14 + 14)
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
      let cards = Self.cardsHeight(model, layout)
      let headings = 3 * EnvironmentHeading.height + 6 + 6
      let rows = 3 * SidebarRow.height + LLA.Metrics.rowGap
      #expect(Self.height(model, layout) == cards + 8 + 6 + headings + rows)
      await model.disconnect()
    }

    /// A model whose one thread waits on a command approval, with its brief read.
    private static func briefed() async throws -> (WorkspaceModel, ConversationThread) {
      let transport = ScriptedTransport()
      let thread = ListFixture.approving
      let request = RuntimeRequest(
        id: "r1", nativeRequestId: "n-r1", threadId: thread.id, adapterGeneration: 1, kind: .commandApproval,
        state: .pending,
        payload: ["answerable": true, "request": ["command": "npm test", "cwd": "/Users/dev/app"]],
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
        .padding(.horizontal, ThreadRow.sidebarPadding)
        .frame(width: LLA.Metrics.sidebarWidth))
      host.layoutSubtreeIfNeeded()
      let card = host.fittingSize.height
      let fallback = NSHostingView(
        rootView: SidebarCard(
          model: model, thread: thread, project: nil,
          content: .fallback(reason: model.reasonLine(for: thread)), edge: .rest
        )
        .padding(.horizontal, ThreadRow.sidebarPadding)
        .frame(width: LLA.Metrics.sidebarWidth))
      fallback.layoutSubtreeIfNeeded()
      #expect(card > fallback.fittingSize.height)
      #expect(Self.height(model, layout) == card)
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
          .padding(.horizontal, ThreadRow.sidebarPadding)
          .frame(width: LLA.Metrics.sidebarWidth))
        host.layoutSubtreeIfNeeded()
        heights.append(host.fittingSize.height)
      }
      return heights.reduce(0, +) + CGFloat(max(heights.count - 1, 0)) * SidebarCard.gap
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
#endif
