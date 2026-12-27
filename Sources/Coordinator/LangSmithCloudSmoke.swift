import Foundation
import WorkspaceProtocol

extension LangSmithCloud {
  /// Read both identities on each side of the smoke. A successful invocation
  /// is inconclusive if the active server or its destination changed mid-run.
  private func serving(
    _ destination: CloudDestination, _ revision: LangSmithDeployment.Revision
  ) async throws -> URL {
    guard let server = try await inspect(destination, id: revision.deploymentId),
      server.latest == revision.revisionId, server.active == revision.revisionId,
      !server.failed, let endpoint = server.endpoint
    else { throw CloudFailure.drift }
    return endpoint
  }

  func verify(
    _ destination: CloudDestination, revision: LangSmithDeployment.Revision, bindings: CloudBindings,
    marker: UUID, threadID: UUID, recover: Bool
  ) async throws -> LangSmithDeployment.Smoke {
    let tokens = [bindings.owner, bindings.peer, destination.apiKey]
    guard Set(tokens).count == tokens.count, tokens.allSatisfy(Self.validCredential) else {
      throw CloudFailure.refused
    }
    let endpoint = try await serving(destination, revision)
    let owner = bindings.owner
    let peer = bindings.peer
    let thread = threadID.uuidString.lowercased()
    let path = "threads/" + thread
    let revisionID = JSONValue.string(revision.revisionId.uuidString.lowercased())

    func call(
      _ method: String, _ path: String, _ token: String?, _ body: JSONValue? = nil,
      denied: Int? = nil
    ) async throws -> JSONValue {
      var action = try request(method, endpoint.appendingPathComponent(path), body: body)
      if let token { action.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
      let response = try await send(action, for: destination)
      if response.status >= 500 || response.status == 429 { throw CloudFailure.unavailable }
      if let denied {
        guard response.status == denied else { throw CloudFailure.verification }
        return .null
      }
      guard [200, 201].contains(response.status) else {
        if recover && response.status == 404 { throw CloudFailure.unavailable }
        throw CloudFailure.verification
      }
      return try response.json()
    }

    func discover(_ token: String) async throws -> UUID {
      let result = try await call("POST", "assistants/search", token, ["graph_id": "hello", "limit": 2])
      guard let matches = result.arrayValue, matches.count == 1, matches[0]["graph_id"] == "hello",
        let id = matches[0]["assistant_id"]?.stringValue.flatMap(UUID.init(uuidString:))
      else { throw CloudFailure.verification }
      return id
    }

    let assistant = try await discover(owner)
    // Peer denial only counts after authenticating it against the same graph.
    guard try await discover(peer) == assistant else { throw CloudFailure.verification }
    if !recover {
      let created = try await call(
        "POST", "threads", owner, ["thread_id": .string(thread), "if_exists": "raise"])
      guard created["thread_id"]?.stringValue.flatMap(UUID.init(uuidString:)) == threadID
      else { throw CloudFailure.verification }
    }
    let saved = try await call("GET", path, owner)
    guard saved["thread_id"]?.stringValue.flatMap(UUID.init(uuidString:)) == threadID,
      saved["metadata"]?["b4:owner"] == "trial-owner"
    else { throw CloudFailure.verification }
    _ = try await call("GET", path, nil, denied: 401)
    _ = try await call("GET", path, peer, denied: 404)

    if !recover {
      _ = try await call("PATCH", path, owner, ["metadata": ["b4:owner": "trial-peer"]], denied: 403)
      let update: JSONValue = ["metadata": ["probe": true]]
      _ = try await call("PATCH", path, nil, update, denied: 401)
      _ = try await call("PATCH", path, peer, update, denied: 404)

      let prompt =
        "Use the greet tool once with name Ada. Respond with just the greeting it returns, without the marker."
      var invocation: [String: JSONValue] = [
        "assistant_id": .string(assistant.uuidString.lowercased()),
        "input": ["messages": [["role": "user", "content": .string(prompt)]]],
        "config": ["recursion_limit": 8], "if_not_exists": "reject",
      ]
      _ = try await call("POST", path + "/runs/wait", nil, .object(invocation), denied: 401)
      _ = try await call("POST", path + "/runs/wait", peer, .object(invocation), denied: 404)

      // Attach this only after every denial succeeded. A lost owner response
      // can then be recovered from this exact thread without issuing a run.
      invocation["metadata"] = ["b4_access_checked_v1": revisionID]
      let result = try await call("POST", path + "/runs/wait", owner, .object(invocation))
      try Self.checkGreeting(result, marker: marker)
    }

    let runs = try await call("GET", path + "/runs", owner)
    guard let history = runs.arrayValue, history.count == 1,
      history[0]["thread_id"]?.stringValue.flatMap(UUID.init(uuidString:)) == threadID,
      history[0]["assistant_id"]?.stringValue.flatMap(UUID.init(uuidString:)) == assistant,
      history[0]["metadata"]?["b4_access_checked_v1"] == revisionID
    else { throw recover ? CloudFailure.unavailable : CloudFailure.verification }
    if ["pending", "running"].contains(history[0]["status"]?.stringValue ?? "") {
      throw CloudFailure.unavailable
    }
    guard history[0]["status"] == "success" else { throw CloudFailure.verification }
    let state = try await call("GET", path + "/state", owner)
    try Self.checkGreeting(state["values"], marker: marker)
    guard try await serving(destination, revision) == endpoint else { throw CloudFailure.drift }
    return LangSmithDeployment.Smoke(
      discovered: [assistant], invoked: assistant, marker: marker, authenticated: true,
      toolObserved: true, replyVerified: true, denied: Set(LangSmithDeployment.AccessProbe.allCases))
  }

  /// LangChain serializes messages as plain values, {type,data}, or constructors.
  /// Require a real tool call, its matching result and an independent final reply.
  private struct Message {
    let role: String
    let fields: JSONValue

    init(_ raw: JSONValue) {
      fields = raw["kwargs"] ?? raw["data"] ?? raw
      if raw["type"] == "constructor" {
        role = raw["id"]?.arrayValue?.last?.stringValue ?? ""
      } else {
        role = raw["type"]?.stringValue ?? raw["role"]?.stringValue ?? ""
      }
    }

    var content: String? {
      if let text = fields["content"]?.stringValue { return text }
      guard let blocks = fields["content"]?.arrayValue, blocks.count == 1, blocks[0]["type"] == "text"
      else { return nil }
      return blocks[0]["text"]?.stringValue
    }
  }

  private static func checkGreeting(_ values: JSONValue?, marker: UUID) throws {
    guard let messages = values?["messages"]?.arrayValue, messages.count == 4,
      values?["__error__"] == nil
    else { throw CloudFailure.verification }
    let row = messages.map(Message.init)
    let ai = ["AIMessage", "ai", "assistant"]
    guard ["HumanMessage", "human", "user"].contains(row[0].role),
      ai.contains(row[1].role), let calls = row[1].fields["tool_calls"]?.arrayValue,
      calls.count == 1, calls[0]["name"] == "greet", calls[0]["args"] == ["name": "Ada"],
      let id = calls[0]["id"]?.stringValue, !id.isEmpty,
      ["ToolMessage", "tool"].contains(row[2].role), row[2].fields["tool_call_id"]?.stringValue == id,
      row[2].fields["status"] != "error", let content = row[2].content,
      let result = try? JSONCoding.decoder.decode(JSONValue.self, from: Data(content.utf8)),
      result["marker"]?.stringValue.flatMap(UUID.init(uuidString:)) == marker,
      result["message"] == "Hello, Ada!", ai.contains(row[3].role),
      (row[3].fields["tool_calls"]?.arrayValue ?? []).isEmpty,
      row[3].content?.trimmingCharacters(in: .whitespacesAndNewlines) == "Hello, Ada!"
    else { throw CloudFailure.verification }
  }
}
