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
      card.padding(.horizontal, ThreadRow.sidebarPadding).frame(width: LLA.Metrics.sidebarWidth)
    }

    private static func height(_ card: SidebarCard) -> CGFloat {
      let host = NSHostingView(rootView: inColumn(card))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.height
    }

    @Test func theNumbers() {
      #expect(SidebarCard.radius == 10)
      #expect(SidebarCard.padding == 11)
      #expect(SidebarCard.gap == 6)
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
        2 * 11 + SidebarCard.headerHeight + SidebarCard.askSpacing + 3 * 16 + SidebarCard.buttonsSpacing + 24
      #expect(Self.height(card) == expected)
      await model.disconnect()
    }

    @Test func aProjectLineAddsOneLine() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let without = Self.height(SidebarCard(model: model, thread: thread, project: nil, edge: .rest))
      let with = Self.height(SidebarCard(model: model, thread: thread, project: "hub", edge: .rest))
      #expect(with - without == SidebarCard.projectLine + SidebarCard.projectSpacing)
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
        let label = ThreadRow.accessibilityLabel(model: model, thread: thread)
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
      #expect(Reveal.sideReach == ThreadRow.sidebarPadding)
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let full = Self.height(SidebarCard(model: model, thread: thread, project: nil, edge: .rest))
      let opening = SidebarCard(model: model, thread: thread, project: nil, edge: .rest)
        .modifier(Reveal(fraction: 0.5))
        .padding(.horizontal, ThreadRow.sidebarPadding)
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
      let point = CGPoint(x: 12, y: SidebarCard.padding + SidebarCard.headerHeight / 2)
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
  }
#endif
