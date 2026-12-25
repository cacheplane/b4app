import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

/// What each of the composer's four choices says, and what the provider's and the model's own menus
/// list. Environments and connections are `Phone`'s: Atlas has two folders, Borealis one.
@Suite(.serialized) @MainActor struct ComposerChoicesTests {
  typealias Choice = ComposerChoices.Choice

  private static func thread(
    _ connectionId: String, model chosen: String? = nil, permission: String? = nil
  ) -> ConversationThread {
    var thread = PhoneFixture.thread("t1", owner: nil)
    thread.connectionId = connectionId
    thread.model = chosen
    thread.permission = permission
    thread.environmentId = "p2"
    return thread
  }

  /// A Mac that may start B4 agents: one managed in Atlas, one attached and one remote, beside Claude Code.
  static func modelWithAgents() async throws -> WorkspaceModel {
    var attached = HistoricalActionFixture.staged(owner: nil)
    attached.id = "attached"
    attached.agentId = "support"
    attached.peerProfile = .b4
    attached.b4Mode = .attachedLocal
    var managed = attached
    managed.id = "managed"
    managed.agentId = "research"
    managed.b4Mode = .managedLocal
    managed.localServerId = "server"
    managed.environmentId = "p1"
    var remote = attached
    remote.id = "remote"
    remote.agentId = "triage"
    remote.b4Mode = .remote
    let claude = try #require(Phone.macConnections.first { $0.id == "claude-1" })
    let model = try await Phone.macModel(
      ScriptedTransport(), connections: [claude, attached, managed, remote])
    let hub = "https://hub.test.b4.run"
    model.allowsProtocolExecution = { $0 == hub }
    model.accountStatus = .init(
      state: .signedIn, account: .init(id: "test", displayName: "Test", orgName: "Test", hubURL: hub))
    return model
  }

  // MARK: The words

