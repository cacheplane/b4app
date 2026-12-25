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
    /// A card as the sidebar draws it: the column's 10 pt padding around it, 240 pt wide.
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
      #expect(SidebarMetrics.mac.cardPadding == 11)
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

    /// In dark, where it casts no shadow: the fill is `surfaceRaised` just inside x 8 and x 232, and
    /// nothing is drawn just outside them.
    @Test func aCardFillsTheSidebarsColumn() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let card = Self.inColumn(SidebarCard(model: model, thread: thread, project: nil, edge: .rest))
      let middle = Self.height(SidebarCard(model: model, thread: thread, project: nil, edge: .rest)) / 2
      let fill = SidebarPixels.RGB(LLA.Palette.surfaceRaised, .dark)
      #expect(SidebarPixels.rgb(of: card, at: CGPoint(x: 9, y: middle), scheme: .dark) == fill)
      #expect(SidebarPixels.rgb(of: card, at: CGPoint(x: 231, y: middle), scheme: .dark) == fill)
      let outside = { (x: CGFloat) in
        SidebarPixels.maxAlpha(
          of: card, in: CGRect(x: x, y: middle - 4, width: 0.75, height: 8), scheme: .dark)
      }
      #expect(outside(7) == 0)
      #expect(outside(232.25) == 0)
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
        2 * 11 + SidebarMetrics.mac.headerLine + SidebarMetrics.mac.askSpacing + 3 * 16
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

    /// The × and the "Hide card" action both call `SidebarCard.hide`.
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
    /// actions, the × not an element of its own.
    @Test func theCardSpeaksItsLabelThenItsAsk() async throws {
      let model = try await ListFixture.model(extra: [ListFixture.approving])
      let ask = "Run the migration against staging?"
      for id in ["approving", "asks", "failed"] {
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

    /// At the hold the edge is one line: ink at 32% over the card's fill in light, 37% in dark (the
    /// design's ceiling), not the rest line with the attention line stacked on it; at rest it is the
    /// rest line alone. Read one device pixel inside the card's leading edge, halfway down.
    @Test func theHeldEdgeIsOneLineAtTheDesignsStrength() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let middle = Self.height(SidebarCard(model: model, thread: thread, project: nil, edge: .rest)) / 2
      // x 8 is the card's edge; at 4x its first device pixel is 8 to 8.25.
      let edge = CGPoint(x: 8.1, y: middle)
      func over(_ fill: SidebarPixels.RGB, _ line: SidebarPixels.RGB, _ alpha: Double) -> SidebarPixels.RGB {
        func mix(_ a: Int, _ b: Int) -> Int { Int((Double(a) * (1 - alpha) + Double(b) * alpha).rounded()) }
        return SidebarPixels.RGB(
          red: mix(fill.red, line.red), green: mix(fill.green, line.green), blue: mix(fill.blue, line.blue))
      }
      let cases: [(ColorScheme, LLA.Dynamic, Double)] = [
        (.light, LLA.Palette.bg, 0.32), (.dark, LLA.Palette.surfaceRaised, 0.37),
      ]
      for (scheme, fill, strength) in cases {
        let held = CalloutEdgeFrame(offset: 0, line: strength, shadow: 1, light: 0, head: 0)
        let drawn = try #require(
          SidebarPixels.rgb(
            of: Self.inColumn(SidebarCard(model: model, thread: thread, project: nil, edge: held)), at: edge,
            scheme: scheme))
        let expected = over(
          SidebarPixels.RGB(fill, scheme), SidebarPixels.RGB(LLA.Palette.ink, scheme), strength)
        #expect(drawn.distance(to: expected) <= 3, "\(scheme): drew \(drawn), expected \(expected)")
        // At rest, the rest line alone: black 10% in light, white 10% in dark.
        let rest = try #require(
          SidebarPixels.rgb(
            of: Self.inColumn(SidebarCard(model: model, thread: thread, project: nil, edge: .rest)), at: edge,
            scheme: scheme))
        let restLine =
          scheme == .dark
          ? SidebarPixels.RGB(red: 255, green: 255, blue: 255) : .init(red: 0, green: 0, blue: 0)
        let restExpected = over(SidebarPixels.RGB(fill, scheme), restLine, 0.1)
        #expect(
          rest.distance(to: restExpected) <= 3, "\(scheme) at rest: drew \(rest), expected \(restExpected)")
      }
      await model.disconnect()
    }

    /// Half open, as it enters or leaves the list: the card keeps its fill at x 8 and x 232 (its sides
    /// reach 2 pt past its frame), and only its bottom is cut where the reveal has reached.
    @Test func aCardPartWayOpenKeepsItsSides() async throws {
      // The reveal's clip reaches to the sidebar's gutter sideways.
      #expect(Reveal.sideReach == SidebarRow.sidebarPadding)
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
          SidebarPixels.rgb(of: opening, at: CGPoint(x: 8.5, y: y), scheme: scheme) == expected, "\(scheme)")
        #expect(
          SidebarPixels.rgb(of: opening, at: CGPoint(x: 231.5, y: y), scheme: scheme) == expected, "\(scheme)"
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

    /// Just inside the card's leading edge, beside the header line, clear of the mark: the selected
    /// thread's card draws a different colour there than a card at rest, in both appearances.
    @Test func theSelectedCardIsDrawnSelected() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let point = CGPoint(x: 12, y: SidebarMetrics.mac.cardPadding + SidebarMetrics.mac.headerLine / 2)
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

    /// The card's fill starts at x 8: the sidebar's padding, less what the fill reaches past it.
    private static let fillStart = SidebarRow.sidebarPadding + SidebarMetrics.mac.fillPadding

    /// The width the text under the header has in the sidebar's fixed 240 pt column: the card's fill
    /// from x 8 to 232, less its padding and the indent under the title.
    private static let textWidth =
      LLA.Metrics.sidebarWidth - 2 * fillStart - 2 * SidebarMetrics.mac.cardPadding
      - (SidebarMetrics.mac.markSlot + SidebarMetrics.mac.markGap)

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
      #expect(Self.columns(sidebar: 240) == 25)
      #expect(Self.columns(sidebar: 400) == 32)
      #expect(CardContent.phoneChipColumns == 32)
    }

    /// At every width the sidebar can have, a full line of the chip's columns fits the chip on one line. The
    /// room a scroll bar takes is `SidebarViewsTests.aScrollBarNarrowsTheChip`.
    @Test func noChipLineIsCutAtAnyWidth() {
      for width in stride(from: WindowColumns.leftRange.lowerBound, through: 400, by: 10) {
        let columns = Self.columns(sidebar: width)
        #expect((20...32).contains(columns), "\(width)")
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

    /// Each set of choices fits the card's width in one row, and the card is as tall as with one button.
    @Test func twoAndThreeChoicesFitOnOneRow() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let one = Self.height(
        SidebarCard(
          model: model, thread: thread, project: nil, content: CardContent(ask: "Pick one", buttons: [.open]),
          edge: .rest))
      for labels in [["Staging", "Production"], ["Yes", "No", "Maybe later"]] {
        let buttons = labels.map { CardButton.choice(requestId: "r1", questionId: "q0", label: $0) }
        let widths = buttons.map { Self.fitted(SidebarCard.capsule($0, progress: false)).width }
        let row = widths.reduce(0, +) + CGFloat(buttons.count - 1) * SidebarMetrics.mac.buttonGap
        #expect(row <= Self.textWidth, "\(labels): \(row)")
        let content = CardContent(ask: "Pick one", buttons: buttons, requestId: "r1")
        #expect(
          Self.height(SidebarCard(model: model, thread: thread, project: nil, content: content, edge: .rest))
            == one, "\(labels)")
      }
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
      // The button row starts at the card's x 8, its padding and the indent.
      let start =
        Self.fillStart + SidebarMetrics.mac.cardPadding
        + (SidebarMetrics.mac.markSlot + SidebarMetrics.mac.markGap)
      for (scheme, cardFill) in [(ColorScheme.light, LLA.Palette.bg), (.dark, LLA.Palette.surfaceRaised)] {
        let drawn = Self.inColumn(card)
        let capsule = try #require(
          SidebarPixels.rgb(of: drawn, at: CGPoint(x: start + 4, y: y), scheme: scheme))
        let beside = try #require(SidebarPixels.rgb(of: drawn, at: CGPoint(x: 200, y: y), scheme: scheme))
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
      #expect(busy.width > still.width)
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
      for x in [6.5, 232.25] as [CGFloat] {
        let shadow = SidebarPixels.maxAlpha(
          of: drawn, in: CGRect(x: x, y: middle - 4, width: 1.25, height: 8), scheme: .light)
        #expect(shadow > 0, "\(x)")
        #expect(shadow < 0.5, "\(x)")
      }
      let fill = SidebarPixels.RGB(LLA.Palette.bg, .light)
      #expect(SidebarPixels.rgb(of: drawn, at: CGPoint(x: 9.5, y: middle), scheme: .light) == fill)
      #expect(SidebarPixels.rgb(of: drawn, at: CGPoint(x: 230.5, y: middle), scheme: .light) == fill)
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
        x: SidebarRow.sidebarPadding + SidebarMetrics.mac.cardPadding
          + (SidebarMetrics.mac.markSlot + SidebarMetrics.mac.markGap) + 20,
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
        x: SidebarRow.sidebarPadding + SidebarMetrics.mac.cardPadding
          + (SidebarMetrics.mac.markSlot + SidebarMetrics.mac.markGap) + 20,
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
        "Should the migration keep the old column for one more release, or drop it now and rebuild the mirror?"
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
