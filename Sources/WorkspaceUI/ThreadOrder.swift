import WorkspaceProtocol

/// The one order of a thread's items, which the transcript and the Mac's card both read: what is drawn, in
/// what order, under which agent, and in whose group. No SwiftUI and no model.
struct ThreadOrder {
  /// The turns whose send never reached the runtime, once a later turn exists. Neither they nor their items
  /// are in the order.
  let superseded: Set<String>
  /// The items the thread draws, by sequence, then by their place in `items`.
  let ordered: [DisplayItem]
  let tree: DenseTranscript.Tree
  /// `ordered` without a sub-agent's items: those stand under the call that started it, never at their
  /// turn's level.
  let topLevel: [DisplayItem]
  /// The group each of `topLevel` belongs to: its turn, a history group opened by a turnless user message,
  /// or the group of the item before it; nil before any group.
  let groupKeys: [String?]

  init(items: [DisplayItem], turns: [Turn]) {
    RenderWork.note(.orders, in: items.first?.threadId)
    let superseded = Self.superseded(in: turns)
    let ordered = Self.drawn(items, without: superseded).enumerated().sorted {
      ($0.element.sequence, $0.offset) < ($1.element.sequence, $1.offset)
    }.map(\.element)
    let tree = DenseTranscript.Tree(ordered)
    let topLevel = ordered.filter { !tree.isChild($0) }
    self.superseded = superseded
    self.ordered = ordered
    self.tree = tree
    self.topLevel = topLevel
    groupKeys = Self.groupKeys(topLevel)
  }

  /// A send that never reached the runtime stands, with "Not sent.", until a later turn exists; then it is
  /// not drawn, so a resend of the restored draft does not show the message twice. Its turn and items stay
  /// in the store.
  static func superseded(in turns: [Turn]) -> Set<String> {
    Set(turns.dropLast().filter(DenseTranscript.isNeverSent).map(\.id))
  }

  /// The items a thread draws: none of a superseded send's, and no task list without steps (a plan the
  /// agent emptied).
  private static func drawn(_ items: [DisplayItem], without superseded: Set<String>) -> [DisplayItem] {
    items.filter { item in
      if let turnId = item.turnId, superseded.contains(turnId) { return false }
      return item.type != TaskList.itemType || !(item.payload["steps"]?.arrayValue ?? []).isEmpty
    }
  }

  private static func groupKeys(_ items: [DisplayItem]) -> [String?] {
    var current: String?
    return items.map { item in
      if let turnId = item.turnId {
        current = turnId
      } else if item.role == .user {
        current = "h-\(item.id)"
      }
      return current
    }
  }
}
