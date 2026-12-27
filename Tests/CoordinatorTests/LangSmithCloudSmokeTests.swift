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

  private func replies(
    recovering: Bool = false, assistants: JSONValue? = nil, peerRead: Int = 404,
    runs: JSONValue? = nil, state: [JSONValue]? = nil, final: JSONValue? = nil
  ) -> [(Int, JSONValue)] {
    var responses: [(Int, JSONValue)] = [
      (200, active), (200, f.build("DEPLOYED")),
      (200, assistants ?? assistantList), (200, assistantList),
    ]
    if !recovering { responses.append((200, owner)) }
    responses += [(200, owner), (401, .null), (peerRead, .null)]
    if !recovering {
      responses += [
        (403, .null), (401, .null), (404, .null), (401, .null), (404, .null),
        (200, ["messages": .array(messageList)]),
      ]
    }
    responses += [
      (200, runs ?? [run]), (200, ["values": ["messages": .array(state ?? messageList)]]),
      (200, final ?? active), (200, f.build("DEPLOYED")),
    ]
    return responses
  }

  private func verify(_ wire: CloudWire, recover: Bool = false) async throws -> LangSmithDeployment.Smoke {
    let identities = CloudBindings(modelKey: "", owner: f.bindings.owner, peer: f.bindings.peer)
    return try await wire.client.verify(
      f.destination, revision: f.revision, bindings: identities, marker: marker, threadID: thread,
      recover: recover)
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
