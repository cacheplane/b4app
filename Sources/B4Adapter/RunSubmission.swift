import Foundation

extension AgentProtocol {
  /// Keep the durable intent and its existing submission identity. Only its HTTP encoding changes.
  package struct RunSubmission: Sendable {
    package let body: Value
    let thread: UUID
    let agent: String
    let submission: UUID
    let generation: UUID
    let previous: UUID?

    package init(thread: UUID, agent: String, command: Command) throws {
      let params = command.params
      guard let metadata = params["metadata"], let b4 = metadata["b4"],
        b4["v"] == .integer(1), let expected = b4["expected"],
        case .string(let token) = b4["submissionId"], let submission = UUID(uuidString: token),
        case .string(let epoch) = expected["generation"], let generation = UUID(uuidString: epoch)
      else { throw AgentProtocolTransportError.invalidResponse }
      let input: Value
      switch command.method {
      case .runStart:
        guard case .string(let selected) = params["assistantId"], selected.utf8.elementsEqual(agent.utf8),
          let message = params["input"], params["config"] == nil, expected["runId"] == nil
        else { throw AgentProtocolTransportError.invalidResponse }
        previous = nil
        input = message
      case .inputRespond:
        guard case .string(let target) = expected["runId"], let run = UUID(uuidString: target),
          case .string(let pause) = expected["pausedGeneration"], UUID(uuidString: pause) != nil
        else { throw AgentProtocolTransportError.invalidResponse }
        previous = run
        // The server binds a single answer to the only interrupt in this exact pause.
        // Batches carry the entire set, including each namespace and interrupt id.
        if let response = params["response"], params["responses"] == nil {
          input = response
        } else if case .array(let responses) = params["responses"], responses.count > 1,
          params["response"] == nil
        {
          input = .object(["responses": .array(responses)])
        } else {
          throw AgentProtocolTransportError.invalidResponse
        }
      default: throw AgentProtocolTransportError.invalidResponse
      }
      self.thread = thread
      self.agent = agent
      self.submission = submission
      self.generation = generation
      body = .object([
        "thread_id": .string(thread.uuidString.lowercased()), "agent_id": .string(agent),
        "metadata": metadata, "input": input,
        "stream_mode": .array([.string("messages"), .string("values")]),
      ])
    }

    package func validate(_ result: B4Run, root: UUID?) throws {
      guard result.run.threadID == thread, result.metadata.generation.rawValue == generation,
        case .string(let selected) = result.raw["agent_id"], selected.utf8.elementsEqual(agent.utf8),
        result.metadata.submission == .b4(.init(submission)),
        result.metadata.previousRunID?.rawValue == previous,
        result.metadata.turnID.rawValue == (root ?? result.run.runID)
      else { throw AgentProtocolTransportError.correlationMismatch }
    }
  }
}
