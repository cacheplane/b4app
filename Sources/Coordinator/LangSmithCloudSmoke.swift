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

  /// Generic projects expose only a discovery proof. Never create a thread
  /// or submit an input to an agent without a qualified invocation contract.
  func discover(
    _ destination: CloudDestination, revision: LangSmithDeployment.Revision, bindings: CloudBindings,
    graphID: String
  ) async throws -> UUID {
    guard graphID.wholeMatch(of: #/[A-Za-z0-9_-]+/#) != nil else { throw CloudFailure.refused }
    let endpoint = try await probeEndpoint(destination, revision, bindings)
    let assistant = try await matchingAssistant(
      destination, endpoint: endpoint, bindings: bindings, graphID: graphID, requirePrivateSearch: true)
    guard try await serving(destination, revision) == endpoint else { throw CloudFailure.drift }
    return assistant
  }

  private func probeEndpoint(
    _ destination: CloudDestination, _ revision: LangSmithDeployment.Revision, _ bindings: CloudBindings
  ) async throws -> URL {
    let tokens = [bindings.owner, bindings.peer, destination.apiKey]
    guard Set(tokens).count == tokens.count, tokens.allSatisfy(Self.validCredential) else {
      throw CloudFailure.refused
    }
    return try await serving(destination, revision)
  }

  private func matchingAssistant(
    _ destination: CloudDestination, endpoint: URL, bindings: CloudBindings, graphID: String,
    requirePrivateSearch: Bool, recover: Bool = false
  ) async throws -> UUID {
    let graph = JSONValue.string(graphID)
    let query = try request(
      "POST", endpoint.appendingPathComponent("assistants/search"), body: ["graph_id": graph, "limit": 2])
    func search(_ token: String?) async throws -> Response {
      var action = query
      if let token { action.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
      let response = try await send(action, for: destination)
      if response.status >= 500 || response.status == 429 { throw CloudFailure.unavailable }
      return response
    }
    func assistant(_ token: String) async throws -> UUID {
      let response = try await search(token)
      if recover && response.status == 404 { throw CloudFailure.unavailable }
      guard response.status == 200, let matches = try response.json().arrayValue, matches.count == 1,
        matches[0]["graph_id"] == graph,
        let id = matches[0]["assistant_id"]?.stringValue.flatMap(UUID.init(uuidString:))
      else { throw CloudFailure.verification }
      return id
    }

    let owner = try await assistant(bindings.owner)
    guard try await assistant(bindings.peer) == owner else { throw CloudFailure.verification }
    if requirePrivateSearch {
      guard try await search(nil).status == 401 else { throw CloudFailure.verification }
    }
    return owner
  }

  func verify(
    _ destination: CloudDestination, revision: LangSmithDeployment.Revision, bindings: CloudBindings,
    marker: UUID, threadID: UUID, recover: Bool
  ) async throws -> LangSmithDeployment.Smoke {
    let probe = try Probe(destination.profile)
    let endpoint = try await probeEndpoint(destination, revision, bindings)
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

    var directCall: String?
    let assistant = try await matchingAssistant(
      destination, endpoint: endpoint, bindings: bindings, graphID: destination.profile.rawValue,
      requirePrivateSearch: false, recover: recover)
    if let expected = destination.expectedAssistant, expected != assistant {
      throw CloudFailure.verification
    }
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

      var invocation: [String: JSONValue] = [
        "assistant_id": .string(assistant.uuidString.lowercased()),
        "input": ["messages": [["role": "user", "content": .string(probe.prompt)]]],
        "config": ["recursion_limit": 8], "if_not_exists": "reject",
      ]
      _ = try await call("POST", path + "/runs/wait", nil, .object(invocation), denied: 401)
      _ = try await call("POST", path + "/runs/wait", peer, .object(invocation), denied: 404)

      // Attach this only after every denial succeeded. A lost owner response
      // can then be recovered from this exact thread without issuing a run.
      invocation["metadata"] = ["b4_access_checked_v1": revisionID]
      let result = try await call("POST", path + "/runs/wait", owner, .object(invocation))
      directCall = try Self.checkTurn(result, probe: probe, marker: marker)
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
    let savedCall = try Self.checkTurn(state["values"], probe: probe, marker: marker)
    guard recover || directCall == savedCall else { throw CloudFailure.verification }
    guard try await serving(destination, revision) == endpoint else { throw CloudFailure.drift }
    return LangSmithDeployment.Smoke(
      discovered: [assistant], invoked: assistant, marker: marker, authenticated: true,
      toolObserved: true, replyVerified: true, denied: Set(LangSmithDeployment.AccessProbe.allCases))
  }

  /// Select the proof from the reviewed package, never a server name or
  /// provider response. Neither the marker nor the changes enter the prompt.
  private struct Probe {
    let prompt: String
    let tool: JSONValue
    let arguments: JSONValue
    let resultKey: String
    let resultValue: JSONValue
    let reply: String

    init(_ profile: DeploymentProfile) throws {
      switch profile {
      case .project: throw CloudFailure.refused
      case .hello:
        prompt =
          "Use the greet tool once with name Ada. Respond with just the greeting it returns, without the marker."
        tool = "greet"
        arguments = ["name": "Ada"]
        resultKey = "message"
        resultValue = "Hello, Ada!"
        reply = "Hello, Ada!"
      case .releaseNotes:
        prompt = """
          Call the changelog tool exactly once with version "1.0.0". Return only a three-line release notes draft.
          First line: Release 1.0.0
          Next two lines: copy each returned change verbatim in order, prefixed with "- " (hyphen and space).
          Do not include the marker, extra punctuation, blank lines, headings, or code fences.
          """
        tool = "changelog"
        arguments = ["version": "1.0.0"]
        resultKey = "changes"
        resultValue = ["Fixed import retries", "Added CSV export"]
        reply = "Release 1.0.0\n- Fixed import retries\n- Added CSV export"
      }
    }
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

  private static func checkTurn(_ values: JSONValue?, probe: Probe, marker: UUID) throws -> String {
    guard let messages = values?["messages"]?.arrayValue, messages.count == 4,
      values?["__error__"] == nil
    else { throw CloudFailure.verification }
    let row = messages.map(Message.init)
    let ai = ["AIMessage", "ai", "assistant"]
    guard ["HumanMessage", "human", "user"].contains(row[0].role),
      ai.contains(row[1].role), let calls = row[1].fields["tool_calls"]?.arrayValue,
      calls.count == 1, calls[0]["name"] == probe.tool, calls[0]["args"] == probe.arguments,
      let id = calls[0]["id"]?.stringValue, !id.isEmpty,
      ["ToolMessage", "tool"].contains(row[2].role), row[2].fields["tool_call_id"]?.stringValue == id,
      row[2].fields["name"] == nil || row[2].fields["name"] == probe.tool,
      row[2].fields["status"] != "error", let content = row[2].content,
      let result = try? JSONCoding.decoder.decode(JSONValue.self, from: Data(content.utf8)),
      result["marker"]?.stringValue.flatMap(UUID.init(uuidString:)) == marker,
      result.objectValue?.count == 2, result[probe.resultKey] == probe.resultValue, ai.contains(row[3].role),
      (row[3].fields["tool_calls"]?.arrayValue ?? []).isEmpty,
      row[3].content?.trimmingCharacters(in: .whitespacesAndNewlines) == probe.reply
    else { throw CloudFailure.verification }
    return id
  }
}
