import Foundation

extension AgentProtocolClient {
  package func history(thread: UUID, before: String) async throws -> [AgentProtocol.B4ThreadState] {
    guard decodingPolicy == .negotiatedB4V1, !before.isEmpty else {
      throw AgentProtocolTransportError.b4NotNegotiated
    }
    let value = try await request(
      .get, .threadHistory(thread.uuidString.lowercased()),
      query: [URLQueryItem(name: "before", value: before)])
    do {
      return try JSONDecoder().decode([AgentProtocol.B4ThreadState].self, from: JSONEncoder().encode(value))
    } catch { throw AgentProtocolTransportError.invalidResponse }
  }
}

extension AgentProtocol {
  /// A passive subscription is derived from the snapshot that actually committed locally.
  /// A generic peer has neither a B4 generation nor an implied replay guarantee.
  package struct Replay: Sendable {
    package let generation: UUID?
    package let through: UInt64
    package let body: Value

    package init(recovery: Recovery?, channels: [String], namespaces: [[String]]) throws {
      guard !channels.isEmpty, !namespaces.isEmpty else { throw AgentProtocolTransportError.invalidResponse }
      var request: Object = [
        "channels": .array(channels.map(Value.string)),
        "namespaces": .array(namespaces.map { .array($0.map(Value.string)) }),
      ]
      generation = recovery?.generation.rawValue
      through = recovery?.throughSeq.rawValue ?? 0
      if let recovery {
        let id = recovery.generation.rawValue.uuidString.lowercased()
        guard recovery.eventID == (through == 0 ? nil : "b4e1.\(id).\(through)"),
          recovery.maintenance == nil, recovery.history.complete == (recovery.history.nextBefore == nil),
          recovery.activity.allSatisfy({ $0.sourceSeq.rawValue <= recovery.throughSeq.rawValue })
        else { throw AgentProtocolTransportError.invalidResponse }
        request["since"] = .unsignedInteger(through)
        request["b4"] = .object(["v": .integer(1), "generation": .string(id)])
      }
      body = .object(request)
    }

    /// A derived baseline describes H and cannot advance it. For a new event, recover a
    /// coherent replacement at or beyond that fact. Numeric gaps are legal on filtered feeds.
    package func next(_ frame: AgentProtocolFrame, after applied: UInt64) throws -> UInt64? {
      switch frame {
      case .snapshot(let snapshot):
        guard let generation, snapshot.delivery.generation.rawValue == generation,
          snapshot.delivery.throughSeq.rawValue == through
        else { throw AgentProtocolDiagnostic.resyncRequired }
        return nil
      case .event(let event):
        guard let generation else { return 0 }
        guard event.correlation?.generation.rawValue == generation, let seq = event.seq?.rawValue, seq > 0,
          event.eventID == "b4e1.\(generation.uuidString.lowercased()).\(seq)"
        else { throw AgentProtocolDiagnostic.resyncRequired }
        return seq > applied ? seq : nil
      case .failure(let failure): throw failure.diagnostic ?? AgentProtocolDiagnostic.unrecognized
      case .extensionEvent: return nil
      default: throw AgentProtocolTransportError.invalidResponse
      }
    }
  }

  package enum Decision: String, Sendable, Codable { case once, always, deny }

  /// Only the selected Agent's validated B4 v1 declaration can enable a prompt.
  package struct PermissionPolicy: Sendable {
    let grants: String
    let allowAlways: Bool
    let schema: Object
    let agentID: String

    package init?(agent: Agent, selected: String) {
      guard agent.agentID.utf8.elementsEqual(selected.utf8),
        let data = try? JSONEncoder().encode(agent),
        let verified = try? JSONDecoder().decode(B4Agent.self, from: data),
        case .object(let flags) = verified.agent.capabilities["run.b4.permissions"],
        case .string(let mode) = flags["grants"], case .bool(let persistent) = flags["allowAlways"],
        case .object(let response) = flags["responseSchema"], response["type"] == .string("object")
      else { return nil }
      grants = mode
      allowAlways = persistent
      schema = response
      agentID = selected
    }

    func accepts(_ grant: String?) -> Bool {
      if let grant { return grants != "off" && !grant.isEmpty }
      return grants != "required"
    }
  }

