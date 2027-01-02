import ClaudeAdapter
import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite(.serialized) @MainActor struct ConnectionsModelTests {
  @Test func catalogUsesAReferenceAndFailedSaveReleasesIt() async throws {
    let transport = ScriptedTransport()
    let model = try await Phone.macModel(transport)
    defer { Task { await model.disconnect() } }
    let ref = "secret:catalog-test"
    let stored = CredentialAdd.Result(reference: ref, label: "Agent Protocol")
    let list = ConnectionCatalog.Result(agents: [.init(id: "/Chat#graph", name: "Chat")])
    transport.script(.credentialAdd, [.result(try JSONValue(encoding: stored))])
    transport.script(.connectionCatalog, [.result(try JSONValue(encoding: list))])
    transport.script(.connectionAdd, [.failure(HistoricalActionFixture.cutover)])
    let removed = CredentialRemove.Result(removed: true)
    transport.script(.credentialRemove, [.result(try JSONValue(encoding: removed))])
    let config = ConnectionCatalog.Params(
      url: "https://example.invalid", peerProfile: .agentProtocol, authMode: .header,
      authHeaderName: "X-Api-Key")
    let selection = await model.discoverProtocolAgents(config, key: "private-fixture")
    let (bound, agents) = try #require(selection)
    #expect(agents == list.agents)
    #expect(transport.recorded(.credentialAdd).first?.params["temporary"] == .bool(true))
    let saved = await model.saveProtocolSelection(bound, agentId: agents[0].id, label: "Remote")
    #expect(!saved)
    let catalog = try #require(transport.recorded(.connectionCatalog).first)
    let add = try #require(transport.recorded(.connectionAdd).first)
    for params in [catalog.params, add.params] {
      #expect(params["authReference"] == .string(ref))
      #expect(params["authHeaderName"] == .string("X-Api-Key"))
      #expect(params["authMode"] == .string("header"))
      #expect(!String(describing: params).contains("private-fixture"))
    }
    #expect(add.params["agentId"] == .string("/Chat#graph"))
    #expect(add.params["route"] == nil)
    #expect(transport.recorded(.credentialRemove).first?.params["reference"] == .string(ref))
  }

  @Test func protocolCardsUseOnlyAuthorizedChoicesAndSeparateUncertainEffects() {
    var request = RuntimeRequest(
      id: "protocol.prompt.test", nativeRequestId: "local", threadId: "thread", adapterGeneration: 0,
      kind: .toolPermission,
      payload: ["allowedDecisions": ["once", "always", "deny"], "allowAlways": false])
    let choices = RequestChoices.protocolChoices(request)
    #expect(choices.map(\.decision) == [.allowOnce, .deny])
    request.payload = ["allowedDecisions": ["once", "deny"], "expired": true]
    #expect(RequestChoices.protocolChoices(request).map(\.label) == ["Abandon request"])
    request.kind = .unknown
    #expect(RequestChoices.protocolChoices(request).isEmpty)
    let item = DisplayItem(
      id: "protocol.v1.message", threadId: "thread", role: .assistant, type: "agentMessage",
      payload: ["partial": true, "effectsUncertain": true], sequence: 1, provenance: .snapshot)
    #expect(TranscriptRow.note(for: item) == "Partial reply. External effects are uncertain.")
  }

  @Test func aGrowingProtocolReplyHasNoPartialNote() {
    func note(live: Bool, uncertain: Bool) -> String? {
      var payload: [String: JSONValue] = ["text": "Growing", "partial": true]
      if live { payload["live"] = true }
      if uncertain { payload["effectsUncertain"] = true }
      let item = DisplayItem(
        id: "protocol.v1.message", threadId: "thread", turnId: nil, role: .assistant, type: "agentMessage",
        payload: .object(payload), sequence: 1, provenance: .live)
      return TranscriptRow.note(for: item)
    }
    #expect(note(live: true, uncertain: false) == nil)
    #expect(note(live: true, uncertain: true) == "External effects are uncertain.")
    #expect(note(live: false, uncertain: false) == "Partial reply.")
    #expect(note(live: false, uncertain: true) == "Partial reply. External effects are uncertain.")
  }

  @Test func usageArrivesAfterACheck() async throws {
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model
    let codex = try #require(
      await model.addConnection(kind: .codex, label: "Codex", executablePath: fakeCodex))
    try await waitUntil("usage") { model.usage[codex.id]?.reading?.fiveHour?.usedPercent == 62 }
    #expect(model.usage[codex.id]?.reading?.weekly?.usedPercent == 31)
    #expect(model.checks[codex.id] == nil)
  }

  @Test func removalTakesTheConnectionOutOfSettingsAndNewThreads() async throws {
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model
    let profile = try #require(
      await model.addConnection(kind: .codex, label: "Temporary", executablePath: fakeCodex))
    #expect(model.enabledConnections.contains { $0.id == profile.id })
    model.connectionFilter = profile.id
    await model.removeConnection(profile)
    #expect(model.connectionFilter == nil)
    #expect(model.connection(id: profile.id)?.enabled == false)
    #expect(!model.enabledConnections.contains { $0.id == profile.id })
    #expect(!model.conversationReadyConnections.contains { $0.id == profile.id })
  }

  @Test func renameUpdatesTheList() async throws {
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model
    let codex = try #require(
      await model.addConnection(kind: .codex, label: "Codex", executablePath: fakeCodex))
    #expect(await model.updateConnection(id: codex.id, label: "Work Codex", apiKey: nil, clearKey: false))
    #expect(model.connections.first { $0.id == codex.id }?.label == "Work Codex")
  }

  @Test func checkProgressFollowsTheAttemptEvents() async throws {
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model
    let event = AdapterEvent.connectionChanged(
      connectionId: "c", status: .connecting, authStatus: .unknown, transport: .disconnected, attempt: 2,
      attempts: 3)
    model.apply(event)
    #expect(model.checks["c"] == ConnectionCheck(attempt: 2, attempts: 3))
    model.apply(
      AdapterEvent.connectionChanged(
        connectionId: "c", status: .ready, authStatus: .authenticated, transport: .connected))
    #expect(model.checks["c"] == nil)
  }

  /// What Claude's adapter says when one thread's process exits changes nothing of its connection: the
  /// sign-in and status stay as they were, and a check in progress goes on.
  @Test(arguments: [AuthStatus.authenticated, .required])
  func aThreadsExitLeavesItsConnectionAlone(signIn: AuthStatus) async throws {
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model
    let codex = try #require(
      await model.addConnection(kind: .codex, label: "Codex", executablePath: fakeCodex))
    model.apply(
      .connectionChanged(
        connectionId: codex.id, status: .connecting, authStatus: signIn, transport: .disconnected,
        attempt: 2, attempts: 3))
    var tracker = ClaudeTurnTracker(connectionId: codex.id, sessionId: "s1", generation: 1)
    for event in tracker.processExited(status: "exited(0)") { model.apply(event) }
    let connection = try #require(model.connections.first { $0.id == codex.id })
    #expect(connection.authStatus == signIn)
    #expect(connection.status == .connecting)
    #expect(model.checks[codex.id] == ConnectionCheck(attempt: 2, attempts: 3))
  }

  @Test func aBackgroundCheckLeavesTheModelFreeAndSkipsARecentOne() async throws {
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model
    let codex = try #require(
      await model.addConnection(kind: .codex, label: "Codex", executablePath: fakeCodex))
    #expect(await model.checkInBackground(id: codex.id))
    #expect(model.busy == false)
    #expect(await model.checkInBackground(id: codex.id) == false)
  }

  @Test func aSnapshotClearsCheckProgress() async throws {
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model
    model.apply(
      AdapterEvent.connectionChanged(
        connectionId: "c", status: .connecting, authStatus: .unknown, transport: .disconnected, attempt: 2,
        attempts: 3))
    #expect(model.checks["c"] != nil)
    try await model.refreshSnapshot()
    #expect(model.checks.isEmpty)
  }

  @Test func aConnectionChangeWithTheConnectionUpdatesTheList() async throws {
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model
    let codex = try #require(
      await model.addConnection(kind: .codex, label: "Codex", executablePath: fakeCodex))
    var renamed = codex
    renamed.label = "Renamed elsewhere"
    var event = AdapterEvent.connectionChanged(
      connectionId: codex.id, status: .ready, authStatus: .authenticated, transport: .disconnected)
    event.payload = .object(
      (event.payload.objectValue ?? [:]).merging(["connection": try JSONValue(encoding: renamed)]) { _, new in
        new
      })
    model.apply(event)
    #expect(model.connections.first { $0.id == codex.id }?.label == "Renamed elsewhere")
  }

  @Test func aUsageEventWithTheWholeUsageReplacesIt() async throws {
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model
    let usage = ConnectionUsage(connectionId: "c", tokens: TokenTotals(today: 7, week: 22))
    model.apply(
      AdapterEvent(kind: .usageChanged, connectionId: "c", payload: ["usage": try JSONValue(encoding: usage)])
    )
    #expect(model.usage["c"] == usage)
  }
}
