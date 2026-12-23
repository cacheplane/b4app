import Foundation
import WorkspaceProtocol

/// The order and the grouping `SidebarLayout` builds the thread list from: the state a thread is ranked
/// by, "By environment"'s groups (decision 8) and the archived threads' order (decision 10).
enum ListLayout {
  /// The selected thread and the hold the model keeps for it: the most urgent state it has had since it
  /// was selected (`WorkspaceModel.selectionHold`), nil while it is not in the live list. The list orders
  /// it by `min(its state now, held)`; its mark and title always show its state now.
  struct Selection: Equatable {
    var threadId: String
    var held: ThreadState?
  }

  /// One environment's live threads in state order (`Attention.ordered`), or "No folder"
  /// (`environmentId` nil, `id` `noFolderId`).
  struct Group: Equatable, Identifiable {
    /// The environment id, or `noFolderId`; also the key `CollapsedEnvironments` keeps.
    var id: String
    var title: String
    var environmentId: String?
    var threads: [ConversationThread]

    /// "No folder"'s id: threads without an environment, or with one this device does not know.
    static let noFolderId = "other"
    static let noFolderTitle = "No folder"
  }

  /// The state the list ranks a thread by: its real state, or for the selected thread the more urgent of
  /// that and its hold. The mark, the title, the badge, and the arrivals use the real state.
  static func rank(_ thread: ConversationThread, selection: Selection?) -> ThreadState {
    let state = Attention.state(of: thread)
    guard let selection, selection.threadId == thread.id, let held = selection.held else { return state }
    return min(state, held)
  }

  /// One group per environment that has a live thread, then "No folder" for threads without an
  /// environment or with one not in `environments` (not loaded yet, or deleted). Groups are ordered by
  /// name ignoring case, then id, so the order never moves with thread states; `live` is already in
  /// state order, which each group keeps. An environment without live threads has no group.
  static func groups(_ live: [ConversationThread], environments: [WorkEnvironment]) -> [Group] {
    let names = Dictionary(
      environments.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    var members: [String: [ConversationThread]] = [:]
    var loose: [ConversationThread] = []
    for thread in live {
      if let id = thread.environmentId, names[id] != nil {
        members[id, default: []].append(thread)
      } else {
        loose.append(thread)
      }
    }
    let named = members.map { id, threads in
      Group(id: id, title: names[id] ?? id, environmentId: id, threads: threads)
    }
    .sorted { lhs, rhs in
      switch lhs.title.caseInsensitiveCompare(rhs.title) {
      case .orderedAscending: true
      case .orderedDescending: false
      case .orderedSame: lhs.id < rhs.id
      }
    }
    let noFolder =
      loose.isEmpty
      ? [] : [Group(id: Group.noFolderId, title: Group.noFolderTitle, environmentId: nil, threads: loose)]
    return named + noFolder
  }

  /// Newest activity first (creation for a thread without any), ties by id.
  static func newestFirst(_ threads: [ConversationThread]) -> [ConversationThread] {
    threads.sorted { lhs, rhs in
      let l = lhs.activity?.lastActivityAt ?? lhs.createdAt
      let r = rhs.activity?.lastActivityAt ?? rhs.createdAt
      return l != r ? l > r : lhs.id < rhs.id
    }
  }
}
