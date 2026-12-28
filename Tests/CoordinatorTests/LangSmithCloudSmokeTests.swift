import Foundation
import Testing
import WorkspaceProtocol

@testable import Coordinator

struct LangSmithCloudSmokeTests {
  private let f = CloudFixture()
  private let thread = UUID()
  private let marker = UUID()
  private let assistant = UUID()
  private var threadID: JSONValue { .string(thread.uuidString.lowercased()) }
  private var assistantID: JSONValue { .string(assistant.uuidString.lowercased()) }
  private var path: String { "/threads/" + thread.uuidString.lowercased() }
  private var owner: JSONValue {
    ["thread_id": threadID, "metadata": ["b4:owner": "trial-owner"], "status": "idle"]
  }
  private var run: JSONValue {
    [
      "thread_id": threadID, "assistant_id": assistantID, "status": "success",
      "metadata": ["b4_access_checked_v1": f.latest],
    ]
  }
  private var active: JSONValue {
    f.server(["latest_revision_id": f.latest, "active_revision_id": f.latest])
  }
  private var assistantList: JSONValue { [["graph_id": "hello", "assistant_id": assistantID]] }
  private var messageList: [JSONValue] {
    let call: JSONValue = ["id": "call_1", "name": "greet", "args": ["name": "Ada"]]
    let result = #"{"marker":"\#(marker.uuidString)","message":"Hello, Ada!"}"#
    return [
      ["type": "human", "content": "Greet Ada"],
      [
        "type": "constructor", "id": ["langchain_core", "messages", "AIMessage"],
        "kwargs": ["content": "", "tool_calls": [call]],
      ],
      ["type": "tool", "data": ["name": "greet", "content": .string(result), "tool_call_id": "call_1"]],
      ["type": "ai", "content": [["type": "text", "text": "Hello, Ada!"]]],
    ]
  }

  private var notesAssistant: JSONValue {
    [["graph_id": "release-notes", "assistant_id": assistantID]]
  }

  private func notes(
    version: String = "1.0.0", tool: String = "changelog", callID: String = "ch_1",
    proof: UUID? = nil, changes: [String] = ["Fixed import retries", "Added CSV export"],
    draft: String = "Release 1.0.0\n- Fixed import retries\n- Added CSV export"
  ) throws -> [JSONValue] {
    let call: JSONValue = [
      "id": .string(callID), "name": .string(tool), "args": ["version": .string(version)],
    ]
    let result: JSONValue = [
      "marker": .string((proof ?? marker).uuidString), "changes": .array(changes.map(JSONValue.string)),
    ]
    let text = String(decoding: try JSONCoding.encoder.encode(result), as: UTF8.self)
    return [
      ["role": "user", "content": "Draft release notes for 1.0.0"],
      ["type": "ai", "tool_calls": [call]],
      [
        "type": "tool", "name": "changelog", "content": .string(text),
        "tool_call_id": .string(callID),
      ],
      ["role": "assistant", "content": .string(draft)],
    ]
  }

  private func replies(
    recovering: Bool = false, notes: [JSONValue]? = nil, assistants: JSONValue? = nil, peerRead: Int = 404,
    runs: JSONValue? = nil, state: [JSONValue]? = nil, final: JSONValue? = nil
  ) -> [(Int, JSONValue)] {
    let graph = notes == nil ? assistantList : notesAssistant
    let messages = notes ?? messageList
    var responses: [(Int, JSONValue)] = [
      (200, active), (200, f.build("DEPLOYED")),
      (200, assistants ?? graph), (200, graph),
    ]
    if !recovering { responses.append((200, owner)) }
    responses += [(200, owner), (401, .null), (peerRead, .null)]
    if !recovering {
      responses += [
        (403, .null), (401, .null), (404, .null), (401, .null), (404, .null),
        (200, ["messages": .array(messages)]),
      ]
    }
    responses += [
      (200, runs ?? [run]), (200, ["values": ["messages": .array(state ?? messages)]]),
      (200, final ?? active), (200, f.build("DEPLOYED")),
    ]
    return responses
  }

  private func verify(
    _ wire: CloudWire, recover: Bool = false, profile: DeploymentProfile = .hello,
    expectedAssistant: UUID? = nil
  ) async throws -> LangSmithDeployment.Smoke {
    var destination = f.destination
    destination.profile = profile
    destination.expectedAssistant = expectedAssistant
    let identities = CloudBindings(modelKey: "", owner: f.bindings.owner, peer: f.bindings.peer)
    return try await wire.client.verify(
      destination, revision: f.revision, bindings: identities, marker: marker, threadID: thread,
      recover: recover)
  }

