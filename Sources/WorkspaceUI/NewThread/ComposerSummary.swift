import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// The words a composer's choices share: where a thread starts and which runtime and model it uses. The
/// small menus (`ComposerChoices`), the iPad's picker row and the iPhone's ＋ menu take theirs from here,
/// so they never disagree.
enum ComposerSummary {
  static let noRuntime = "No runtime"

  /// The environment's name, with the starting folder's name when it has several; a chosen folder (the
  /// Mac's "Choose folder…") by its own name until Send finds its environment; else "No folder".
  @MainActor static func placeText(_ draft: NewThreadDraft) -> String {
    if let chosen = draft.chosenFolder { return ComposerPickerRow.folderName(chosen) }
    guard let environment = draft.environment else { return "No folder" }
    guard draft.connection?.kind.usesHarnessControls != false, environment.folders.count > 1,
      let folder = draft.folder
    else {
      return environment.displayName
    }
    return "\(environment.displayName) · \(ComposerPickerRow.folderName(folder))"
  }

  /// A thread's place: "No folder" when it has no environment, whatever its folder is called (a folder
  /// the Mac made for it); an environment not loaded (or gone) by the thread's folder.
  @MainActor static func placeText(_ thread: ConversationThread, in model: WorkspaceModel) -> String {
    guard let environmentId = thread.environmentId else { return "No folder" }
    let environment = model.environments.first { $0.id == environmentId }
    let b4 = model.connection(id: thread.connectionId)?.kind.usesHarnessControls == false
    guard let environment else {
      guard !b4, let context = thread.context, !context.isEmpty else { return "No folder" }
      return ComposerPickerRow.folderName(context)
    }
    guard !b4, environment.folders.count > 1, let context = thread.context else {
      return environment.displayName
    }
    return "\(environment.displayName) · \(ComposerPickerRow.folderName(context))"
  }

  /// "Claude Code · Sonnet"; a B4 agent by its route's name; "No runtime" with no connection.
  @MainActor static func runtimeText(
    _ connection: Connection?, model chosen: String?, in model: WorkspaceModel
  ) -> String {
    guard let connection else { return noRuntime }
    if !connection.kind.usesHarnessControls { return model.startLabel(for: connection) }
    return "\(connection.label) · \(ComposerPickerRow.modelName(chosen, in: connection))"
  }
}