  package struct Proposal: Sendable {
    package let input: PendingInput
    package let choices: [Decision]
    package let label: String
    package let detail: String

    /// Render the public request fields only. Never use the grant or a raw payload as a fallback.
    private static func describe(_ detail: Value?, kind: String) -> String? {
      if case .string(let text) = detail { return text.isEmpty ? nil : text }
      guard case .object(let fields) = detail else { return nil }
      let keys: [String]
      switch kind {
      case "command":
        keys = ["command"]
      case "path":
        guard case .string(let operation) = fields["operation"],
          ["readFile", "writeFile", "listDir"].contains(operation)
        else { return nil }
        keys = ["operation", "path"]
      case "tool":
        keys = ["toolName", "argsPreview"]
      case "memory":
        keys = ["namespace", "identity", "oldId", "oldContent", "newContent"]
      case "subagent":
        keys =
          ["parentRouteId", "subagentName", "subagentRouteId", "inputPreview"]
          + (fields["reason"] == nil ? [] : ["reason"])
      default:
        return nil
      }
      let displayed = keys + ["suggestedPattern"]
      guard Set(fields.keys) == Set(displayed) else { return nil }
      var lines: [String] = []
      for key in displayed {
        guard case .string(let value) = fields[key],
          !value.isEmpty || ["argsPreview", "inputPreview", "oldContent", "newContent"].contains(key)
        else { return nil }
        lines.append("\(key) = \(value.debugDescription)")
      }
      return lines.joined(separator: "\n")
    }

    package init(_ input: PendingInput, policy: PermissionPolicy?, now: Date) {
      self.input = input
      let payload = input.data.payload
      guard let policy, policy.accepts(input.metadata.grant),
        payload["type"] == .string("b4.permission"), payload["v"] == .integer(1),
        case .object(let request) = payload["request"], case .string(let kind) = request["kind"],
        let text = Self.describe(request["detail"], kind: kind),
        case .object(let schema) = payload["responseSchema"],
        schema == policy.schema, case .bool(let persistent) = payload["allowAlways"],
        case .array(let allowed) = payload["allowedDecisions"]
      else {
        choices = []
        label = "Unsupported request"
        detail = "This response format is unavailable."
        return
      }
      label = kind
      detail = text
      let expired =
        input.metadata.status == .expired || (input.metadata.expiresAt?.date ?? .distantFuture) <= now
      choices = [Decision.once, .always, .deny].filter { choice in
        allowed.contains(.string(choice.rawValue))
          && (choice != .always || (persistent && policy.allowAlways))
          && (!expired || choice == .deny)
      }
    }
  }

  /// Grants are taken only from a newly authorized complete set. This command is transient.
  package static func response(
    _ recovery: Recovery, policy: PermissionPolicy, id: UUID, choices: [Decision], now: Date
  ) throws -> Command {
    let pending = recovery.pending.filter { $0.metadata.status == .waiting || $0.metadata.status == .expired }
    guard let first = pending.first, pending.count == choices.count,
      let run = recovery.run, let turn = recovery.turn, turn.state == .waiting,
      run.agentID.utf8.elementsEqual(policy.agentID.utf8),
      turn.currentRunID == run.runID, turn.turnID == run.turnID, run.reason == .permission
    else { throw AgentProtocolTransportError.invalidResponse }
    let pause = first.metadata.pausedGeneration
    var entries: [Value] = []
    for (item, choice) in zip(pending, choices) {
      guard item.runID == run.runID, item.turnID == run.turnID, item.metadata.pausedGeneration == pause,
        Proposal(item, policy: policy, now: now).choices.contains(choice)
      else { throw AgentProtocolTransportError.invalidResponse }
      var answer: Object = ["decision": .string(choice.rawValue)]
      if let grant = item.metadata.grant { answer["grant"] = .string(grant) }
      entries.append(
        .object([
          "namespace": .array(item.namespace.map(Value.string)),
          "interruptId": .string(item.data.interruptID),
          "response": .object(answer),
        ]))
    }
    let expected: Object = [
      "generation": .string(recovery.generation.rawValue.uuidString.lowercased()),
      "runId": .string(run.runID.rawValue.uuidString.lowercased()),
      "pausedGeneration": .string(pause.rawValue.uuidString.lowercased()),
    ]
    let metadata: Value = .object([
      "b4": .object([
        "v": .integer(1), "submissionId": .string(id.uuidString.lowercased()), "expected": .object(expected),
      ])
    ])
    var params: Object = ["responses": .array(entries)]
    if entries.count == 1, case .object(let entry) = entries[0] { params = entry }
    params["metadata"] = metadata
    return Command(id: try JSUInt(1), method: .inputRespond, params: params)
  }

  package static func responseReceipt(
    _ frame: AgentProtocolFrame, command: Command, id: UUID, root: UUID
  ) throws -> AgentProtocolFailureReceipt {
    guard case .success(let response) = frame, response.id == command.id,
      response.result["b4"]?["v"] == .integer(1), let value = response.result["b4"]?["receipt"]
    else { throw AgentProtocolTransportError.invalidResponse }
    let receipt = try JSONDecoder().decode(Receipt.self, from: JSONEncoder().encode(value))
    guard receipt.submission == .b4(.init(id)), receipt.turnID.rawValue == root,
      response.result["runId"] == .string(receipt.runID.rawValue.uuidString.lowercased())
    else { throw AgentProtocolTransportError.correlationMismatch }
    return AgentProtocolFailureReceipt(receipt)
  }
}
