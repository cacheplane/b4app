#if os(iOS)
  import SwiftUI
  import WorkspaceProtocol

  /// The phone's thread list as the rows of a `List` section: the error line, the count tiles, then
  /// `SidebarLayout`'s items, which the Mac's `SidebarList` draws too. A `List` because the swipes need
  /// one. The space above an item is inside its row, and half the space between two cards is on each side
  /// of a card, so its row is even about it and the Hide button stands level with it; the tiles and what
  /// follows the cards give that half back. While a thread covers the list its cards are given nothing to
  /// say, which would read the open thread, and keep the face they had (`ListPresence`).
  struct PhoneThreadList: View {
    @Bindable var model: WorkspaceModel
    let layout: SidebarLayout
    @Binding var filter: SidebarFilter?
    /// The collapsed projects' group ids: the window's own, stored on this device.
    @Binding var collapsed: Set<String>
    @Environment(\.sidebarMetrics) private var metrics
    @Environment(\.listPresence) private var presence
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// Between what is above the tiles and the tiles.
    static let tilesTop: CGFloat = LLA.Space.s

    init(
      model: WorkspaceModel, layout: SidebarLayout, filter: Binding<SidebarFilter?>,
      collapsed: Binding<Set<String>>
    ) {
      self.model = model
      self.layout = layout
      _filter = filter
      _collapsed = collapsed
    }

    var body: some View {
      let items = layout.items
      let contents = presence.covered ? [:] : SidebarList.contents(model: model, items: items)
      // On the iPhone's single column the thread is not on screen, so the list says the error.
      if model.sidebarError(detailVisible: sizeClass != .compact) != nil {
        SidebarErrorBanner(model: model, detailVisible: sizeClass != .compact)
          .padding(.horizontal, metrics.tilesSide)
          .padding(.top, LLA.Space.xs)
          .phoneListRow()
      }
      SidebarTiles(counts: layout.counts, filter: $filter)
        .padding(.top, Self.tilesTop)
        .padding(.bottom, metrics.tilesGap - halfGap)
        .phoneListRow()
      ForEach(Array(items.enumerated()), id: \.element.identity) { index, item in
        self.item(
          item, content: contents[item.identity],
          above: space(above: item, after: index > 0 ? items[index - 1] : nil)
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

    @ViewBuilder private func item(
      _ item: SidebarLayout.Item, content: CardContent?, above: CGFloat
    ) -> some View {
      switch item {
      case .card(let thread, let project):
        SidebarCard(model: model, thread: thread, project: project, content: content)
          .padding(.top, above)
          .padding(.bottom, halfGap)
      case .row(let thread, _):
        SidebarRow(model: model, thread: thread).padding(.top, above)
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
    /// rows for even a zero-length one.
    func easesPhoneList(model: WorkspaceModel, layout: SidebarLayout, presence: ListPresence) -> some View {
      modifier(PhoneListMotion(model: model, layout: layout, presence: presence))
    }
  }

  private struct PhoneListMotion: ViewModifier {
    let model: WorkspaceModel
    let layout: SidebarLayout
    let presence: ListPresence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Whether changes animate: off until the connected model's threads have been drawn once.
    @State private var animates = false

    func body(content: Content) -> some View {
      let items = layout.items
      let contents = presence.covered ? [:] : SidebarList.contents(model: model, items: items)
      content
        .animation(
          animates && !reduceMotion ? SidebarMotion.animation(reduceMotion: false) : nil,
          value: SidebarList.motion(items, contents: contents)
        )
        // As in `SidebarList`: it starts after the pass that drew them, and stops while the link is down.
        .task(id: model.link == .ready) {
          guard model.link == .ready else {
            animates = false
            return
          }
          await Task.yield()
          animates = true
        }
    }
  }
#endif
