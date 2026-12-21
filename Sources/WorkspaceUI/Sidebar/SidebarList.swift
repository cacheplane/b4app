import SwiftUI
import WorkspaceProtocol

/// The Mac sidebar's list, drawn from `SidebarLayout`, which already decided the items, their order and
/// the gaps between sections: one stack keyed by each item's identity, so what enters or leaves eases
/// (`SidebarMotion`) and a thread that changes state leaves its old place and enters its new one. Under
/// Reduce Motion no change animates the layout, so no row slides: what leaves goes at once and what
/// enters fades in. Cards are 6 pt apart and rows 1 pt, a heading has 6 pt above it, and the empty line
/// 22. The first drawing of a window, and the threads' first load, are not animated and fade nothing
/// in; what they drew still eases out when it leaves. A plain stack, not `List`: a List drew nothing in the macOS 26 split-view sidebar (see
/// `SidebarView`).
struct SidebarList: View {
  @Bindable var model: WorkspaceModel
  let layout: SidebarLayout
  /// The collapsed projects' group ids: the window's own, stored on this device.
  @Binding var collapsed: Set<String>
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// Whether changes animate: off until the list has drawn the connected model's threads once.
  @State private var animates = false

  init(model: WorkspaceModel, layout: SidebarLayout, collapsed: Binding<Set<String>>) {
    self.model = model
    self.layout = layout
    _collapsed = collapsed
  }

  /// Above a heading, unless it is the list's first item.
  static let headingSpace: CGFloat = 6
  /// Above the empty line.
  static let emptySpace: CGFloat = 22

  /// The space above `item`, after `previous`: 6 pt between two cards, 1 pt between two rows (or a row
  /// and a card), 6 pt above a heading, 22 above the empty line, nothing at the top, after a gap or
  /// under a heading.
  static func space(above item: SidebarLayout.Item, after previous: SidebarLayout.Item?) -> CGFloat {
    switch item {
    case .empty: return emptySpace
    case .gap: return 0
    case .heading: return previous == nil ? 0 : headingSpace
    case .card:
      switch previous {
      case .card?: return SidebarCard.gap
      case .row?: return LLA.Metrics.rowGap
      case .gap?, .heading?, .empty?, nil: return 0
      }
    case .row:
      switch previous {
      case .card?, .row?: return LLA.Metrics.rowGap
      case .gap?, .heading?, .empty?, nil: return 0
      }
    }
  }

  /// What the list's animation watches: the items, what each card says and each card's refused
  /// answer's words, so a card that grows or shrinks moves the items under it with the list's easing.
  struct Motion: Equatable {
    var identities: [String]
    var contents: [String: CardContent]
    var refusals: [String: String]
  }

  static func motion(
    _ items: [SidebarLayout.Item], contents: [String: CardContent], refusals: [String: String] = [:]
  ) -> Motion {
    Motion(identities: items.map(\.identity), contents: contents, refusals: refusals)
  }

  /// The words of each card's refused answer, by the card's identity, as the card draws them.
  static func refusals(model: WorkspaceModel, contents: [String: CardContent]) -> [String: String] {
    contents.compactMapValues { content in
      content.requestId.flatMap { SidebarCard.refusal(model.shownAnswerState(requestId: $0))?.label }
    }
  }

  /// Each card's content, by the card's identity, read once for the pass.
  static func contents(model: WorkspaceModel, items: [SidebarLayout.Item]) -> [String: CardContent] {
    var contents: [String: CardContent] = [:]
    for item in items {
      if case .card(let thread, _) = item { contents[item.identity] = model.cardContent(for: thread) }
    }
    return contents
  }

  var body: some View {
    let items = layout.items
    let contents = Self.contents(model: model, items: items)
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(items.enumerated()), id: \.element.identity) { index, item in
        self.item(item, content: contents[item.identity])
          .padding(.top, Self.space(above: item, after: index > 0 ? items[index - 1] : nil))
          // Always the real transition: an item keeps the transition it appeared with, so one given none
          // while the list did not animate yet (every row of the first load) vanished at once the first
          // time it left, beside neighbours that faded.
          .transition(SidebarMotion.transition(reduceMotion: reduceMotion))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .animation(
      animates ? SidebarMotion.animation(reduceMotion: reduceMotion) : nil,
      value: Self.motion(items, contents: contents, refusals: Self.refusals(model: model, contents: contents))
    )
    // Until the list animates, nothing in it does: the fades carry their own animation, and this keeps
    // the threads' first load from fading in.
    .transaction { if !animates { $0.disablesAnimations = true } }
    // Animation starts once the connected model's threads have been drawn, after this pass; it stops
    // while the link is down, so a reconnect's reload does not ease in either.
    .task(id: model.link == .ready) {
      guard model.link == .ready else {
        animates = false
        return
      }
      await Task.yield()
      animates = true
    }
  }

  @ViewBuilder private func item(_ item: SidebarLayout.Item, content: CardContent?) -> some View {
    switch item {
    case .card(let thread, let project):
      SidebarCard(model: model, thread: thread, project: project, content: content)
    case .row(let thread, _):
      SidebarRow(model: model, thread: thread)
    case .gap(_, let height):
      Color.clear.frame(height: height).accessibilityHidden(true)
    case .heading(let group, let isCollapsed, let rollup):
      heading(group, isCollapsed: isCollapsed, rollup: rollup)
    case .empty(let text):
      Text(text)
        .font(LLAFont.sans(12, relativeTo: .caption))
        .foregroundStyle(LLA.Color.subtle)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
  }

  /// A project's heading; clicking it collapses or opens the project. Its context menu opens the
  /// environment's composer or form (D-212).
  private func heading(
    _ group: ListLayout.Group, isCollapsed: Bool, rollup: SidebarLayout.Rollup?
  )
    -> some View
  {
    EnvironmentHeading(model: model, group: group, isCollapsed: isCollapsed, rollup: rollup) {
      if isCollapsed { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
    }
    .contextMenu {
      if let id = group.environmentId {
        Button("New Thread Here", systemImage: "square.and.pencil") {
          Task { await model.openNewThread(in: group) }
        }
        .disabled(model.newThreadEntryReason != nil)
        Button("Edit Environment\u{2026}", systemImage: "slider.horizontal.3") {
          model.openEnvironmentForm(id: id)
        }
      }
    }
  }
}
