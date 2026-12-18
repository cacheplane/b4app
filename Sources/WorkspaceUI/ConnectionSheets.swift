import SwiftUI
import WorkspaceProtocol

/// Where each "Learn more" goes: a section of `docs/help/connections.md` in the repository.
enum HelpLink {
  static func connections(_ anchor: String) -> URL? {
    URL(string: "https://github.com/cacheplane/b4app/blob/main/docs/help/connections.md#\(anchor)")
  }
}

/// The B4 form's checks, kept out of the view so the copy is pinned by tests.
enum B4ConnectionForm {
  /// What is wrong with the server address, or nil: remote servers must use HTTPS (loopback may use
  /// HTTP), and the address needs its scheme. Nothing is said about an empty field.
  static func serverProblem(_ server: String) -> String? {
    let text = server.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return nil }
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host(),
      !host.isEmpty, ["http", "https"].contains(scheme)
    else { return "Enter a full address, like https://host." }
    if url.user != nil || url.password != nil || url.query != nil || url.fragment != nil {
      return "Use the deployment address without credentials, query or fragment."
    }
    if scheme == "http", !["127.0.0.1", "localhost", "::1", "[::1]"].contains(host.lowercased()) {
      return "Remote servers need HTTPS."
    }
    return nil
  }

  static func ready(server: String, agent: String) -> Bool {
    !server.trimmingCharacters(in: .whitespaces).isEmpty && serverProblem(server) == nil
      && !agent.trimmingCharacters(in: .whitespaces).isEmpty
  }
}

/// Changing the destination or authentication discards the catalog. Only the exact identifier
/// returned by the coordinator can be saved. Editing exposes no mutable identity fields.
struct B4ConnectionSheet: View {
  @Bindable var model: WorkspaceModel
  let connection: Connection?
  let project: LocalServer?
  @Environment(\.dismiss) private var dismiss
  @State private var name: String
  @State private var server: String
  @State private var profile: ProtocolPeerProfile
  @State private var auth: ConnectionAuthMode?
  @State private var header = ""
  @State private var key = ""
  @State private var selection: ConnectionCatalog.Params?
  @State private var agents: [ConnectionCatalog.Entry] = []
  @State private var selectedIndex = 0
  @State private var working = false
  @State private var closed = false
  @State private var failure: String?

  init(model: WorkspaceModel, connection: Connection?, project: LocalServer? = nil) {
    self.model = model
    self.connection = connection
    self.project = project
    _name = State(initialValue: connection?.label ?? "")
    _server = State(initialValue: connection?.target ?? "")
    _profile = State(initialValue: connection?.peerProfile ?? .b4)
  }

