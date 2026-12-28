import WorkspaceProtocol

/// Which of a thread's two choices the running turn does not have: they were changed after it was sent, and
/// the next turn is the first to use them.
struct NextTurn: Equatable {
  var model = false
  var permission = false

  /// Nothing with no turn running, or when what it was sent with is not known. The record read is the
  /// newest: a message that joined the turn has none, and a turn the runtime started itself goes on with what
  /// the last one was sent with.
  static func of(_ thread: ConversationThread, items: [DisplayItem], activeTurn: Turn?) -> NextTurn {
    guard activeTurn != nil, let sent = items.lazy.reversed().compactMap(\.sentWith).first else {
      return NextTurn()
    }
    return NextTurn(model: sent.model != thread.model, permission: sent.permission != thread.permission)
  }
}
