import SwiftUI
import WorkspaceProtocol

/// What VoiceOver hears as the open thread changes (the audit's defect 9): a request that needs the
/// owner, in the words of the card's heading, and a turn's end, in the words of its note ("Turn
/// failed.", "Turn stopped.", "Not sent."), or "Turn finished." for one that completed. Each has a key,
/// so an event that arrives twice (a reconnect, the relay and the socket) is heard once.
enum Announcement {
  struct Spoken: Equatable {
    var key: String
    var text: String
  }

  /// Posts `text` to VoiceOver (and to any other assistive technology listening).
  @MainActor static func post(_ text: String) { AccessibilityNotification.Announcement(text).post() }

  /// The key of a turn's end.
  static func key(ofTurn id: String) -> String { "turn:\(id)" }

  static func of(_ event: AdapterEvent) -> Spoken? {
    switch event.kind {
    case .runtimeRequestOpened:
      guard let request = try? event.payload["runtimeRequest"]?.decode(RuntimeRequest.self),
        request.state == .pending
      else { return nil }
      return Spoken(key: "request:\(request.id)", text: RuntimeRequestCard.title(of: request.kind) + ".")
    case .turnFinished:
      guard let turn = try? event.payload["turn"]?.decode(Turn.self), turn.status == .terminal else {
        return nil
      }
      if DenseTranscript.isNeverSent(turn),
        event.payload["sendFailure"]?.stringValue == "native_session_archived"
      {
        return Spoken(key: key(ofTurn: turn.id), text: ArchivedSendRecovery.explanation)
      }
      let text = turn.outcome == .completed ? "Turn finished." : TurnNoteRow(turn: turn).text
      return Spoken(key: key(ofTurn: turn.id), text: text)
    default:
      return nil
    }
  }
}