  private var editing: Bool { connection != nil }
  private var url: String { server.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var headerName: String? { auth == .header ? header.trimmingCharacters(in: .whitespaces) : nil }
  private var validAuth: Bool {
    guard let auth else { return editing }
    if auth == .none { return true }
    return !key.isEmpty && headerName?.isEmpty != true
  }

  private var canSave: Bool {
    guard !working && !model.busy else { return false }
    if editing { return validAuth && connection?.kind == .agentProtocol }
    return selection != nil && agents.indices.contains(selectedIndex)
  }

  var body: some View {
    LLASheet(
      title: editing ? "Edit connection" : "Add an agent",
      lede: model.localProtocolExecution && profile == .b4
        ? "Verify a B4 chat agent for conversations on this Mac."
        : "Verify a chat agent now. Conversations are disabled during rollout.",
      confirmTitle: editing ? "Save" : "Add",
      disabled: !canSave, cancel: { dismiss() }, confirm: { Task { await save() } }
    ) {
      LLAFormGroup {
        LLAFormRow(label: "Name") { LLAFormField(placeholder: "Optional", text: $name) }
        LLAFormRow(label: "Profile") {
          if editing || project != nil || selection != nil {
            Text(profile == .b4 ? "B4" : "Agent Protocol")
          } else {
            Picker("Profile", selection: $profile) {
              Text("B4").tag(ProtocolPeerProfile.b4)
              Text("Agent Protocol").tag(ProtocolPeerProfile.agentProtocol)
            }.labelsHidden()
          }
        }
        LLAFormRow(label: "Server") {
          if let project {
            Text(project.name)
          } else if editing || selection != nil {
            Text(url).font(LLAFont.code).lineLimit(1).truncationMode(.middle)
          } else {
            LLAFormField(placeholder: "https://agents.example.com", text: $server, mono: true)
          }
        }
        if selection == nil { authentication }
        if let connection {
          LLAFormRow(label: "Agent") { Text(connection.agentId ?? "Unavailable").font(LLAFont.code) }
        } else if selection != nil {
          LLAFormRow(label: "Agent") {
            Picker("Agent", selection: $selectedIndex) {
              ForEach(agents.indices, id: \.self) { index in
                let entry = agents[index]
                Text("\(entry.name) · \(entry.id)").tag(index)
              }
            }.labelsHidden()
          }
        }
      }
      .disabled(working)
      if !editing {
        if selection != nil {
          Button("Change server or authentication", action: reset).buttonStyle(.llaLink)
        } else if let problem = B4ConnectionForm.serverProblem(url), project == nil {
          Text(problem).font(LLAFont.caption).foregroundStyle(LLA.Color.danger)
        } else {
          Button("Find chat agents") { Task { await discover() } }
            .buttonStyle(.llaSecondary)
            .disabled(working || model.busy || !validAuth || (project == nil && url.isEmpty))
        }
      }
      if working { ProgressView().controlSize(.small) }
      if let failure {
        Text(failure).font(LLAFont.caption).foregroundStyle(LLA.Color.danger)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .onChange(of: model.accountGeneration) { _, _ in
      selection = nil
      key = ""
      dismiss()
    }
    .onChange(of: server) { _, _ in key = "" }
    .onChange(of: profile) { _, _ in key = "" }
    .onChange(of: header) { _, _ in key = "" }
    .onChange(of: auth) { _, _ in
      key = ""
      header = ""
    }
    .onDisappear {
      closed = true
      reset()
    }
  }

  @ViewBuilder private var authentication: some View {
    LLAFormRow(label: "Authentication") {
      Picker("Authentication", selection: $auth) {
        Text(editing ? "Keep current settings" : "Choose…").tag(Optional<ConnectionAuthMode>.none)
        Text("None").tag(Optional<ConnectionAuthMode>.some(.none))
        if project == nil && connection?.localServerId == nil {
          Text("Bearer token").tag(Optional<ConnectionAuthMode>.some(.bearer))
          Text("Named header").tag(Optional<ConnectionAuthMode>.some(.header))
        }
      }.labelsHidden()
    }
    if auth == .header {
      LLAFormRow(label: "Header name") {
        LLAFormField(placeholder: "X-API-Key", text: $header, mono: true)
      }
    }
    if let auth, auth != .none {
      LLAFormRow(label: auth == .header ? "Header value" : "Token") {
        LLAFormField(placeholder: "Saved in Keychain", text: $key, mono: true, secure: true)
      }
    }
  }

  private func discover() async {
    guard let auth, !working else { return }
    working = true
    defer { working = false }
    failure = nil
    let config = ConnectionCatalog.Params(
      url: project == nil ? url : nil, serverId: project?.id, peerProfile: profile, authMode: auth,
      authHeaderName: headerName)
    let entry = key
    key = ""
    guard let (bound, list) = await model.discoverProtocolAgents(config, key: entry) else {
      failure = model.lastError ?? "Could not load the agent catalog."
      return
    }
    if closed {
      if let ref = bound.authReference { await model.takeBackKey(ref) }
      return
    }
    selection = bound
    agents = list
    selectedIndex = 0
  }

  private func save() async {
    guard canSave else { return }
    working = true
    defer { working = false }
    failure = nil
    let entry = key
    key = ""
    let label = name.trimmingCharacters(in: .whitespaces)
    let saved: Bool
    if let connection {
      saved = await model.editProtocolSettings(
        connection, label: label, auth: auth, header: headerName, key: entry)
    } else if let selection {
      self.selection = nil
      saved = await model.saveProtocolSelection(selection, agentId: agents[selectedIndex].id, label: label)
    } else {
      return
    }
    if saved {
      dismiss()
    } else {
      failure = model.lastError ?? "The connection could not be saved."
    }
  }

  private func reset() {
    if let ref = selection?.authReference { Task { await model.takeBackKey(ref) } }
    selection = nil
    agents = []
    selectedIndex = 0
    key = ""
    failure = nil
  }
}

/// Renaming a Codex or Claude connection: its name is all Edit can change (its account is its sign-in).
struct ConnectionNameSheet: View {
  @Bindable var model: WorkspaceModel
  let connection: Connection
  @Environment(\.dismiss) private var dismiss
  @State private var name: String

  init(model: WorkspaceModel, connection: Connection) {
    self.model = model
    self.connection = connection
    _name = State(initialValue: connection.label)
  }

  var body: some View {
    LLASheet(
      title: "Edit \(connection.kind == .codex ? "Codex" : "Claude") connection", lede: nil,
      confirmTitle: "Save",
      disabled: model.busy || name.trimmingCharacters(in: .whitespaces).isEmpty, cancel: { dismiss() },
      confirm: {
        Task {
          if await model.updateConnection(id: connection.id, label: name, apiKey: nil, clearKey: false) {
            dismiss()
          }
        }
      }
    ) {
      LLAFormGroup {
        LLAFormRow(label: "Name") { LLAFormField(placeholder: "Name", text: $name) }
      }
    }
  }
}

/// A sheet's frame. On the Mac: 24 pt margins, the title and an optional one-line lede, the content
/// 16 pt below, and Cancel and the action 24 pt below that, 480 wide. On the phone: a navigation stack
/// with an inline title and Cancel and the action in the bar.
struct LLASheet<Content: View>: View {
  let title: String
  let lede: String?
  let confirmTitle: String
  let disabled: Bool
  let cancel: () -> Void
  let confirm: () -> Void
  @ViewBuilder var content: Content

  var body: some View {
    #if os(iOS)
      NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: LLA.Space.s) { content }
            .padding(LLA.Metrics.margin)
        }
        .background(LLA.Color.bg)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
          ToolbarItem(placement: .confirmationAction) {
            Button(confirmTitle, action: confirm).disabled(disabled)
          }
        }
      }
      .tint(LLA.Color.accent)
    #else
      VStack(alignment: .leading, spacing: 0) {
        Text(title).font(LLAFont.bodyStrong).foregroundStyle(LLA.Color.ink)
        if let lede {
          Text(lede).font(LLAFont.small).foregroundStyle(LLA.Color.muted).padding(.top, LLA.Space.xs)
        }
        VStack(alignment: .leading, spacing: LLA.Space.s) { content }
          .padding(.top, LLA.Space.l)
        LLASheetBar(confirmTitle: confirmTitle, disabled: disabled, cancel: cancel, confirm: confirm)
          .padding(.top, LLA.Space.xl)
      }
      .padding(LLA.Space.xl)
      .frame(width: 480)
      .background(LLA.Color.bg)
      .tint(LLA.Color.accent)
    #endif
  }
}
