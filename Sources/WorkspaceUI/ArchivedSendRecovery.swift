import SwiftUI
import WorkspaceProtocol

/// A past refusal, not a claim about the session's current state. The transcript
/// already drops an unsent turn as soon as a later turn exists.
struct ArchivedSendRecovery {
  static let explanation =
    "Not sent. This session was archived in Codex. Unarchive it on your Mac before sending again."

  let command: String?
  let message: String

  init?(turn: Turn, detail: ThreadDetail) {
    guard DenseTranscript.isNeverSent(turn), detail.thread.id == turn.threadId,
      detail.turns.last?.id == turn.id,
      let item = detail.items.last(where: {
        $0.threadId == turn.threadId && $0.turnId == turn.id && $0.role == .user
          && $0.type == "userMessage" && $0.provenance == .live
          && $0.payload["sendFailure"]?.stringValue == "native_session_archived"
      })
    else { return nil }
    message = TranscriptRow.userText(item)
    // Build from the thread's canonical UUID only. A provider string or a synced
    // message must never supply arbitrary shell text to a copy action.
    let id = detail.thread.nativeThreadId
    if let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id.lowercased() {
      command = "codex unarchive " + uuid.uuidString.lowercased()
    } else {
      command = nil
    }
  }
}

struct ArchivedSendActions: View {
  let recovery: ArchivedSendRecovery
  @Environment(\.copyText) private var copy
  @State private var copied: String?

  var body: some View {
    VStack(alignment: .leading, spacing: LLA.Space.xs) {
      if let command = recovery.command {
        Text("Run in Terminal on your Mac")
          .font(LLAFont.caption)
        Text(verbatim: command)
          .font(LLAFont.codeSmall)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: LLA.Space.l) { buttons }.fixedSize()
        VStack(alignment: .leading) { buttons }
      }
    }
    .task(id: copied) {
      guard copied != nil else { return }
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled { copied = nil }
    }
  }

  @ViewBuilder private var buttons: some View {
    if let command = recovery.command {
      copyButton("Copy command", value: command)
    }
    if !recovery.message.isEmpty {
      copyButton("Copy message", value: recovery.message)
    }
  }

  private func copyButton(_ title: String, value: String) -> some View {
    Button(copied == title ? "Copied" : title) {
      copy(value)
      copied = title
    }
    .buttonStyle(.llaLink)
    .frame(minHeight: LLA.Metrics.row)
    .accessibilityLabel(copied == title ? title + ", copied" : title)
  }
}