  private let graphID = "reports_sQ4_u2026"

  private func discover(_ wire: CloudWire, graph: String? = nil) async throws -> UUID {
    var destination = f.destination
    destination.profile = .project
    let bindings = CloudBindings(modelKey: "", owner: f.bindings.owner, peer: f.bindings.peer)
    return try await wire.client.discover(
      destination, revision: f.revision, bindings: bindings, graphID: graph ?? graphID)
  }

  private func discoveryReplies(
    first: JSONValue? = nil, second: JSONValue? = nil, anonymous: Int = 401, final: JSONValue? = nil
  ) -> [(Int, JSONValue)] {
    let one: JSONValue = [["graph_id": .string(graphID), "assistant_id": assistantID]]
    return [
      (200, active), (200, f.build("DEPLOYED")),
      (200, first ?? one), (200, second ?? one), (anonymous, .null),
      (200, final ?? active), (200, f.build("DEPLOYED")),
    ]
  }

  @Test func projectDiscoveryOnlyReadsTheReviewedGraphBetweenServingChecks() async throws {
    let wire = CloudWire(discoveryReplies())
    let id = try await discover(wire)
    #expect(id == assistant)
    let requests = await wire.requests
    try #require(requests.count == 7)
    let paths = [
      f.controlPath, f.controlPath + "/revisions/" + f.revision.revisionId.uuidString.lowercased(),
    ]
    #expect(requests.prefix(2).compactMap { $0.url?.path } == paths)
    #expect(requests.suffix(2).compactMap { $0.url?.path } == paths)
    let tokens: [String?] = ["Bearer owner-test", "Bearer peer-test", nil]
    let body: JSONValue = ["graph_id": .string(graphID), "limit": 2]
    for (request, token) in zip(requests[2...4], tokens) {
      #expect(request.httpMethod == "POST")
      #expect(request.url?.absoluteString == "https://hello-test-abcd.us.langgraph.app/assistants/search")
      #expect(request.value(forHTTPHeaderField: "Authorization") == token)
      #expect(request.value(forHTTPHeaderField: "X-Api-Key") == nil)
      #expect(request.value(forHTTPHeaderField: "X-Tenant-Id") == nil)
      #expect(try f.body(request) == body)
    }
  }

