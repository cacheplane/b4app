#if os(iOS)
  import SwiftUI
  import WorkspaceProtocol

  /// The phone's thread list as the rows of a `List` section: the error line, the count tiles, then
  /// `SidebarLayout`'s items, which the Mac's `SidebarList` draws too. A `List` because the swipes need
  /// one. The space above an item is inside its row, and half the space between two cards is on each side
  /// of a card, so its row is even about it and the Hide button stands level with it; the tiles and what
  /// follows the cards give that half back.
  struct PhoneThreadList: View {
    /// What one pass draws: the items, what each card says and the words under its buttons, read once for
    /// all that needs them, and whether the answers are held. Kept as it is while a thread covers the
    /// list, so opening one and coming back change nothing to draw.
    struct Shown {
      let layout: SidebarLayout
      let contents: [String: CardContent]
      let refusals: [String: String]
      /// What the list animates on, and holds its answers for.
      let motion: SidebarList.Motion
      let held: Bool

      /// `columns` is what the cards' chips have room for; `held` says whether the answers are held, given
      /// what this pass draws.
      @MainActor init(
        model: WorkspaceModel, layout: SidebarLayout, columns: Int, held: (SidebarList.Motion) -> Bool
      ) {
        self.layout = layout
        contents = SidebarList.contents(model: model, items: layout.items, columns: columns)
        refusals = SidebarList.refusals(model: model, contents: contents)
        motion = SidebarList.motion(layout.items, contents: contents, refusals: refusals)
        self.held = held(motion)
      }
    }

    @Bindable var model: WorkspaceModel
    let shown: Shown
    /// The hold `shown` was noted in, for a card the `List` does not draw again and a row's open menu.
    let hold: AnswerHoldBox
    @Binding var filter: SidebarFilter?
    /// The collapsed projects' group ids: the window's own, stored on this device.
    @Binding var collapsed: Set<String>
    @Environment(\.sidebarMetrics) private var metrics
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Between what is above the tiles and the tiles.
    static let tilesTop: CGFloat = LLA.Space.s

    init(
      model: WorkspaceModel, shown: Shown, hold: AnswerHoldBox, filter: Binding<SidebarFilter?>,
      collapsed: Binding<Set<String>>
    ) {
      self.model = model
      self.shown = shown
      self.hold = hold
      _filter = filter
      _collapsed = collapsed
    }

    var body: some View {
      let items = shown.layout.items
      // On the iPhone's single column the thread is not on screen, so the list says the error.
      if model.sidebarError(detailVisible: sizeClass != .compact) != nil {
        SidebarErrorBanner(model: model, detailVisible: sizeClass != .compact)
          .padding(.horizontal, metrics.tilesSide)
          .padding(.top, LLA.Space.xs)
          .phoneListRow()
      }
      SidebarTiles(counts: shown.layout.counts, filter: $filter)
        .padding(.top, Self.tilesTop)
        .padding(.bottom, metrics.tilesGap - halfGap)
        .phoneListRow()
      ForEach(Array(items.enumerated()), id: \.element.identity) { index, item in
        PhoneListItem(
          model: model, item: item, content: shown.contents[item.identity], answersHeld: shown.held,
          hold: hold, above: space(above: item, after: index > 0 ? items[index - 1] : nil),
          collapsed: $collapsed
        )
        .phoneListRow()
      }
    }

    /// The part of the space between two cards that is inside each one's row.
    private var halfGap: CGFloat { metrics.cardGap / 2 }

    /// What is left to put above `item` in its own row, of the distance from what is drawn before it: the
    /// tiles', or `SidebarList.space`, less the half gap under the tiles or a card. For a gap, whose
    /// height is not in it, this is what its height gives back.
    private func space(above item: SidebarLayout.Item, after previous: SidebarLayout.Item?) -> CGFloat {
      let space = SidebarList.space(above: item, after: previous, metrics: metrics)
      switch previous {
      case nil: return space + halfGap
      case .card?: return space - halfGap
      case .row?, .heading?, .gap?, .empty?: return space
      }
    }
  }

  /// One of the layout's items, as one view: a `List` then counts its rows without building them, where a
  /// bare `switch` made it build every item on every pass.
  private struct PhoneListItem: View {
    let model: WorkspaceModel
    let item: SidebarLayout.Item
    let content: CardContent?
    let answersHeld: Bool
    let hold: AnswerHoldBox
    /// The space above it that is inside its row.
    let above: CGFloat
    @Binding var collapsed: Set<String>
    @Environment(\.sidebarMetrics) private var metrics

    var body: some View {
      // The stack is what makes it one view: a `switch` alone is seen through.
      VStack(spacing: 0) { drawn }
    }

    @ViewBuilder private var drawn: some View {
      switch item {
      case .card(let thread, let project):
        SidebarCard(
          model: model, thread: thread, project: project, content: content, answersHeld: answersHeld,
          hold: hold
        )
        .padding(.top, above)
        .padding(.bottom, metrics.cardGap / 2)
      case .row(let thread, _):
        SidebarRow(model: model, thread: thread, answersHeld: answersHeld, listHold: hold)
          .padding(.top, above)
      case .gap(_, let height):
        Color.clear.frame(height: height + above).accessibilityHidden(true)
      case .heading(let group, let isCollapsed, let rollup):
        EnvironmentHeading(model: model, group: group, isCollapsed: isCollapsed, rollup: rollup) {
          if isCollapsed { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
        }
        .padding(.top, above)
      case .empty(let text):
        SidebarEmptyLine(text: text).padding(.top, above)
      }
    }
  }

  extension View {
    /// A row that is only its content: no insets, separator or background of the `List`'s own.
    fileprivate func phoneListRow() -> some View {
      listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
    }

    /// Eases what enters, leaves or moves in the `List` this is put on. The motion is the system's own,
    /// whatever length it is given. Under Reduce Motion there is no animation at all: a `List` slides its
    /// rows for even a zero-length one. Nor is there one when the `room` changes, which can change what the
    /// cards say: eased, a command set for a wide card would be drawn in it while it is still narrow. The
    /// cards are told of both, for the easing of their heights (`EasedHeight`). A list that Back shows
    /// catches up at once, with what is read only then too, until the owner changes what it shows
    /// (`chosen`). While the rows move no answer can be pressed, however late they start (`growths`).
    func easesPhoneList(
      _ shown: PhoneThreadList.Shown, in room: ListRoom, linkReady: Bool, chosen: ListChoices,
      owing growths: OwedGrowths
    ) -> some View {
      modifier(
        PhoneListMotion(shown: shown, room: room, linkReady: linkReady, chosen: chosen, growths: growths))
    }
  }

  private struct PhoneListMotion: ViewModifier {
    let shown: PhoneThreadList.Shown
    let room: ListRoom
    let linkReady: Bool
    let chosen: ListChoices
    let growths: OwedGrowths
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.listPresence) private var presence
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.listCatchUp) private var catchUp
    /// Whether changes animate: off until the connected model's threads have been drawn once.
    @State private var animates = false
    /// Noted in the pass that draws a change, so a card never takes a new height while the rows move.
    @State private var listMotion = ListMotion()

    func body(content: Content) -> some View {
      let catchesUp = listMotion.catchesUp(chosen, after: presence, within: catchUp)
      // A background brief can replace the short fallback while iOS takes its snapshot.
      // Read the phase in this pass, before SidebarView's onChange records it in presence.
      let animated = scenePhase == .active && animates && !reduceMotion && !catchesUp
      let _ = listMotion.note(shown.motion.identities, animated: animated)
      content
        .environment(\.listMotion, listMotion)
        .environment(\.listRoom, room)
        .animation(nil, value: room)
        .animation(
          animated ? SidebarMotion.animation(reduceMotion: false) : nil, value: shown.motion
        )
        .transaction { transaction in
          if scenePhase != .active {
            transaction.animation = nil
            transaction.disablesAnimations = true
          }
        }
        .startsAnimating($animates, linkReady: linkReady)
        .onChange(of: shown.motion.identities) {
          guard animated else { return }
          listMotion.moved()
          growths.rowsMove = true
        }
        .task(id: listMotion.moves) {
          let move = listMotion.moves
          await listMotion.settle()
          // The rows have moved again, which another of these waits for, or the list has gone.
          if !Task.isCancelled, move == listMotion.moves { growths.rowsMove = false }
        }
        .onDisappear { growths.rowsMove = false }
    }
  }
#endif
