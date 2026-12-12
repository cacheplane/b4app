import Foundation

extension AgentProtocol {
  /// A user action and its stable target. Permission answers require A7's separate grant authority.
  package enum Action: Sendable {
    case start(message: UUID, text: String)
    case inject(run: UUID, text: String)
    case fork(checkpoint: UUID)
    case stop(run: UUID)

    package var target: UUID? {
      switch self {
      case .inject(let run, _), .stop(let run): run
      default: nil
      }
    }
  }

  package struct Outgoing: Sendable {
    package let id: UUID
    package let thread: UUID
    package let generation: UUID?
    package let action: Action
    package let command: Command?

    package init(id: UUID, thread: UUID, generation: UUID?, agent: String, action: Action) throws {
      self.id = id
      self.thread = thread
      self.generation = generation
      self.action = action
      var expected: Object = [:]
      if let generation { expected["generation"] = .string(generation.uuidString.lowercased()) }
      if let target = action.target { expected["runId"] = .string(target.uuidString.lowercased()) }
      let b4: Value = .object([
        "v": .integer(1), "submissionId": .string(id.uuidString.lowercased()), "expected": .object(expected),
      ])
      // Each HTTP command has its own response. Its numeric id is never a submission token.
      let correlation = try JSUInt(1)
      switch action {
      case .start(let message, let text):
        guard !text.isEmpty else { throw AgentProtocolTransportError.invalidResponse }
        let input: Value = .object([
          "messages": .array([
            .object([
              "role": .string("user"), "content": .string(text),
              "id": .string(message.uuidString.lowercased()),
            ])
          ])
        ])
        command = Command(
          id: correlation,
          start: RunStartRequest(
            assistantID: agent, input: input, metadata: generation == nil ? nil : ["b4": b4]))
      case .inject(_, let text):
        guard generation != nil, !text.isEmpty else { throw AgentProtocolTransportError.b4NotNegotiated }
        let message: Value = .object(["role": .string("user"), "content": .string(text), "b4": b4])
        command = Command(
          id: correlation, method: .inputInject,
          params: ["namespace": .array([]), "message": message])
      case .fork(let checkpoint):
        guard generation != nil else { throw AgentProtocolTransportError.b4NotNegotiated }
        command = Command(
          id: correlation, method: .stateFork,
          params: ["checkpointId": .string(checkpoint.uuidString.lowercased())], b4: b4)
      case .stop:
        command = nil
      }
    }

    package var lookup: OperationLookupRequest {
      OperationLookupRequest(
        submissionID: .init(id), operationThreadID: .init(thread),
        targetRunID: action.target.map(CanonicalID.init))
    }

    /// Forks are queried on the source but return a distinct destination. Injection tokens
    /// belong to the lookup, not the admission token in the shared Run's metadata.
    package func reconcile(_ matches: [B4Run]) throws -> Acknowledgement? {
      guard !matches.isEmpty else { return nil }
      guard let generation, matches.count == 1, let match = matches.first,
        let destination = match.run.threadID, let lookup = match.metadata.lookup,
        lookup.submission == .b4(.init(id))
      else { throw AgentProtocolTransportError.correlationMismatch }
      if case .fork = action {
        guard destination != thread else { throw AgentProtocolTransportError.correlationMismatch }
      } else {
        guard destination == thread, match.metadata.generation.rawValue == generation else {
          throw AgentProtocolTransportError.correlationMismatch
        }
      }
      guard let receipt = lookup.receipt else { throw AgentProtocolDiagnostic.receiptExpired }
      if action.target == nil, let admission = match.metadata.submission, admission != lookup.submission {
        throw AgentProtocolTransportError.correlationMismatch
      }
      guard receipt.turnID == match.metadata.turnID else {
        throw AgentProtocolTransportError.correlationMismatch
      }
      return try validate(receipt, run: match.run.runID, destination: destination)
    }

    package func acknowledge(_ frame: AgentProtocolFrame) throws -> Acknowledgement {
      guard let command else { throw AgentProtocolTransportError.correlationMismatch }
      if case .failure(let error) = frame, error.id == command.id {
        if let receipt = error.receipt, receipt.submissionID == .init(id), receipt.submissionKind == .b4 {
          throw AgentProtocolDiagnostic.submissionAlreadyAccepted
        }
        throw error.diagnostic ?? AgentProtocolDiagnostic.unrecognized
      }
      guard case .success(let response) = frame, response.id == command.id else {
        throw AgentProtocolTransportError.correlationMismatch
      }
      let data = try JSONEncoder().encode(response.result)
      let decoder = JSONDecoder()
      if generation == nil {
        let result = try decoder.decode(RunStartResult.self, from: data)
        guard let value = result.runID, let run = UUID(uuidString: value) else {
          throw AgentProtocolTransportError.invalidResponse
        }
        return Acknowledgement(run: run, root: nil, destination: thread, receipt: nil)
      }
      let run: UUID
      var destination = thread
      var receipt = response.meta?.receipt
      switch action {
      case .start:
        run = try decoder.decode(B4RunStartResult.self, from: data).runID.rawValue
      case .fork:
        let result = try decoder.decode(ForkResult.self, from: data)
        let target = try decoder.decode(CanonicalID.self, from: JSONEncoder().encode(result.threadID))
        run = try decoder.decode(CanonicalID.self, from: JSONEncoder().encode(result.runID)).rawValue
        guard target.rawValue != thread else { throw AgentProtocolTransportError.correlationMismatch }
        destination = target.rawValue
      case .inject:
        let result = try decoder.decode(Injection.self, from: data)
        guard result.b4.v == 1, receipt == nil else { throw AgentProtocolTransportError.invalidResponse }
        run = result.runId.rawValue
        receipt = result.b4.receipt
      case .stop: throw AgentProtocolTransportError.invalidResponse
      }
      guard let receipt else { throw AgentProtocolTransportError.invalidResponse }
      return try validate(receipt, run: run, destination: destination)
    }

    private struct Injection: Decodable {
      struct Metadata: Decodable {
        let v: Int
        let receipt: Receipt
      }
      let runId: CanonicalID
      let b4: Metadata
    }

    private func validate(_ receipt: Receipt, run: UUID, destination: UUID) throws -> Acknowledgement {
      guard receipt.submission == .b4(.init(id)), receipt.runID.rawValue == run else {
        throw AgentProtocolTransportError.correlationMismatch
      }
      switch action {
      case .inject(let target, _):
        guard run == target else { throw AgentProtocolTransportError.correlationMismatch }
      case .start, .fork:
        guard receipt.turnID.rawValue == run, receipt.disposition == .accepted else {
          throw AgentProtocolTransportError.correlationMismatch
        }
      case .stop: throw AgentProtocolTransportError.invalidResponse
      }
      return Acknowledgement(
        run: run, root: receipt.turnID.rawValue, destination: destination,
        receipt: AgentProtocolFailureReceipt(receipt))
    }
  }

  package struct Acknowledgement: Sendable {
    package let run: UUID
    package let root: UUID?
    package let destination: UUID
    package let receipt: AgentProtocolFailureReceipt?
  }
}

extension AgentProtocolDiagnostic: Error {}
