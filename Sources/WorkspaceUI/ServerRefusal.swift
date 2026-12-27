import WorkspaceProtocol

/// Why a B4 server took nothing of a message: the code the coordinator keeps with it (`sendFailure`),
/// in the app's own words. A code this build does not know says nothing more than "Not sent."
enum ServerRefusal {
  static func explanation(of turn: Turn, in detail: ThreadDetail) -> String? {
    guard DenseTranscript.isNeverSent(turn) else { return nil }
    let message = detail.items.last {
      $0.threadId == turn.threadId && $0.turnId == turn.id && $0.role == .user
        && $0.payload["sendFailure"] != nil
    }
    return message?.payload["sendFailure"]?.stringValue.flatMap(explanation)
  }

  static func explanation(_ code: String) -> String? {
    switch code {
    case "protocol_not_supported":
      "Not sent. The server can't continue this thread. Start a new one."
    case "protocol_thread_busy":
      "Not sent. The server is running another turn in this thread. Try again when it ends."
    case "protocol_stale_generation":
      "Not sent. This thread changed on the server. Try again."
    case "protocol_capacity_exceeded":
      "Not sent. The server is at its limit. Try again later."
    case "protocol_not_found":
      "Not sent. The server no longer has this thread or its agent."
    case "protocol_permission_denied", "protocol_auth_required":
      "Not sent. The server refused access. Check the connection's sign-in on your Mac."
    case "protocol_invalid_argument":
      "Not sent. The server didn't accept this message."
    default: nil
    }
  }
}