  @Test func aDraftWithNothingChosenUsesTheDefaultWords() async throws {
    let model = try await Phone.macModel(ScriptedTransport())
    let draft = NewThreadDraft(model: model, environmentId: nil)
    draft.selectRuntime(connectionId: "claude-1", model: nil)
    let c = ComposerChoices.of(.draft(draft), in: model)
    #expect(c.folder == Choice(text: "No folder", short: "No folder", spoken: "No folder", opens: true))
    #expect(
      c.provider == Choice(text: "Claude Code", short: "Claude Code", spoken: "Claude Code", opens: true))
    #expect(c.providerKind == .claude)
    #expect(c.model == Choice(text: "Default model", short: "Default", spoken: "Default model", opens: true))
    #expect(
      c.permission == Choice(text: "Permissions", short: "Permissions", spoken: "As configured", opens: true))
    await model.disconnect()
  }

  @Test func aDraftsChoicesAreNamed() async throws {
    let model = try await Phone.macModel(ScriptedTransport())
    let draft = NewThreadDraft(model: model, environmentId: "p1")
    draft.selectRuntime(connectionId: "claude-1", model: "opus")
    draft.selectPermission("plan")
    let c = ComposerChoices.of(.draft(draft), in: model)
    #expect(
      c.folder == Choice(text: "Atlas · atlas", short: "Atlas · atlas", spoken: "Atlas, atlas", opens: true))
    #expect(c.model == Choice(text: "Opus", short: "Opus", spoken: "Opus", opens: true))
    #expect(c.permission == Choice(text: "Plan mode", short: "Plan mode", spoken: "Plan mode", opens: true))
    await model.disconnect()
  }

  @Test func aB4AgentShowsOnlyItsNameAndFolder() async throws {
    let model = try await Self.modelWithAgents()
    let draft = NewThreadDraft(model: model, environmentId: "p1")
    draft.selectRuntime(connectionId: "managed", model: nil)
    let agent = try #require(draft.connection)
    let c = ComposerChoices.of(.draft(draft), in: model)
    #expect(model.startLabel(for: agent) == "research")
    #expect(c.provider == Choice(text: "research", short: "research", spoken: "research", opens: true))
    #expect(c.providerKind == .agentProtocol)
    #expect(c.folder?.text == "Atlas")
    #expect(c.model == nil)
    #expect(c.permission == nil)
    // An agent with no folder says so, and the folder still opens: the way back to a project.
    draft.selectRuntime(connectionId: "attached", model: nil)
    let standalone = ComposerChoices.of(.draft(draft), in: model)
    #expect(standalone.provider.text == "support")
    #expect(standalone.folder?.text == "No folder")
    #expect(standalone.folder?.opens == true)
    await model.disconnect()
  }

  @Test func aB4ThreadShowsOnlyItsRoutesName() async throws {
    let thread = Self.thread("b4-p1", model: "opus", permission: "plan")
    let model = try await Phone.macModel(ScriptedTransport(), threads: [thread])
    let agent = try #require(model.connection(id: "b4-p1"))
    let c = ComposerChoices.of(.thread(thread), in: model)
    #expect(c.provider.text == model.startLabel(for: agent))
    #expect(c.provider.opens == false)
    #expect(c.providerKind == .b4)
    #expect(c.folder == nil)
    #expect(c.model == nil)
    #expect(c.permission == nil)
    await model.disconnect()
  }

  @Test func aThreadsProviderIsFixed() async throws {
    let thread = Self.thread("claude-1", model: "sonnet")
    let model = try await Phone.macModel(ScriptedTransport(), threads: [thread])
    let c = ComposerChoices.of(.thread(thread), in: model)
    #expect(c.folder == nil)
    #expect(c.provider.text == "Claude Code")
    #expect(c.provider.opens == false)
    #expect(c.providerKind == .claude)
    #expect(c.model?.text == "Sonnet")
    #expect(c.model?.opens == true)
    #expect(c.permission?.text == "Permissions")
    #expect(c.permission?.opens == true)
    await model.disconnect()
  }

  @Test func noConnectionSaysNoRuntime() async throws {
    let none = Choice(text: "No runtime", short: "No runtime", spoken: "No runtime", opens: false)
    let empty = try await Phone.macModel(ScriptedTransport(), connections: [])
    let draft = NewThreadDraft(model: empty, environmentId: "p2")
    let thread = Self.thread("deleted", model: "opus", permission: "plan")
    let gone = try await Phone.macModel(ScriptedTransport(), threads: [thread])
    for c in [
      ComposerChoices.of(.draft(draft), in: empty), ComposerChoices.of(.thread(thread), in: gone),
    ] {
      #expect(c.provider == none)
      #expect(c.providerKind == nil)
      #expect(c.model == nil)
      #expect(c.permission == nil)
    }
    #expect(ComposerChoices.of(.draft(draft), in: empty).folder?.text == "Borealis")
    await empty.disconnect()
    await gone.disconnect()
  }

  /// The agent chosen is no longer offered: "No runtime" still opens, onto what is.
  @Test func noRuntimeOpensWhileThereIsOneToChoose() async throws {
    let model = try await Self.modelWithAgents()
    let draft = NewThreadDraft(model: model, environmentId: "p1")
    draft.selectProvider(connectionId: "managed")
    model.allowsProtocolExecution = { _ in false }
    #expect(draft.connection == nil)
    let c = ComposerChoices.of(.draft(draft), in: model)
    #expect(
      c.provider == Choice(text: "No runtime", short: "No runtime", spoken: "No runtime", opens: true))
    #expect(c.providerKind == nil)
    #expect(c.model == nil && c.permission == nil)
    let providers = ComposerPickerMenu(model: model, .draft(draft)).providerChoices
    #expect(providers.harness == [PickerChoice(title: "Claude Code", value: "claude-1", selected: false)])
    #expect(providers.local.isEmpty && providers.remote.isEmpty)
    await model.disconnect()
  }

  @Test func aModelTheRuntimeNoLongerListsIsShownByItsId() async throws {
    let thread = Self.thread("claude-1", model: "claude-old-1")
    let model = try await Phone.macModel(ScriptedTransport(), threads: [thread])
    let c = ComposerChoices.of(.thread(thread), in: model)
    #expect(c.model?.text == "claude-old-1")
    #expect(c.model?.short == "claude-old-1")
    await model.disconnect()
  }

  // MARK: The menus

  @Test func theProviderMenuNamesAgentsByTheirRoutes() async throws {
    let model = try await Self.modelWithAgents()
    let draft = NewThreadDraft(model: model, environmentId: "p1")
    draft.selectProvider(connectionId: "managed")
    let menu = ComposerPickerMenu(model: model, .draft(draft))
    let providers = menu.providerChoices
    #expect(providers.harness == [PickerChoice(title: "Claude Code", value: "claude-1", selected: false)])
    #expect(
      providers.local == [
        PickerChoice(title: "research", value: "managed", selected: true),
        PickerChoice(title: "support", value: "attached", selected: false),
      ])
    #expect(providers.remote == [PickerChoice(title: "triage", value: "remote", selected: false)])
    // A thread's provider is fixed: nothing to choose.
    let fixed = ComposerPickerMenu(model: model, .thread(Self.thread("claude-1"))).providerChoices
    #expect(fixed.harness.isEmpty && fixed.local.isEmpty && fixed.remote.isEmpty)
    await model.disconnect()
  }

  @Test func theModelMenuListsOnlyTheChosenProvidersModels() async throws {
    let model = try await Phone.macModel(ScriptedTransport())
    let draft = NewThreadDraft(model: model, environmentId: "p1")
    draft.selectRuntime(connectionId: "claude-1", model: "opus")
    let items = ComposerPickerMenu(model: model, .draft(draft)).modelChoices
    #expect(items.map(\.title) == ["Default model", "Opus", "Sonnet", "Haiku"])
    #expect(items.filter(\.selected).map(\.value) == ["opus"])
    // A thread offers the default only until a model is chosen.
    let unset = ComposerPickerMenu(model: model, .thread(Self.thread("claude-1"))).modelChoices
    #expect(unset.first == PickerChoice(title: "Default model", value: nil, selected: true))
    let set = ComposerPickerMenu(model: model, .thread(Self.thread("claude-1", model: "haiku")))
    #expect(set.modelChoices.map(\.title) == ["Opus", "Sonnet", "Haiku"])
    let gone = ComposerPickerMenu(model: model, .thread(Self.thread("deleted")))
    #expect(gone.modelChoices.isEmpty)
    await model.disconnect()
  }
}
