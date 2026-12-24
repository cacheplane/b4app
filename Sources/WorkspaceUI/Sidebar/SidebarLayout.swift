import Foundation
import WorkspaceProtocol

/// The three filters the count tiles apply to the thread list.
enum SidebarFilter: String, CaseIterable, Sendable {
  case needYou, working, finished

  var title: String {
    switch self {
    case .needYou: "Need you"
    case .working: "Working"
    case .finished: "Finished"
    }
  }

  /// What the list says when the filter leaves nothing to show.
  var emptyText: String {
    switch self {
    case .needYou: "Nothing needs you."
    case .working: "Nothing is working."
    case .finished: "Nothing has finished."
    }
  }

  /// The mark the tile draws.
  var mark: ThreadState {
    switch self {
    case .needYou: .approve
    case .working: .working
    case .finished: .finished
    }
  }

  /// `.needYou`: the thread needs the owner, or is the held failed card. `.working` and `.finished`: by
  /// state.
  func shows(_ thread: ConversationThread, heldCard: String?) -> Bool {
    switch self {
    case .needYou: SidebarLayout.needsOwner(thread, heldCard: heldCard)
    case .working: Attention.state(of: thread) == .working
    case .finished: Attention.state(of: thread) == .finished
    }
  }
}

/// What the sidebar draws, as one flat list of items from the threads and the settings: the cards
/// for the threads that need the owner, then the rows in their sections or under their project
/// headings, the gaps between them, and the counts the tiles show. The views only draw it.
struct SidebarLayout: Equatable {
  struct Counts: Equatable {
    var needYou = 0
    var working = 0
    var finished = 0

    subscript(filter: SidebarFilter) -> Int {
      switch filter {
      case .needYou: needYou
      case .working: working
      case .finished: finished
      }
    }
  }

  /// A collapsed project's mark: its most urgent thread that is not quiet and not a card.
  struct Rollup: Equatable {
    var thread: ConversationThread
    var state: ThreadState
    var needsOwner: Bool
  }

  enum Item: Equatable, Identifiable {
    /// `project` is named only under "By environment".
    case card(ConversationThread, project: String?)
    case gap(id: String, height: CGFloat)
    case heading(ListLayout.Group, collapsed: Bool, rollup: Rollup?)
    /// `rank` is the state the row is ordered by.
    case row(ConversationThread, rank: ThreadState)
    case empty(String)

    var id: String {
      switch self {
      case .card(let thread, _): "card-\(thread.id)"
      case .gap(let id, _): id
      case .heading(let group, _, _): "heading-\(group.id)"
      case .row(let thread, _): "row-\(thread.id)"
      case .empty: "empty"
      }
    }

    /// What the list keys its views by: `id`, and for a row its rank too, so a row whose state changes
    /// leaves its old place and enters its new one instead of sliding between them.
    var identity: String {
      switch self {
      case .row(let thread, let rank): "row-\(thread.id)-\(rank)"
      default: id
      }
    }
  }

  struct Input {
    /// Already filtered by connection; archived ones included.
    var threads: [ConversationThread]
    var environments: [WorkEnvironment]
    var arrangement: ViewSettings.Arrangement
    var showArchived: Bool
    var filter: SidebarFilter?
    /// Thread ids whose card the owner hid.
    var dismissed: Set<String>
    /// The selected thread, if it was a card when it was selected.
    var heldCard: String?
    var selection: ListLayout.Selection?
    /// Group ids.
    var collapsed: Set<String>
    /// Whose gaps the list has.
    var metrics: SidebarMetrics = .current
  }

  var counts: Counts
  var items: [Item]

  /// The cards' titles, by the card's identity.
  var cardTitles: [String: String] {
    var titles: [String: String] = [:]
    for item in items {
      if case .card(let thread, _) = item { titles[item.identity] = thread.title }
    }
    return titles
  }

