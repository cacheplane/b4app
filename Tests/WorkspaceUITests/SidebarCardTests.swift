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
      let card = Self.inColumn(SidebarCard(model: model, thread: thread, project: nil))
      let middle = Self.height(SidebarCard(model: model, thread: thread, project: nil)) / 2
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
      let short = Self.height(SidebarCard(model: model, thread: thread, project: nil))
      thread.title = String(repeating: "Approve the migration ", count: 4).prefix(80).description
      #expect(thread.title.count == 80)
      #expect(Self.height(SidebarCard(model: model, thread: thread, project: nil)) == short)
      await model.disconnect()
    }

    /// Three 16 pt lines of ask at most, between the header and the 24 pt button.
    @Test func aLongAskStopsAtThreeLines() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let reason = String(repeating: "The agent wants to run the migration again. ", count: 10)
      #expect(reason.count >= 400)
      let card = SidebarCard(model: model, thread: thread, project: nil, content: .fallback(reason: reason))
      let expected =
        2 * 11 + SidebarCard.headerHeight + SidebarCard.askSpacing + 3 * 16 + SidebarCard.buttonsSpacing + 24
      #expect(Self.height(card) == expected)
      await model.disconnect()
    }

    @Test func aProjectLineAddsOneLine() async throws {
      let model = try await ListFixture.model()
      let thread = try #require(model.threads.first { $0.id == "asks" })
      let without = Self.height(SidebarCard(model: model, thread: thread, project: nil))
      let with = Self.height(SidebarCard(model: model, thread: thread, project: "hub"))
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

    /// One element: the row's label then the ask, Open and Hide card as its actions, the × not an
    /// element of its own.
    @Test func theCardSpeaksItsLabelThenItsAsk() async throws {
      let model = try await ListFixture.model(extra: [ListFixture.approving])
      for id in ["approving", "asks", "failed"] {
        let thread = try #require(model.threads.first { $0.id == id })
        let screen = HostedScreen(
          Self.inColumn(SidebarCard(model: model, thread: thread, project: nil)),
          size: CGSize(width: 240, height: 140))
        defer { screen.close() }
        try await screen.until("the card") { screen.has("thread-card") }
        let card = try #require(screen.element("thread-card"))
        let ask = model.reasonLine(for: thread)
        #expect(
          card.label == "\(ThreadRow.accessibilityLabel(model: model, thread: thread)), \(ask)", "\(id)")
        #expect(card.customActions.map(\.name) == ["Open", "Hide card"], "\(id)")
        #expect(card.children.isEmpty, "\(id)")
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
          of: Self.inColumn(SidebarCard(model: model, thread: thread, project: "hub")), scheme: scheme)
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
          of: Self.inColumn(SidebarCard(model: model, thread: thread, project: nil)), at: point,
          scheme: scheme)
        model.selectedThreadId = thread.id
        let selected = SidebarPixels.rgb(
          of: Self.inColumn(SidebarCard(model: model, thread: thread, project: nil)), at: point,
          scheme: scheme)
        #expect(rest != nil, "\(scheme)")
        #expect(selected != nil, "\(scheme)")
        #expect(selected != rest, "\(scheme)")
      }
      await model.disconnect()
    }
  }
#endif