  @Test func projectDiscoveryRejectsMissingAmbiguousSubstitutedOrPublicAssistants() async throws {
    let item: JSONValue = ["graph_id": .string(graphID), "assistant_id": assistantID]
    let other: JSONValue = ["graph_id": .string(graphID), "assistant_id": .string(UUID().uuidString)]
    let fixtures = [
      discoveryReplies(first: []), discoveryReplies(first: assistantList),
      discoveryReplies(first: [item, other]), discoveryReplies(second: [item, item]),
      discoveryReplies(second: [other]), discoveryReplies(second: notesAssistant),
      discoveryReplies(first: [["graph_id": .string(graphID), "assistant_id": "invalid"]]),
      discoveryReplies(anonymous: 200), discoveryReplies(anonymous: 403),
    ]
    for replies in fixtures {
      let wire = CloudWire(replies)
      await #expect(throws: CloudFailure.verification) { try await discover(wire) }
      #expect(
        await wire.requests.allSatisfy { $0.httpMethod == "GET" || $0.url?.path == "/assistants/search" })
    }
  }

  @Test func projectDiscoveryFailsOnDriftAndRejectsInvalidRequestsBeforeContact() async {
    let drift = f.server([
      "latest_revision_id": f.latest, "active_revision_id": f.latest,
      "url": "https://hello-test-changed.us.langgraph.app",
    ])
    let before = CloudWire([(200, f.server())])
    await #expect(throws: CloudFailure.drift) { try await discover(before) }
    #expect(await before.requests.count == 1)
    let after = CloudWire(discoveryReplies(final: drift))
    await #expect(throws: CloudFailure.drift) { try await discover(after) }
    let none = CloudWire([])
    await #expect(throws: CloudFailure.refused) { try await verify(none, profile: .project) }
    for invalid in ["", "/reports#agent", "a b", "a\n"] {
      await #expect(throws: CloudFailure.refused) { try await discover(none, graph: invalid) }
    }
    let repeated = CloudBindings(modelKey: "", owner: f.bindings.owner, peer: f.bindings.owner)
    await #expect(throws: CloudFailure.refused) {
      try await none.client.discover(
        f.destination, revision: f.revision, bindings: repeated, graphID: graphID)
    }
    #expect(await none.requests.isEmpty)
  }

  @Test func changedAssistantStopsBeforeAnyThreadOperation() async {
    for recover in [false, true] {
      let wire = CloudWire(replies(recovering: recover))
      await #expect(throws: CloudFailure.verification) {
        try await verify(wire, recover: recover, expectedAssistant: UUID())
      }
      let requests = await wire.requests
      #expect(requests.count == 4)
      #expect(requests.dropFirst(2).allSatisfy { $0.url?.path == "/assistants/search" })
    }
  }

  @Test func releaseNotesProvesTheDraftFromTheChangelogAndRecoversReadOnly() async throws {
    let messages = try notes()
    let wire = CloudWire(replies(notes: messages))
    let smoke = try await verify(wire, profile: .releaseNotes, expectedAssistant: assistant)
    #expect(smoke.invoked == assistant && smoke.matches(marker: marker))
    let runtime = await wire.requests.filter { $0.url?.host == "hello-test-abcd.us.langgraph.app" }
    try #require(runtime.count == 14)
    for search in runtime.prefix(2) {
      #expect(search.url?.path == "/assistants/search")
      #expect(try f.body(search)["graph_id"] == "release-notes")
    }
    let invocation = try f.body(runtime[11])
    #expect(invocation["assistant_id"] == assistantID)
    let prompt = try #require(invocation["input"]?["messages"]?.arrayValue?.first?["content"]?.stringValue)
    #expect(prompt.contains("changelog") && prompt.contains("1.0.0"))
    #expect(!prompt.contains("CSV export") && !prompt.contains("import retries"))
    #expect(!prompt.contains(marker.uuidString))
    let recovery = CloudWire(replies(recovering: true, notes: messages))
    let resumed = try await verify(recovery, recover: true, profile: .releaseNotes)
    #expect(resumed.invoked == smoke.invoked && resumed.matches(marker: marker))
    let sent = await recovery.requests
    #expect(sent.allSatisfy { $0.httpMethod == "GET" || $0.url?.path == "/assistants/search" })
  }

  @Test func releaseNotesRejectsSubstitutedDirectAndPersistedEvidence() async throws {
    let good = try notes()
    var duplicateTool = good
    let call = try #require(good[1]["tool_calls"]?.arrayValue?.first)
    duplicateTool[1] = ["type": "ai", "tool_calls": [call, call]]
    let invalid = try [
      notes(tool: "greet"), notes(version: "2.0.0"), notes(proof: UUID()),
      notes(changes: ["Added CSV export"]), notes(changes: ["Fixed import retries", "Added XML export"]),
      notes(draft: "Release 1.0.0\n- Fixed import retries"),
      notes(draft: "Release 1.0.0\n- Fixed import retries\n- Added CSV export\n- Invented change"),
      duplicateTool, messageList,
    ]
    for wrong in invalid {
      let direct = CloudWire(replies(notes: wrong, state: good))
      await #expect(throws: CloudFailure.verification) { try await verify(direct, profile: .releaseNotes) }
      let saved = CloudWire(replies(recovering: true, notes: good, state: wrong))
      await #expect(throws: CloudFailure.verification) {
        try await verify(saved, recover: true, profile: .releaseNotes)
      }
    }
    let replaced = CloudWire(replies(notes: good, state: try notes(callID: "other")))
    await #expect(throws: CloudFailure.verification) { try await verify(replaced, profile: .releaseNotes) }
  }

  @Test func releaseNotesRecoveryRequiresOriginalGraphOwnerAndAssistant() async throws {
    let messages = try notes()
    var other = try #require(run.objectValue)
    other["assistant_id"] = .string(UUID().uuidString)
    let fixtures = [
      replies(recovering: true, notes: messages, assistants: assistantList),
      replies(recovering: true, notes: messages, peerRead: 200),
      replies(recovering: true, notes: messages, runs: [.object(other)]),
      replies(recovering: true, notes: messages, runs: [run, run]),
    ]
    for fixture in fixtures {
      let wire = CloudWire(fixture)
      await #expect(throws: CloudFailure.self) {
        try await verify(wire, recover: true, profile: .releaseNotes)
      }
      #expect(
        await wire.requests.allSatisfy { $0.httpMethod == "GET" || $0.url?.path == "/assistants/search" })
    }
  }

  @Test func runtimeProbeRequiresFreshAdmissionAfterControlChecks() async {
    let wire = CloudWire(replies())
    await #expect(throws: CloudFailure.refused) {
      try await wire.client.verify(
        f.admitting(2), revision: f.revision, bindings: f.bindings, marker: marker,
        threadID: thread, recover: false)
    }
    #expect(await wire.requests.count == 2)
  }

  @Test func requiresTheAuthenticatedTurnItsSavedStateAndAllAccessChecks() async throws {
    let wire = CloudWire(replies())
    let smoke = try await verify(wire)
    #expect(smoke.discovered == [assistant])
    #expect(smoke.invoked == assistant)
    #expect(smoke.marker == marker)
    #expect(smoke.authenticated && smoke.toolObserved && smoke.replyVerified)
    #expect(smoke.denied == Set(LangSmithDeployment.AccessProbe.allCases))
    let sent = await wire.requests
    let calls = sent.filter { $0.url?.host == "hello-test-abcd.us.langgraph.app" }
    try #require(calls.count == 14)
    for request in calls {
      #expect(request.value(forHTTPHeaderField: "X-Api-Key") == nil)
      #expect(request.value(forHTTPHeaderField: "X-Tenant-Id") == nil)
    }
    let check = try f.body(calls[0])
    #expect(calls[0].url?.path == "/assistants/search")
    #expect(check["graph_id"] == "hello")
    #expect(check["limit"] == 2)
    #expect(calls[2].url?.path == "/threads")
    #expect(try f.body(calls[2])["thread_id"] == threadID)
    for token in [nil, "Bearer peer-test"] {
      let probes = calls.filter {
        $0.value(forHTTPHeaderField: "Authorization") == token && $0.url?.path != "/assistants/search"
      }
      #expect(probes.compactMap(\.httpMethod) == ["GET", "PATCH", "POST"])
      #expect(probes.compactMap(\.url?.path) == [path, path, path + "/runs/wait"])
    }
    let invocation = calls[11]
    #expect(invocation.value(forHTTPHeaderField: "Authorization") == "Bearer owner-test")
    #expect(invocation.url?.path == path + "/runs/wait")
    let body = try f.body(invocation)
    #expect(body["assistant_id"] == assistantID)
    #expect(body["if_not_exists"] == "reject")
    #expect(body["metadata"]?["b4_access_checked_v1"] == f.latest)
    #expect(calls[12].url?.path == path + "/runs")
    #expect(calls[13].url?.path == path + "/state")
  }

  @Test func interruptedObservationReadsEvidenceWithoutRepeatingAnInvocation() async throws {
    let wire = CloudWire(replies(recovering: true))
    let smoke = try await verify(wire, recover: true)
    #expect(smoke.invoked == assistant)
    let sent = await wire.requests
    #expect(sent.allSatisfy { $0.httpMethod == "GET" || $0.url?.path == "/assistants/search" })
    var fields = try #require(run.objectValue)
    fields.removeValue(forKey: "metadata")
    let unproven = CloudWire(replies(recovering: true, runs: [.object(fields)]))
    await #expect(throws: CloudFailure.self) { try await verify(unproven, recover: true) }
  }

  @Test func rejectsIncompleteOrMismatchedEvidenceEvenOnHTTPSuccess() async throws {
    var badMarker = messageList
    badMarker[2] = ["type": "tool", "tool_call_id": "call_1", "content": "Hello, Ada!"]
    var badCall = messageList
    badCall[1] = ["type": "ai", "tool_calls": [["name": "greet", "args": ["name": "Ada"], "id": "other"]]]
    var badReply = messageList
    badReply[3] = ["type": "ai", "content": "Hello, Pat!"]
    var failed = try #require(run.objectValue)
    failed["status"] = "error"
    let fixtures = [
      replies(assistants: []),
      replies(assistants: [["graph_id": "/hello#agent", "assistant_id": assistantID]]),
      replies(peerRead: 200), replies(peerRead: 401), replies(runs: [.object(failed)]),
      replies(runs: [run, run]),
      replies(state: badMarker), replies(state: badCall), replies(state: badReply),
      replies(
        final: f.server(["latest_revision_id": .string(UUID().uuidString), "active_revision_id": f.latest])),
    ]
    for fixture in fixtures {
      await #expect(throws: CloudFailure.self) { try await verify(CloudWire(fixture)) }
    }
  }
}