  /// Whether the thread needs the owner here: by `Attention.needsOwner`, or it is the held card and
  /// failed, a failure the owner is reading.
  static func needsOwner(_ thread: ConversationThread, heldCard: String?) -> Bool {
    Attention.needsOwner(thread) || (thread.id == heldCard && Attention.state(of: thread) == .failed)
  }

  static func isCard(_ thread: ConversationThread, dismissed: Set<String>, heldCard: String?) -> Bool {
    !thread.archived && !dismissed.contains(thread.id) && needsOwner(thread, heldCard: heldCard)
  }

  static func build(_ input: Input) -> SidebarLayout {
    let live = input.threads.filter { !$0.archived }
    var counts = Counts()
    for thread in live {
      if SidebarFilter.needYou.shows(thread, heldCard: input.heldCard) { counts.needYou += 1 }
      if SidebarFilter.working.shows(thread, heldCard: input.heldCard) { counts.working += 1 }
      if SidebarFilter.finished.shows(thread, heldCard: input.heldCard) { counts.finished += 1 }
    }

    let shown = live.filter { input.filter?.shows($0, heldCard: input.heldCard) ?? true }
    let cards = shown.filter { isCard($0, dismissed: input.dismissed, heldCard: input.heldCard) }
    let others = shown.filter { !isCard($0, dismissed: input.dismissed, heldCard: input.heldCard) }
    let environmentNames = Dictionary(
      input.environments.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })

    var items: [Item] = Attention.ordered(cards).map { thread in
      let project: String? =
        switch input.arrangement {
        case .needsYouFirst: nil
        case .byEnvironment:
          thread.environmentId.flatMap { environmentNames[$0] } ?? ListLayout.Group.noFolderTitle
        }
      return .card(thread, project: project)
    }
    let hasCards = !items.isEmpty

    var body: [Item] = []
    switch input.arrangement {
    case .needsYouFirst:
      let rank = { (thread: ConversationThread) in ListLayout.rank(thread, selection: input.selection) }
      let ordered = Attention.ordered(others, by: rank)
      let top = ordered.filter { rank($0).isTopList }
      let working = ordered.filter { rank($0) == .working }
      let quiet = ordered.filter { rank($0) == .quiet }
      body += top.map { .row($0, rank: rank($0)) }
      var above = hasCards || !top.isEmpty
      for (id, section) in [("gap-working", working), ("gap-quiet", quiet)] where !section.isEmpty {
        if above { body.append(.gap(id: id, height: input.metrics.sectionGap)) }
        body += section.map { .row($0, rank: rank($0)) }
        above = true
      }
    case .byEnvironment:
      for group in ListLayout.groups(Attention.ordered(others), environments: input.environments) {
        let collapsed = input.collapsed.contains(group.id)
        body.append(
          .heading(
            group, collapsed: collapsed,
            rollup: collapsed ? rollup(of: group, heldCard: input.heldCard) : nil))
        if !collapsed { body += group.threads.map { .row($0, rank: Attention.state(of: $0)) } }
      }
    }
    if hasCards && !body.isEmpty { items.append(.gap(id: "gap-cards", height: input.metrics.cardsGap)) }
    items += body

    if input.showArchived && input.filter == nil {
      let archived = ListLayout.newestFirst(input.threads.filter(\.archived))
      if !archived.isEmpty {
        if !items.isEmpty { items.append(.gap(id: "gap-archived", height: input.metrics.archivedGap)) }
        items += archived.map { .row($0, rank: Attention.state(of: $0)) }
      }
    }

    if items.isEmpty {
      items = [.empty(input.filter?.emptyText ?? "No threads yet.")]
    }
    return SidebarLayout(counts: counts, items: items)
  }

  /// The group's first thread, by real state, that is not quiet; nil when all of them are.
  private static func rollup(of group: ListLayout.Group, heldCard: String?) -> Rollup? {
    guard let thread = group.threads.first(where: { Attention.state(of: $0) != .quiet }) else { return nil }
    return Rollup(
      thread: thread, state: Attention.state(of: thread), needsOwner: needsOwner(thread, heldCard: heldCard))
  }
}
