import WorkspaceClient
import WorkspaceProtocol

/// What the four small menus under a composer say: where the thread starts, its provider, model and
/// permission. Only words and whether each one opens; the row draws them and `ComposerPickerMenu` lists
/// what each menu offers.
struct ComposerChoices: Equatable {
  struct Choice: Equatable {
    /// The words drawn.
    var text: String
    /// The words where room is short (the iPhone's model); `text` unless noted.
    var short: String
    /// The accessibility value.
    var spoken: String
    /// False for plain text: no arrow and no hover.
    var opens: Bool

    init(text: String, short: String? = nil, spoken: String? = nil, opens: Bool) {
      self.text = text
      self.short = short ?? text
      self.spoken = spoken ?? text
      self.opens = opens
    }
  }

  /// Nil in a thread, whose place is already on screen.
  var folder: Choice?
  var provider: Choice
  /// The provider's logo; nil with no connection.
  var providerKind: ConnectionKind?
  /// Nil for a B4 agent, whose route decides, and with no connection.
  var model: Choice?
  /// Nil when `model` is.
  var permission: Choice?

  /// The model's words when none is chosen. The palette and the iPhone keep the shorter
  /// `RuntimeOptions.defaultModelLabel`.
  static let defaultModel = "Default model"
  /// The permission's words when none is chosen; it is spoken as "As configured".
  static let permissions = "Permissions"

  @MainActor static func of(
    _ source: ComposerPickerRow.Source, in model: WorkspaceModel
  ) -> ComposerChoices {
    switch source {
    case .draft(let draft):
      let place = ComposerSummary.placeText(draft)
      return ComposerChoices(
        folder: Choice(text: place, spoken: place.replacingOccurrences(of: " · ", with: ", "), opens: true),
        connection: draft.connection, model: draft.model, permission: draft.permission,
        // With nothing chosen the menu still opens while there is a provider to choose.
        providerOpens: !draft.connections.isEmpty, in: model)
    case .thread(let thread):
      return ComposerChoices(
        folder: nil, connection: model.connection(id: thread.connectionId), model: thread.model,
        permission: thread.permission, providerOpens: false, in: model)
    }
  }

  @MainActor private init(
    folder: Choice?, connection: Connection?, model chosenModel: String?,
    permission chosenPermission: String?,
    providerOpens: Bool, in workspace: WorkspaceModel
  ) {
    self.folder = folder
    provider = Choice(
      text: connection.map { workspace.startLabel(for: $0) } ?? ComposerSummary.noRuntime,
      opens: providerOpens)
    providerKind = connection?.kind
    guard let connection, connection.kind.usesHarnessControls else { return }
    let modelName = ComposerPickerRow.modelName(chosenModel, in: connection)
    model = Choice(text: chosenModel == nil ? Self.defaultModel : modelName, short: modelName, opens: true)
    let permissionName = RuntimeOptions.permissionLabel(chosenPermission, kind: connection.kind)
    permission = Choice(
      text: chosenPermission == nil ? Self.permissions : permissionName, spoken: permissionName, opens: true)
  }
}
