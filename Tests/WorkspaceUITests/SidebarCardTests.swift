#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The Mac sidebar's card for a thread that needs the owner, in its simple form: the header, the
  /// list's own words as the ask, and Open.
  @Suite(.serialized) @MainActor struct SidebarCardTests {
    /// A card as the sidebar draws it: the column's 12 pt margin around it, 240 pt wide.
    private static func inColumn(_ card: SidebarCard) -> some View {
      card.padding(.horizontal, SidebarRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth)
    }

    private static func height(_ card: SidebarCard) -> CGFloat {
      let host = NSHostingView(rootView: inColumn(card))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.height
    }

    @Test func theNumbers() {
      #expect(SidebarMetrics.mac.cardRadius == 10)
      #expect(SidebarMetrics.mac.cardPadding == 10)
      #expect(SidebarMetrics.mac.cardGap == 6)
    }

    @Test func theFallbackSaysTheListsOwnWordsAndOffersOpen() {
      #expect(
        CardContent.fallback(reason: "Waiting for your approval")
          == CardContent(
            ask: "Waiting for your approval", chip: nil, directory: nil, more: 0, buttons: [.open]))
      #expect(CardButton.open.title == "Open")
      #expect(CardButton.open.isPrimary)
    }

    /// In dark, where it casts no shadow: the fill is `surfaceRaised` just inside x 12 and x 228, and
    /// nothing is drawn just outside them.
    @Test func aCardFillsTheSidebarsColumn() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let card = Self.inColumn(SidebarCard(model: model, thread: thread, project: nil, edge: .rest))
      let middle = Self.height(SidebarCard(model: model, thread: thread, project: nil, edge: .rest)) / 2
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .dark)
      #expect(SidebarPixels.rgb(of: card, at: CGPoint(x: 13, y: middle), scheme: .dark) == fill)
      #expect(SidebarPixels.rgb(of: card, at: CGPoint(x: 227, y: middle), scheme: .dark) == fill)
      let outside = { (x: CGFloat) in
        SidebarPixels.maxAlpha(
          of: card, in: CGRect(x: x, y: middle - 4, width: 0.75, height: 8), scheme: .dark)
      }
      #expect(outside(11) == 0)
      #expect(outside(228.25) == 0)
      await model.disconnect()
    }

    @Test func aFailureIsRedAndTheRestAsk() {
      #expect(SidebarCard.tone(for: .failed) == .failed)
      for state in [ThreadState.approve, .reply] { #expect(SidebarCard.tone(for: state) == .asks) }
    }

    /// Two cards at the list's gap, in the list's order: whichever is lit, nothing changes inside the other.
    @Test(arguments: [ColorScheme.light, .dark]) func aLitCardLightsNoNeighbour(
      scheme: ColorScheme
    ) async throws {
      let model = try await ListFixture.model()
      let upper = try #require(model.threads.first { $0.id == "asks" })
      let lower = try #require(model.threads.first { $0.id == "failed" })
      let lit = CalloutEdgeFrame(offset: 0, lit: 1, spread: 1, light: 0, head: 0)
      func card(_ thread: ConversationThread, _ edge: CalloutEdgeFrame) -> SidebarCard {
        SidebarCard(model: model, thread: thread, project: nil, edge: edge)
      }
      func column(_ first: CalloutEdgeFrame, _ second: CalloutEdgeFrame) -> some View {
        VStack(spacing: SidebarMetrics.mac.cardGap) {
          card(upper, first).zIndex(SidebarList.order(0))
          card(lower, second).zIndex(SidebarList.order(1))
        }
        .padding(SidebarRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth)
      }
      let margin = SidebarRow.sidebarPadding
      let heights = [upper, lower].map { Self.height(card($0, .rest)) }
      let width = LLA.Metrics.sidebarWidth - 2 * margin
      let above = CGRect(x: margin, y: margin, width: width, height: heights[0])
      let below = CGRect(
        x: margin, y: above.maxY + SidebarMetrics.mac.cardGap, width: width, height: heights[1])
      // Clear of the corners, where a card's box shows what is behind it: a continuous corner bends from about
      // one and a half times its radius.
      func most(_ one: some View, _ other: some View, in box: CGRect) -> Int {
        let box = box.insetBy(dx: SidebarMetrics.mac.cardRadius * 1.6, dy: 0)
        let pairs = zip(
          SidebarPixels.colours(of: one, in: box, scheme: scheme),
          SidebarPixels.colours(of: other, in: box, scheme: scheme))
        return pairs.map { $0.distance(to: $1) }.max() ?? 255
      }
      #expect(most(column(.rest, .rest), column(.rest, lit), in: above) == 0)
      #expect(most(column(.rest, .rest), column(lit, .rest), in: below) == 0)
      // And it does light the space beside itself.
      let beside = CGRect(x: margin - 4, y: below.minY + 6, width: 2, height: 8)
      #expect(SidebarPixels.maxAlpha(of: column(.rest, lit), in: beside, scheme: scheme) > 0.05)
      if let directory = ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] {
        // A window's capture draws no blur, so the light is looked at here.
        try SidebarPixels.write(
          column(lit, lit).background(LLA.Color.surface), scheme: scheme,
          to: "\(directory)/lit-cards-\(scheme == .dark ? "dark" : "light").png")
      }
      await model.disconnect()
    }

    /// The Mac's own list, lit: the light of a card is behind the card above it.
    @Test func theListsLightGoesBehindTheCardAbove() async throws {
      let model = try await ListFixture.model()
      let list = SidebarList(
        model: model, layout: model.sidebarLayout(filter: nil, collapsed: []), collapsed: .constant([])
      )
      .padding(.horizontal, SidebarRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth)
      .environment(SidebarPeek())
      // Lit from the first frame.
      .environment(\._accessibilityReduceMotion, true)
      let cards = model.sidebarLayout(filter: nil, collapsed: []).items.filter {
        if case .card = $0 { true } else { false }
      }
      try #require(cards.count >= 2)
      let height = NSHostingView(rootView: list).fittingSize.height
      let middle = LLA.Metrics.sidebarWidth / 2
      let down = SidebarPixels.colours(
        of: list, in: CGRect(x: middle, y: 0, width: 0.25, height: height), scheme: .dark)
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .dark)
      // The first gap: the fill, the upper card's line, the light of the lower one, and that one's line.
      let first = try #require(down.firstIndex(of: fill))
      func isLight(_ colour: SidebarPixels.RGB) -> Bool { colour.distance(to: fill) > 60 }
      let gap = try #require(
        down.indices.dropFirst(first).first { index in
          index + 12 < down.count && down[index..<(index + 12)].allSatisfy(isLight)
        }, "\(down)")
      // Four pixels a point. The line and what is antialiased beside it, then 4 pt that hold nothing but the fill.
      let above = down[(gap - 24)..<(gap - 6)]
      #expect(above.allSatisfy { $0 == fill }, "\(Array(above))")
      await model.disconnect()
    }

    @Test func aLongTitleStaysOnOneLine() async throws {
      let model = try await ListFixture.model()
      var thread = try #require(model.threads.first { $0.id == "asks" })
      let short = Self.height(SidebarCard(model: model, thread: thread, project: nil, edge: .rest))
      thread.title = String(repeating: "Approve the migration ", count: 4).prefix(80).description
      #expect(thread.title.count == 80)
      #expect(Self.height(SidebarCard(model: model, thread: thread, project: nil, edge: .rest)) == short)
      await model.disconnect()
    }

    /// Three 16 pt lines of ask at most, between the header and the 24 pt button.
    @Test func aLongAskStopsAtThreeLines() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let reason = String(repeating: "The agent wants to run the migration again. ", count: 10)
      #expect(reason.count >= 400)
      let card = SidebarCard(
        model: model, thread: thread, project: nil, content: .fallback(reason: reason), edge: .rest)
      let expected =
        2 * 10 + SidebarMetrics.mac.headerLine + SidebarMetrics.mac.askSpacing + 3 * 16
        + SidebarMetrics.mac.buttonsSpacing + 24
      #expect(Self.height(card) == expected)
      await model.disconnect()
    }

    @Test func aProjectLineAddsOneLine() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let without = Self.height(SidebarCard(model: model, thread: thread, project: nil, edge: .rest))
      let with = Self.height(SidebarCard(model: model, thread: thread, project: "hub", edge: .rest))
      #expect(with - without == SidebarMetrics.mac.projectLine + SidebarMetrics.mac.projectSpacing)
      await model.disconnect()
    }

    /// The Hide button and the "Hide card" action both call `SidebarCard.hide`.
    @Test func hidingACardCallsTheModel() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      #expect(!model.isCardDismissed(thread))
      SidebarCard.hide(thread, model: model)
      #expect(model.isCardDismissed(thread))
      await model.disconnect()
    }

    /// One element: the row's label, then the ask when it says more than the row's own status phrase
    /// (the fallback's ask is that phrase, which the label already speaks); Open and Hide card as its
    /// actions, the Hide button not an element of its own.
    @Test func theCardSpeaksItsLabelThenItsAsk() async throws {
      let model = try await ListFixture.model(extra: [ListFixture.approving])
      let ask = "Run the migration against staging?"
      for id in ["approving", "asks", "failed", "unread"] {
        let thread = try #require(model.threads.first { $0.id == id })
        let label = SidebarRow.accessibilityLabel(model: model, thread: thread)
        for content in [nil, CardContent.fallback(reason: ask)] {
          let screen = HostedScreen(
            Self.inColumn(
              SidebarCard(model: model, thread: thread, project: nil, content: content, edge: .rest)),
            size: CGSize(width: 240, height: 140))
          defer { screen.close() }
          try await screen.until("the card") { screen.has("thread-card") }
          let card = try #require(screen.element("thread-card"))
          #expect(card.label == (content == nil ? label : "\(label), \(ask)"), "\(id)")
          #expect(card.customActions.map(\.name) == ["Open", "Hide card"], "\(id)")
          #expect(card.children.isEmpty, "\(id)")
        }
      }
      await model.disconnect()
    }

    /// A card given nothing to say, one that is leaving, draws its thread's state: on the Mac as a
    /// sentence with no time, the same three hours later, and on the phone in the list's own words, which
    /// have one. Read as the columns the ask's line draws in.
    @Test(arguments: [("failed", "The turn failed."), ("unread", "Replied")])
    func aCardWithNoContentDrawsATimeOnlyOnThePhone(_ id: String, _ sentence: String) async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == id })
      let start = model.now()
      func ask(_ metrics: SidebarMetrics, _ content: CardContent? = nil) throws -> ClosedRange<CGFloat> {
        let width: CGFloat = metrics == .phone ? 390 : 216
        let card = SidebarCard(model: model, thread: thread, project: nil, content: content, edge: .rest)
          .environment(\.sidebarMetrics, metrics).frame(width: width).background(LLA.Color.bg)
        let inset = metrics.cardInset + metrics.cardPadding
        return try #require(
          SidebarPixels.inkColumns(
            of: card,
            in: CGRect(
              x: inset, y: metrics.cardPadding + metrics.headerLine + metrics.askSpacing,
              width: width - 2 * inset, height: metrics.askLine)))
      }
      let soon = model.reasonLine(for: thread)
      let mac = try ask(.mac)
      let phone = try ask(.phone)
      #expect(try mac == ask(.mac, .fallback(reason: sentence)))
      #expect(try phone == ask(.phone, .fallback(reason: soon)))
      model.now = { start + 3 * 60 * 60 }
      let later = model.reasonLine(for: thread)
      #expect(later != soon)
      #expect(try ask(.mac) == mac)
      #expect(try ask(.phone) == ask(.phone, .fallback(reason: later)))
      #expect(try ask(.phone) != phone)
      await model.disconnect()
    }

    /// The lit edge is the state's line, brightest at the top and faint at the bottom; at rest it is the rest line
    /// alone. Read one device pixel inside the card's edge.
    @Test func theLitEdgeIsBrightAtTheTopAndFaintBelow() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      func card(_ edge: CalloutEdgeFrame) -> some View {
        Self.inColumn(SidebarCard(model: model, thread: thread, project: nil, edge: edge))
      }
      let height = Self.height(SidebarCard(model: model, thread: thread, project: nil, edge: .rest))
      let lit = CalloutEdgeFrame(offset: 0, lit: 1, spread: 1, light: 0, head: 0)
      // x 180 is 78% across, where the light on the top edge has gone.
      let top = CGPoint(x: 180, y: 0.1)
      let bottom = CGPoint(x: 120, y: height - 0.1)
      for (scheme, fill) in [(ColorScheme.light, LLA.Palette.bg), (.dark, LLA.Palette.surfaceRaised)] {
        let fill = SidebarPixels.RGB(fill, scheme)
        let line = SidebarPixels.RGB(LLA.Palette.edgeAsksLine, scheme)
        let above = try #require(SidebarPixels.rgb(of: card(lit), at: top, scheme: scheme))
        #expect(above.distance(to: line) < 20, "\(scheme): drew \(above), expected \(line)")
        // The rest line and 14% of the line's colour, over the fill.
        let below = try #require(SidebarPixels.rgb(of: card(lit), at: bottom, scheme: scheme))
        #expect(below.distance(to: fill) < 60 && below != fill, "\(scheme): drew \(below)")
        let restLine = try #require(SidebarPixels.rgb(of: card(.rest), at: top, scheme: scheme))
        let ink = scheme == .dark ? 255.0 : 0
        let expected = [fill.red, fill.green, fill.blue].map { Int((Double($0) * 0.9 + ink * 0.1).rounded()) }
        #expect(
          restLine.distance(to: .init(red: expected[0], green: expected[1], blue: expected[2])) <= 3,
          "\(scheme) at rest: drew \(restLine)")
      }
      await model.disconnect()
    }

    /// Half open, as it enters or leaves the list: the card keeps its fill at x 12 and x 228, its
    /// frame's own sides, and only its bottom is cut where the reveal has reached.
    @Test func aCardPartWayOpenKeepsItsSides() async throws {
      // The reveal's clip reaches to the sidebar's gutter sideways.
      #expect(Reveal.sideReach == 12 && SidebarRow.sidebarPadding == 12)
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let full = Self.height(SidebarCard(model: model, thread: thread, project: nil, edge: .rest))
      let opening = SidebarCard(model: model, thread: thread, project: nil, edge: .rest)
        .modifier(Reveal(fraction: 0.5))
        .padding(.horizontal, SidebarRow.sidebarPadding)
        .frame(width: LLA.Metrics.sidebarWidth, height: full, alignment: .top)
      let y = full / 4
      for (scheme, fill) in [(ColorScheme.light, LLA.Palette.bg), (.dark, LLA.Palette.surfaceRaised)] {
        let expected = SidebarPixels.RGB(fill, scheme)
        #expect(
          SidebarPixels.rgb(of: opening, at: CGPoint(x: 12.5, y: y), scheme: scheme) == expected, "\(scheme)")
        #expect(
          SidebarPixels.rgb(of: opening, at: CGPoint(x: 227.5, y: y), scheme: scheme) == expected, "\(scheme)"
        )
        #expect(
          SidebarPixels.rgb(of: opening, at: CGPoint(x: 120, y: full / 2 + 2), scheme: scheme) == nil,
          "\(scheme)")
      }
      await model.disconnect()
    }

    /// A failed thread's card, in both appearances: no pixel near `danger`.
    @Test func theCardHasNoDangerColour() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "failed" })
      for scheme in [ColorScheme.light, .dark] {
        let danger = SidebarPixels.RGB(LLA.Palette.danger, scheme)
        let colours = SidebarPixels.opaqueColours(
          of: Self.inColumn(SidebarCard(model: model, thread: thread, project: "hub", edge: .rest)),
          scheme: scheme)
        #expect(!colours.isEmpty)
        #expect(!colours.contains { $0.distance(to: danger) <= 24 }, "\(scheme)")
      }
      await model.disconnect()
    }

    /// Just inside the card's leading edge, beside the header line, clear of the title: the selected
    /// thread's card draws a different colour there than a card at rest, in both appearances.
    @Test func theSelectedCardIsDrawnSelected() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let point = CGPoint(x: 16, y: SidebarMetrics.mac.cardPadding + SidebarMetrics.mac.headerLine / 2)
      for scheme in [ColorScheme.light, .dark] {
        model.selectedThreadId = nil
        let rest = SidebarPixels.rgb(
          of: Self.inColumn(SidebarCard(model: model, thread: thread, project: nil, edge: .rest)), at: point,
          scheme: scheme)
        model.selectedThreadId = thread.id
        let selected = SidebarPixels.rgb(
          of: Self.inColumn(SidebarCard(model: model, thread: thread, project: nil, edge: .rest)), at: point,
          scheme: scheme)
        #expect(rest != nil, "\(scheme)")
        #expect(selected != nil, "\(scheme)")
        #expect(selected != rest, "\(scheme)")
      }
      await model.disconnect()
    }

    // MARK: The brief

    /// The card's fill starts at x 12, on the sidebar's margin.
    private static let fillStart = SidebarRow.sidebarPadding + SidebarMetrics.mac.cardInset

    /// The width a card's text has in the sidebar's fixed 240 pt column, 196 pt: the card's fill from x 12
    /// to 228, less its padding.
    private static let textWidth =
      LLA.Metrics.sidebarWidth - 2 * fillStart - 2 * SidebarMetrics.mac.cardPadding

    private static func fitted<V: View>(_ view: V, width: CGFloat? = nil) -> CGSize {
      let host = NSHostingView(rootView: view.frame(width: width, alignment: .leading))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize
    }

    private static func command(
      ask: String = "Run the tests?", chip: String? = "npm test", directory: String? = "/Users/dev/app",
      more: Int = 0, buttons: [CardButton] = [.allowOnce(requestId: "r1"), .deny(requestId: "r1")]
    ) -> CardContent {
      CardContent(ask: ask, chip: chip, directory: directory, more: more, buttons: buttons, requestId: "r1")
    }

    /// Gives the model a routing identity for each request id, as a brief's read does, so a card
    /// drawn with these requests has live answer buttons.
    private static func route(_ ids: [String], of thread: ConversationThread, in model: WorkspaceModel) {
      let pending = ids.map {
        RuntimeRequest(
          id: $0, nativeRequestId: "n-\($0)", threadId: thread.id, adapterGeneration: 1,
          kind: .commandApproval, state: .pending, payload: ["answerable": true],
          createdAt: ListFixture.stamp(50), updatedAt: ListFixture.stamp(50))
      }
      model.recordRequestTargets(of: thread.id, from: pending)
    }

    @Test func aCommandCardDrawsTheChipAndTheDirectory() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      func card(_ content: CardContent) -> CGFloat {
        Self.height(SidebarCard(model: model, thread: thread, project: nil, content: content, edge: .rest))
      }
      let with = card(Self.command())
      let without = card(Self.command(chip: nil, directory: nil))
      let chip = Self.fitted(SidebarCard.chip("npm test", lines: ["npm test"]), width: Self.textWidth).height
      #expect(chip == 2 * SidebarMetrics.mac.chipPadding.height + SidebarMetrics.mac.detailLine)
      #expect(
        with - without == SidebarMetrics.mac.chipSpacing + chip + SidebarMetrics.mac.directorySpacing
          + SidebarMetrics.mac.detailLine)
      await model.disconnect()
    }

    /// A full line of the chip, 24 characters of the mono face, fits the chip in the sidebar's fixed
    /// column: drawn at the card's text width it is as wide as with no limit, on one line.
    @Test func aFullChipLineFitsTheChip() {
      let lines = [
        String(repeating: "W", count: CardContent.chipColumns),
        String(repeating: "@", count: CardContent.chipColumns),
        String(repeating: "i", count: CardContent.chipColumns),
        "/Users/dev/app/node_modu", "swift test --filter Side",
      ]
      for line in lines {
        #expect(line.count == CardContent.chipColumns)
        let free = Self.fitted(SidebarCard.chip(line, lines: [line]))
        let inCard = Self.fitted(SidebarCard.chip(line, lines: [line]), width: Self.textWidth)
        #expect(free.width <= Self.textWidth, "\(line): \(free.width)")
        #expect(
          inCard.height == 2 * SidebarMetrics.mac.chipPadding.height + SidebarMetrics.mac.detailLine,
          "\(line)")
      }
    }

    /// The columns in a sidebar `width` wide whose scroll bar takes no room.
    private static func columns(sidebar width: CGFloat) -> Int {
      SidebarMetrics.mac.chipColumns(rowWidth: width - 2 * SidebarRow.sidebarPadding, scale: 1)
    }

    @Test func theChipNeverHasMoreThan32Columns() {
      #expect(Self.columns(sidebar: 240) == 27)
      #expect(Self.columns(sidebar: 400) == 32)
      #expect(CardContent.phoneChipColumns == 32)
    }

    /// At the default width, where the card's text has 196 pt, and at every other the sidebar can have, a
    /// full line of the chip's columns fits the chip on one line. The
    /// room a scroll bar takes is `SidebarViewsTests.aScrollBarNarrowsTheChip`.
    @Test func theChipIsNeverCutAtTheNewWidth() {
      #expect(Self.textWidth == 196)
      for width in stride(from: WindowColumns.leftRange.lowerBound, through: 400, by: 10) {
        let columns = Self.columns(sidebar: width)
        #expect((24...32).contains(columns), "\(width)")
        let room = Self.textWidth + width - LLA.Metrics.sidebarWidth
        for character in ["W", "@", "i"] {
          let line = String(repeating: character, count: columns)
          #expect(CardContent.chipWrap(line, columns: columns) == [line])
          let free = Self.fitted(SidebarCard.chip(line, lines: [line]))
          #expect(free.width <= room, "\(line) at \(width): \(free.width) in \(room)")
        }
      }
    }

    /// Contents wrapped for different columns are one content, and one face, while the card draws the same.
    @Test func columnsThatChangeNoLineChangeNoContent() {
      func content(_ chip: String?, _ columns: Int) -> CardContent {
        CardContent(ask: "Run it?", chip: chip, columns: columns, buttons: [.review]).keptToItsLines
      }
      let commands = [
        nil, "npm test", "swift test --filter Sidebar", "ab c d", String(repeating: "a", count: 30),
      ]
      for command in commands {
        for columns in 1...32 {
          let kept = content(command, columns)
          let lines = command.flatMap { CardContent.chipWrap($0, columns: columns) }
          #expect(kept.chipLines == lines, "\(command ?? "none") at \(columns)")
          for other in 1...32 {
            let same = lines == command.flatMap { CardContent.chipWrap($0, columns: other) }
            #expect((kept == content(command, other)) == same, "\(command ?? "none"): \(columns), \(other)")
          }
        }
      }
    }

    /// Whatever `CardContent.of` offers Allow once for is drawn whole: the chip draws the rule's own
    /// lines, at most two of at most 24 characters, which joined by one space are the command. Any other
    /// command gets Review, and its chip is cut at two lines.
    @Test func aCommandOfferedAllowOnceIsDrawnUncut() {
      let commands = [
        "npm test", String(repeating: "a", count: 2 * CardContent.chipColumns),
        String(repeating: "a", count: CardContent.chipColumns - 1) + " "
          + String(repeating: "b", count: CardContent.chipColumns),
        "/Users/dev/app/node_modules/.bin/eslint --fix",
        "./scripts/" + String(repeating: "a", count: 35) + ".sh",
        "aaaa-" + String(repeating: "b", count: 26),
        "a\t\t\t\t\t\tb\t\t\t\t\t\tc\t\t\t\t\t\td",
        "echo " + String(repeating: "\u{4F60}\u{597D}", count: 10),
        "ls\u{00A0}-la\u{00A0}" + String(repeating: "b", count: 40),
        "rg --files-with-matches 'TODO' Sources | xargs swift format lint --strict",
      ]
      var offered = 0
      for command in commands {
        let request = RuntimeRequest(
          id: "r", nativeRequestId: "n", threadId: "t", adapterGeneration: 1, kind: .commandApproval,
          payload: ["answerable": true, "request": ["command": .string(command)]],
          createdAt: "2026-12-21T09:00:00.000Z", updatedAt: "2026-12-21T09:00:00.000Z")
        let content = CardContent.of(
          state: .approve, reason: "", requests: [request], runtime: .harness, canAnswer: true, now: Date())
        let name = command.debugDescription
        let drawn = Self.fitted(SidebarCard.chip(command, lines: content.chipLines), width: Self.textWidth)
        guard content.buttons.first == .allowOnce(requestId: "r") else {
          #expect(content.buttons == [.review, .deny(requestId: "r")], "\(name)")
          #expect(content.chipLines == nil, "\(name)")
          #expect(
            drawn.height <= 2 * SidebarMetrics.mac.chipPadding.height + 2 * SidebarMetrics.mac.detailLine,
            "\(name)")
          continue
        }
        offered += 1
        let lines = content.chipLines ?? []
        #expect((1...CardContent.chipLineLimit).contains(lines.count), "\(name)")
        #expect(lines.allSatisfy { $0.count <= CardContent.chipColumns }, "\(name)")
        #expect(lines.joined(separator: " ") == command, "\(name)")
        #expect(
          drawn.height == 2 * SidebarMetrics.mac.chipPadding.height + CGFloat(lines.count)
            * SidebarMetrics.mac.detailLine,
          "\(name)")
        #expect(Self.fitted(SidebarCard.chip(command, lines: lines)).width <= Self.textWidth, "\(name)")
      }
      // "npm test" and the words of 23 and 24 characters; the others have a word longer than a line, a
      // character that is not printable ASCII, or a third line.
      #expect(offered == 2)
    }

    /// Two paths with different heads and one long tail draw the same line; with their tails cut they
    /// would not.
    @Test func theDirectoryIsCutAtItsHead() {
      let tail = "/" + String(repeating: "folder/", count: 30) + "end"
      func drawn(_ head: String) -> [SidebarPixels.RGB] {
        SidebarPixels.opaqueColours(
          of: SidebarCard.directory(String(repeating: head, count: 40) + tail)
            .frame(width: Self.textWidth, alignment: .leading).background(Color.white),
          scheme: .light)
      }
      let x = drawn("x")
      #expect(!x.isEmpty)
      #expect(x == drawn("y"))
      #expect(
        Self.fitted(SidebarCard.directory(tail), width: Self.textWidth).height
          == SidebarMetrics.mac.detailLine)
    }

    @Test func andNMoreAddsOneLine() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      func card(_ more: Int) -> CGFloat {
        Self.height(
          SidebarCard(
            model: model, thread: thread, project: nil, content: Self.command(more: more), edge: .rest))
      }
      #expect(card(2) - card(0) == SidebarMetrics.mac.moreSpacing + SidebarMetrics.mac.detailLine)
      await model.disconnect()
    }

    // MARK: Hide

    private static func choices(_ labels: [String]) -> CardContent {
      CardContent(
        ask: "Pick one",
        buttons: labels.map { CardButton.choice(requestId: "r1", questionId: "q0", label: $0) },
        requestId: "r1")
    }

    /// How wide the buttons are in one row with nothing cut, rounded up to a whole point.
    private static func row(_ buttons: [CardButton]) -> CGFloat {
      fitted(
        CardButtons(
          buttons: buttons.map { DrawnButton(button: $0, disabled: false, progress: false) },
          gap: SidebarMetrics.mac.buttonGap, press: { _ in }
        ).fixedSize()
      ).width
    }

    /// Where the card's text starts and ends, in the column.
    private static let textStart = fillStart + SidebarMetrics.mac.cardPadding
    private static let textEnd = textStart + textWidth

    private static func near(_ value: CGFloat?, _ expected: CGFloat) -> Bool {
      value.map { abs($0 - expected) <= 0.5 } ?? false
    }

    /// The ink of the line of buttons or of Hide whose bottom is `up` pt over the card's padding, from `x`.
    private static func buttonInk(
      _ card: SidebarCard, up: CGFloat = 0, from x: CGFloat = textStart - 4
    ) -> ClosedRange<CGFloat>? {
      let height = SidebarMetrics.mac.buttonHeight
      return SidebarPixels.inkColumns(
        of: inColumn(card),
        in: CGRect(
          x: x, y: Self.height(card) - SidebarMetrics.mac.cardPadding - up - height + 1, width: 226 - x,
          height: height - 2))
    }

    /// "Hide"'s ink, from its text's own start, and its text's width.
    private static func hideInk() throws -> (ink: ClosedRange<CGFloat>, width: CGFloat) {
      let text = Text("Hide").font(LLAFont.sans(SidebarMetrics.mac.buttonSize, weight: .medium))
        .foregroundStyle(LLA.Color.muted).fixedSize()
      let ink = SidebarPixels.inkColumns(
        of: text.frame(width: 60, height: 20, alignment: .leading).background(Color.white),
        in: CGRect(x: 0, y: 0, width: 60, height: 20))
      return (try #require(ink), fitted(text).width)
    }

    @Test func hideSitsAtTheButtonRowsEnd() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let hide = try Self.hideInk()
      let start = Self.textEnd - hide.width
      for content in [Self.command(), CardContent(ask: "Waiting", buttons: [.open])] {
        let card = SidebarCard(model: model, thread: thread, project: nil, content: content, edge: .rest)
        // The buttons from the text's start, whole.
        let buttons = Self.buttonInk(card)
        #expect(Self.near(buttons?.lowerBound, Self.textStart), "\(buttons?.lowerBound ?? -1)")
        // Hide alone past them.
        let ink = Self.buttonInk(card, from: Self.textStart + Self.row(content.buttons) + 1)
        #expect(Self.near(ink?.lowerBound, start + hide.ink.lowerBound), "\(ink?.lowerBound ?? -1)")
        #expect(Self.near(ink?.upperBound, start + hide.ink.upperBound), "\(ink?.upperBound ?? -1)")
      }
      // One line: a card with one button is as tall as one with two.
      func height(_ content: CardContent) -> CGFloat {
        Self.height(SidebarCard(model: model, thread: thread, project: nil, content: content, edge: .rest))
      }
      #expect(height(Self.choices(["Yes", "No"])) == height(Self.choices(["Yes"])))
      await model.disconnect()
    }

    /// Three choices that fill the row leave no room for Hide: they are drawn whole, and Hide is on a line of
    /// its own under them, at the right.
    @Test func hideTakesItsOwnLineUnderThreeChoices() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      Self.route(["r1"], of: thread, in: model)
      let three = Self.choices(["Yes", "No", "Maybe later"])
      let card = SidebarCard(model: model, thread: thread, project: nil, content: three, edge: .rest)
      let one = SidebarCard(
        model: model, thread: thread, project: nil, content: Self.choices(["Yes"]), edge: .rest)
      let line = SidebarMetrics.mac.buttonGap + SidebarMetrics.mac.buttonHeight
      #expect(Self.height(card) - Self.height(one) == line)
      let row = Self.row(three.buttons)
      #expect(row <= Self.textWidth)
      // A capsule's fill is too faint for `inkColumns`: its first and last points are read.
      let y = Self.height(card) - SidebarMetrics.mac.cardPadding - line - SidebarMetrics.mac.buttonHeight / 2
      let raised = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .light)
      for (x, fill) in [
        (Self.textStart + 1, raised), (Self.textStart + row - 2, raised),
        (Self.textStart + row + 1, SidebarPixels.RGB(LLA.Palette.bg, .light)),
      ] {
        #expect(
          SidebarPixels.rgb(of: Self.inColumn(card), at: CGPoint(x: x, y: y), scheme: .light) == fill, "\(x)")
      }
      let hide = try Self.hideInk()
      let start = Self.textEnd - hide.width
      let ink = Self.buttonInk(card)
      #expect(Self.near(ink?.lowerBound, start + hide.ink.lowerBound), "\(ink?.lowerBound ?? -1)")
      #expect(Self.near(ink?.upperBound, start + hide.ink.upperBound), "\(ink?.upperBound ?? -1)")
      await model.disconnect()
    }

    /// The press that draws a spinner in its button never sends Hide to another line, at any width the
    /// sidebar can have.
    @Test func pressingNeverMovesHideToAnotherLine() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      Self.route(["r1"], of: thread, in: model)
      for content in [Self.command(), Self.choices(["Staging", "Production"])] {
        var heights: Set<CGFloat> = []
        for width in stride(from: WindowColumns.leftRange.lowerBound, through: 300, by: 4) {
          func height(pressed: CardButton?) -> CGFloat {
            model.answerStates["r1"] = pressed == nil ? nil : .waiting
            return Self.fitted(
              SidebarCard(
                model: model, thread: thread, project: nil, content: content, pressed: pressed, edge: .rest
              )
              .padding(.horizontal, SidebarRow.sidebarPadding), width: width
            ).height
          }
          let still = height(pressed: nil)
          heights.insert(still)
          for pressed in content.buttons {
            #expect(height(pressed: pressed) == still, "\(pressed.title) at \(width)")
          }
        }
        // Both arrangements are among those widths.
        #expect(heights.count == 2, "\(heights)")
      }
      await model.disconnect()
    }

    /// Hosts `card`, clicks its Hide and waits for the card to be hidden.
    private static func hides(
      _ card: SidebarCard, of thread: ConversationThread, in model: WorkspaceModel
    ) async throws {
      let height = Self.height(card)
      let screen = HostedScreen(inColumn(card), size: CGSize(width: 240, height: height))
      defer { screen.close() }
      try await screen.until("the card") { screen.has("thread-card") }
      let threads = model.threads
      #expect(!model.isCardDismissed(thread))
      screen.click(
        at: CGPoint(
          x: textEnd - 10,
          y: height - SidebarMetrics.mac.cardPadding - SidebarMetrics.mac.buttonHeight / 2))
      try await screen.until("the hidden card, or the thread") {
        model.isCardDismissed(thread) || model.selectedThreadId != nil
      }
      #expect(model.isCardDismissed(thread) && model.selectedThreadId == nil)
      #expect(model.threads == threads)
    }

    @Test func hideHidesTheCard() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      Self.route(["r1"], of: thread, in: model)
      try await Self.hides(
        SidebarCard(model: model, thread: thread, project: nil, content: Self.command(), edge: .rest),
        of: thread, in: model)
      #expect(model.answerStates["r1"] == nil)
      await model.disconnect()
    }

    /// While the list holds the answers, and on a card whose answer is on its way with its answer buttons
    /// disabled, Hide still hides.
    @Test(arguments: [true, false]) func hideIsNeverHeld(_ held: Bool) async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      Self.route(["r1"], of: thread, in: model)
      let content = Self.command()
      if !held { model.answerStates["r1"] = .waiting }
      for button in content.buttons { #expect(SidebarCard.disables(button, model: model, held: held)) }
      try await Self.hides(
        SidebarCard(
          model: model, thread: thread, project: nil, content: content,
          pressed: held ? nil : .allowOnce(requestId: "r1"), edge: .rest, answersHeld: held),
        of: thread, in: model)
      await model.disconnect()
    }

    /// Deny is a secondary capsule: no pixel near `danger` in either appearance, and in light its fill is
    /// `surfaceRaised`.
    @Test func denyIsNotDrawnInTheDangerColour() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      #expect(!CardButton.deny(requestId: "r1").isPrimary)
      for scheme in [ColorScheme.light, .dark] {
        let danger = SidebarPixels.RGB(LLA.Palette.danger, scheme)
        let colours = SidebarPixels.opaqueColours(
          of: Self.inColumn(
            SidebarCard(model: model, thread: thread, project: nil, content: Self.command(), edge: .rest)),
          scheme: scheme)
        #expect(!colours.isEmpty)
        #expect(!colours.contains { $0.distance(to: danger) <= 24 }, "\(scheme)")
        let deny = SidebarCard.capsule(.deny(requestId: "r1"), progress: false)
        if scheme == .light {
          #expect(
            SidebarPixels.rgb(
              of: deny, at: CGPoint(x: 3, y: SidebarMetrics.mac.buttonHeight / 2), scheme: scheme)
              == SidebarPixels.RGB(LLA.Palette.surfaceRaised, scheme))
        }
      }
      await model.disconnect()
    }

    /// A secondary capsule reads as raised from the card in both appearances: its fill, sampled inside
    /// its leading end, differs from the card's fill beside it on the same line. In light it is
    /// `surfaceRaised` on a `bg` card; in dark ink at 10% on a `surfaceRaised` card.
    @Test func aSecondaryCapsuleStandsOffTheCard() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      #expect(SidebarCard.secondaryFillDark == 0.1)
      Self.route(["r1"], of: thread, in: model)
      let content = CardContent(ask: "Change files", buttons: [.deny(requestId: "r1")], requestId: "r1")
      let card = SidebarCard(model: model, thread: thread, project: nil, content: content, edge: .rest)
      let y = Self.height(card) - SidebarMetrics.mac.cardPadding - SidebarMetrics.mac.buttonHeight / 2
      // The button row starts at the card's x 12 and its padding.
      let start =
        Self.fillStart + SidebarMetrics.mac.cardPadding
      for (scheme, cardFill) in [(ColorScheme.light, LLA.Palette.bg), (.dark, LLA.Palette.surfaceRaised)] {
        let drawn = Self.inColumn(card)
        let capsule = try #require(
          SidebarPixels.rgb(of: drawn, at: CGPoint(x: start + 4, y: y), scheme: scheme))
        let beside = try #require(SidebarPixels.rgb(of: drawn, at: CGPoint(x: 150, y: y), scheme: scheme))
        #expect(beside == SidebarPixels.RGB(cardFill, scheme), "\(scheme)")
        #expect(capsule.distance(to: beside) >= 8, "\(scheme): capsule \(capsule), card \(beside)")
        if scheme == .light {
          #expect(capsule == SidebarPixels.RGB(LLA.Palette.surfaceRaised, .light))
        }
      }
      await model.disconnect()
    }

    /// An answer button is disabled unless its request can be answered now: while the request's answer
    /// is on its way, while the model is busy, and for a request the model cannot route. Open, Review
    /// and Answer never are. The pressed button draws a progress indicator before its title.
    @Test func aWaitingAnswerDisablesTheButtonsAndShowsProgress() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      Self.route(["r1", "r2"], of: thread, in: model)
      let answers: [CardButton] = [
        .allowOnce(requestId: "r1"), .deny(requestId: "r1"),
        .choice(requestId: "r1", questionId: "q", label: "Yes"),
      ]
      for button in answers + [.open, .review, .answer] {
        #expect(!SidebarCard.disables(button, model: model), "\(button)")
      }
      // A request the model has no routing identity for cannot be answered.
      #expect(SidebarCard.disables(.allowOnce(requestId: "r9"), model: model))
      model.answerStates["r1"] = .waiting
      for button in answers { #expect(SidebarCard.disables(button, model: model), "\(button)") }
      for button in [CardButton.open, .review, .answer] {
        #expect(!SidebarCard.disables(button, model: model), "\(button)")
      }
      // Another request's answer leaves these alone.
      #expect(!SidebarCard.disables(.allowOnce(requestId: "r2"), model: model))
      let still = Self.fitted(SidebarCard.capsule(.allowOnce(requestId: "r1"), progress: false))
      let busy = Self.fitted(SidebarCard.capsule(.allowOnce(requestId: "r1"), progress: true))
      #expect(busy.width - still.width == CardCapsule.macSpinnerRoom)
      #expect(busy.height == SidebarMetrics.mac.buttonHeight)
      await model.disconnect()
    }

    /// While the list holds the answers the answer buttons are disabled, whatever the model says, and
    /// Open, Review and Answer are not.
    @Test func aHeldCardDisablesItsAnswersAndNotTheButtonsThatOpen() async throws {
      let model = try await ListFixture.model()
      let answers: [CardButton] = [
        .allowOnce(requestId: "r1"), .deny(requestId: "r1"),
        .choice(requestId: "r1", questionId: "q", label: "Yes"),
      ]
      for button in answers { #expect(SidebarCard.disables(button, model: model, held: true), "\(button)") }
      for button in [CardButton.open, .review, .answer] {
        #expect(!SidebarCard.disables(button, model: model, held: true), "\(button)")
      }
      await model.disconnect()
    }

    /// The card's content is clipped to its shape, and its fill, shadows and edge are not: in light the
    /// shadow is drawn just outside both sides of the shape, and the fill reaches both sides of it.
    @Test func theClipLeavesTheFillAndTheShadowsWhole() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let card = SidebarCard(model: model, thread: thread, project: nil, content: Self.command(), edge: .rest)
      let middle = Self.height(card) / 2
      let drawn = Self.inColumn(card)
      for x in [10.5, 228.25] as [CGFloat] {
        let shadow = SidebarPixels.maxAlpha(
          of: drawn, in: CGRect(x: x, y: middle - 4, width: 1.25, height: 8), scheme: .light)
        #expect(shadow > 0, "\(x)")
        #expect(shadow < 0.5, "\(x)")
      }
      let fill = SidebarPixels.RGB(LLA.Palette.bg, .light)
      #expect(SidebarPixels.rgb(of: drawn, at: CGPoint(x: 13.5, y: middle), scheme: .light) == fill)
      #expect(SidebarPixels.rgb(of: drawn, at: CGPoint(x: 226.5, y: middle), scheme: .light) == fill)
      await model.disconnect()
    }

    /// A click on an answer button the card holds does nothing: it does not fall through to the card,
    /// whose own click opens the thread. A click on the same button when it is live starts the answer,
    /// and a click on the card's title opens the thread.
    @Test func aClickOnAHeldAnswerDoesNotOpenTheThread() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      Self.route(["r1"], of: thread, in: model)
      func screen(held: Bool) -> HostedScreen {
        let card = SidebarCard(
          model: model, thread: thread, project: nil, content: Self.command(), edge: .rest, answersHeld: held)
        return HostedScreen(Self.inColumn(card), size: CGSize(width: 240, height: Self.height(card)))
      }
      // The first button: its leading edge is the title's, and its line is the card's last.
      let button = CGPoint(
        x: SidebarRow.sidebarPadding + SidebarMetrics.mac.cardPadding + 20,
        y: Self.height(
          SidebarCard(model: model, thread: thread, project: nil, content: Self.command(), edge: .rest))
          - SidebarMetrics.mac.cardPadding - SidebarMetrics.mac.buttonHeight / 2)
      let title = CGPoint(x: button.x, y: SidebarMetrics.mac.cardPadding + SidebarMetrics.mac.headerLine / 2)

      let held = screen(held: true)
      try await held.until("the card") { held.has("thread-card") }
      held.click(at: button)
      // Long enough for a click that got through to have opened the thread or started an answer.
      var turns = 0
      try await held.until("the click to settle") {
        turns += 1
        return turns > 40
      }
      #expect(model.selectedThreadId == nil)
      #expect(model.answerStates["r1"] == nil)
      // The card itself still takes a click after its button took one.
      held.click(at: title)
      try await held.until("the thread, after a held click") { model.selectedThreadId == thread.id }
      model.selectedThreadId = nil
      held.close()

      // The same for a button disabled while its own answer is on its way, with its spinner.
      model.answerStates["r1"] = .waiting
      let waiting = HostedScreen(
        Self.inColumn(
          SidebarCard(
            model: model, thread: thread, project: nil, content: Self.command(),
            pressed: .allowOnce(requestId: "r1"), edge: .rest)),
        size: CGSize(
          width: 240, height: button.y + SidebarMetrics.mac.cardPadding + SidebarMetrics.mac.buttonHeight / 2)
      )
      try await waiting.until("the card") { waiting.has("thread-card") }
      waiting.click(at: button)
      turns = 0
      try await waiting.until("the click to settle") {
        turns += 1
        return turns > 40
      }
      #expect(model.selectedThreadId == nil)
      waiting.click(at: title)
      try await waiting.until("the thread, after a waiting click") { model.selectedThreadId == thread.id }
      model.selectedThreadId = nil
      waiting.close()
      model.answerStates["r1"] = nil

      let live = screen(held: false)
      try await live.until("the card") { live.has("thread-card") }
      live.click(at: button)
      try await live.until("the answer") { model.answerStates["r1"] != nil }
      #expect(model.selectedThreadId == nil)
      live.click(at: title)
      try await live.until("the thread") { model.selectedThreadId == thread.id }
      live.close()

      // Between the directory and the buttons is the card: a click there opens the thread, held or not.
      for held in [true, false] {
        model.selectedThreadId = nil
        let card = screen(held: held)
        try await card.until("the card") { card.has("thread-card") }
        card.click(at: CGPoint(x: button.x, y: button.y - SidebarMetrics.mac.buttonHeight / 2 - 4))
        try await card.until("the thread, held \(held)") { model.selectedThreadId == thread.id }
        card.close()
      }
      await model.disconnect()
    }

    /// A click on the card's words opens the thread after the card's content has been replaced, as it
    /// does before: the new content is as much the card as the old.
    @Test func aClickOnReplacedContentOpensTheThread() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      Self.route(["r1"], of: thread, in: model)
      let shown = ShownContent(.fallback(reason: "Waiting for your approval"))
      let screen = HostedScreen(
        ContentProbe(model: model, thread: thread, shown: shown)
          .padding(.horizontal, SidebarRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth),
        size: CGSize(width: 240, height: 200))
      defer { screen.close() }
      try await screen.until("the card") { screen.has("thread-card") }
      shown.content = Self.command()
      try await screen.until("the command") { screen.label("thread-card")?.contains("npm test") == true }
      // The ask's line, under the header.
      let ask = CGPoint(
        x: SidebarRow.sidebarPadding + SidebarMetrics.mac.cardPadding + 20,
        y: SidebarMetrics.mac.cardPadding + SidebarMetrics.mac.headerLine + SidebarMetrics.mac.askSpacing
          + SidebarMetrics.mac.askLine / 2)
      var turns = 0
      try await screen.until("the new content to settle") {
        turns += 1
        return turns > 60
      }
      screen.click(at: ask)
      try await screen.until("the thread") { model.selectedThreadId == thread.id }
      await model.disconnect()
    }

    /// A card on its way out is drawn again with no content when the list is (the list holds content
    /// only for the cards it has now). It keeps the face it had: it never falls back to the list's
    /// status words and Open while it leaves.
    @Test func aCardGivenNoContentKeepsTheFaceItHad() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let given = FaceGiven()
      let host = NSHostingView(
        rootView: FaceProbe(model: model, thread: thread, given: given, content: Self.command())
          .padding(.horizontal, SidebarRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth))
      func height() -> CGFloat {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
      }
      // A card that never had content draws the fallback.
      let fallback = Self.height(SidebarCard(model: model, thread: thread, project: nil, edge: .rest))
      #expect(
        fallback
          == Self.height(
            SidebarCard(
              model: model, thread: thread, project: nil,
              content: .fallback(reason: model.reasonLine(for: thread)), edge: .rest)))
      let face = height()
      #expect(face > fallback)
      given.content = false
      #expect(height() == face)
      given.content = true
      #expect(height() == face)
      await model.disconnect()
    }

    /// A card's content is one value the card can key a view by, so a change of content replaces the
    /// view that draws it: equal contents are the same key, and any difference is another.
    @Test func aCardsContentIsItsViewsKey() {
      let one = Self.command()
      #expect(one.hashValue == Self.command().hashValue)
      let others = [
        Self.command(ask: "Run them?"), Self.command(chip: "npm run build"), Self.command(directory: "/tmp"),
        Self.command(more: 1), Self.command(buttons: [.review, .deny(requestId: "r1")]),
        Self.command(buttons: [.allowOnce(requestId: "r2"), .deny(requestId: "r2")]),
      ]
      #expect(Set(others + [one]).count == others.count + 1)
    }

    /// A refusal adds its words, 6 pt under the buttons: given to the card, or from the model's answer
    /// state for the card's request. A waiting answer on the Mac draws no words. The words take up to
    /// four lines, so a refusal's advice is not cut where it starts.
    @Test func aRefusalIsDrawnUnderTheButtons() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      func card(_ refusal: ControlState? = nil) -> CGFloat {
        Self.height(
          SidebarCard(
            model: model, thread: thread, project: nil, content: Self.command(), refusal: refusal, edge: .rest
          ))
      }
      func lines(_ words: String) -> CGFloat {
        let text = Text(words).font(LLAFont.sans(SidebarMetrics.mac.detailSize, relativeTo: .caption2))
          .lineHeight(.exact(points: SidebarMetrics.mac.detailLine)).fixedSize(
            horizontal: false, vertical: true)
        return Self.fitted(text, width: Self.textWidth).height / SidebarMetrics.mac.detailLine
      }
      let plain = card()
      let line = SidebarMetrics.mac.refusalSpacing + SidebarMetrics.mac.detailLine
      #expect(SidebarCard.refusalLines == 4)
      #expect(card(.failed("The runtime refused the answer.")) - plain == line)
      #expect(card(.notConfirmed) - plain > line)
      // A real refusal, with its advice: whole, in the three or four lines it takes.
      let advice =
        "A turn is still reconciling on this thread. Wait for it to finish or stop it first. [protocol_invalid]"
      #expect((3...4).contains(lines(advice)))
      #expect(
        card(.failed(advice)) - plain == SidebarMetrics.mac.refusalSpacing + lines(advice)
          * SidebarMetrics.mac.detailLine)
      // Longer than four lines stops at four.
      let long = String(repeating: "The runtime refused the answer and said why at length. ", count: 6)
      #expect(lines(long) > 4)
      #expect(
        card(.failed(long)) - plain == SidebarMetrics.mac.refusalSpacing + 4 * SidebarMetrics.mac.detailLine)
      model.answerStates["r1"] = .waiting
      #expect(card() == plain)
      model.answerStates["r1"] = .failed("The runtime refused the answer.")
      #expect(card() - plain == line)
      await model.disconnect()
    }

    /// A question whose choices are on the card is drawn whole; any other ask stops at three lines.
    @Test func aQuestionWithItsChoicesIsDrawnWhole() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let question =
        "Should the migration keep the old column for one more release, or should it be dropped now, with mirrors rebuilt?"
      #expect(question.count <= CardContent.choiceQuestionLimit)
      let choices = ["Keep it", "Drop it"].map {
        CardButton.choice(requestId: "r1", questionId: "q", label: $0)
      }
      func card(whole: Bool) -> CGFloat {
        var content = CardContent(ask: question, buttons: choices, requestId: "r1")
        content.askWhole = whole
        return Self.height(
          SidebarCard(model: model, thread: thread, project: nil, content: content, edge: .rest))
      }
      let text = Text(question).font(LLAFont.sans(11.5, relativeTo: .caption))
        .lineHeight(.exact(points: SidebarMetrics.mac.askLine)).fixedSize(horizontal: false, vertical: true)
      let lines = Self.fitted(text, width: Self.textWidth).height / SidebarMetrics.mac.askLine
      #expect(lines > 3)
      let rest =
        2 * SidebarMetrics.mac.cardPadding + SidebarMetrics.mac.headerLine + SidebarMetrics.mac.askSpacing
        + SidebarMetrics.mac.buttonsSpacing + SidebarMetrics.mac.buttonHeight
      #expect(card(whole: true) == rest + lines * SidebarMetrics.mac.askLine)
      #expect(card(whole: false) == rest + 3 * SidebarMetrics.mac.askLine)
      await model.disconnect()
    }

    /// The refusal's full words are in the card's label, however many lines the card draws.
    @Test func theCardSpeaksARefusalInFull() {
      let long = String(repeating: "The runtime refused the answer and said why at length. ", count: 6)
      let label = SidebarCard.accessibilityLabel(
        "Thread", reason: "Waiting for your approval", content: Self.command(), refusal: .failed(long))
      #expect(label.hasSuffix(long))
    }

    @Test func theCardSpeaksItsCommandAndOffersItsButtonsAsActions() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let screen = HostedScreen(
        Self.inColumn(
          SidebarCard(
            model: model, thread: thread, project: nil, content: Self.command(more: 2),
            refusal: .failed("Refused."), edge: .rest)),
        size: CGSize(width: 240, height: 220))
      defer { screen.close() }
      try await screen.until("the card") { screen.has("thread-card") }
      let card = try #require(screen.element("thread-card"))
      let label = SidebarRow.accessibilityLabel(model: model, thread: thread)
      #expect(card.label == "\(label), Run the tests?, npm test, in /Users/dev/app, and 2 more, Refused.")
      #expect(card.customActions.map(\.name) == ["Allow once", "Deny", "Hide card"])
      #expect(card.children.isEmpty)
      await model.disconnect()
    }

    @Test func noCardButtonUsesTheThreadCardsIdentifiers() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let contents = [
        Self.command(),
        CardContent(ask: "Change files", buttons: [.review, .deny(requestId: "r1")], requestId: "r1"),
        CardContent(
          ask: "Pick", buttons: [.choice(requestId: "r1", questionId: "q", label: "Yes")], requestId: "r1"),
      ]
      for content in contents {
        let screen = HostedScreen(
          Self.inColumn(
            SidebarCard(model: model, thread: thread, project: nil, content: content, edge: .rest)),
          size: CGSize(width: 240, height: 200))
        defer { screen.close() }
        try await screen.until("the card") { screen.has("thread-card") }
        let ids = Set(screen.elements.compactMap(\.identifier))
        #expect(ids.isDisjoint(with: ["allow-once", "allow-wider", "deny"]), "\(ids)")
      }
      await model.disconnect()
    }
  }

  /// The content `ContentProbe` gives its card.
  @MainActor @Observable private final class ShownContent {
    var content: CardContent
    init(_ content: CardContent) { self.content = content }
  }

  /// A card whose content a test changes while it is on screen.
  private struct ContentProbe: View {
    let model: WorkspaceModel
    let thread: ConversationThread
    let shown: ShownContent

    var body: some View {
      SidebarCard(model: model, thread: thread, project: nil, content: shown.content, edge: .rest)
        .animation(.easeOut(duration: 0.05), value: shown.content)
    }
  }

  /// Whether `FaceProbe` gives its card content.
  @MainActor @Observable private final class FaceGiven {
    var content = true
  }

  /// A card drawn with content or, when `given` says so, with none, as the list draws one that left.
  private struct FaceProbe: View {
    let model: WorkspaceModel
    let thread: ConversationThread
    let given: FaceGiven
    let content: CardContent

    var body: some View {
      SidebarCard(
        model: model, thread: thread, project: nil, content: given.content ? content : nil, edge: .rest)
    }
  }
#endif
