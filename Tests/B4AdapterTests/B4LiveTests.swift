import Foundation
import Testing
import WorkspaceProtocol

@testable import B4Adapter

/// Both paths exercise the same catalog, command, stream, lookup and recovery checks.
/// Keep values from a live peer out of test diagnostics, including on assertion failure.
private enum CandidateProbe {
  enum Failure: Error, Equatable {
    case configuration, authentication, catalog, identity, streaming, settlement, reply, subscription, replay
  }

  static func client(url: String, agent: String, secret: String?) throws -> AgentProtocolClient {
    let target = try AgentProtocolClient.normalize(url)
    guard !agent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw Failure.configuration
    }
    let local = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(target.host?.lowercased() ?? "")
    guard local || secret != nil else { throw Failure.authentication }
    if let secret {
      guard !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !secret.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      else { throw Failure.authentication }
    }
    return try AgentProtocolClient(
      baseURL: url, authentication: secret == nil ? .none : .bearer(.make()),
      decodingPolicy: .negotiatedB4V1, resolveSecret: { _ in secret }, timeout: 120)
  }

  /// Read one lifecycle event from the published peer. Use the same generation and cursor
  /// checks as SSE, but reject duplicates and any event from a different run.
  static func lifecycle(
    _ socket: AgentProtocolClient.WebSocket, replay: AgentProtocol.Replay, after: UInt64,
    run: UUID, expected: String
  ) async throws -> (sequence: UInt64, id: String) {
    let frame = try await socket.receive()
    guard case .event(let event) = frame, event.method == "lifecycle",
      event.params["data"]?["event"] == .string(expected),
      event.correlation?.runID?.rawValue == run, event.correlation?.turnID?.rawValue == run,
      let id = event.eventID, let next = try replay.next(frame, after: after)
    else { throw Failure.replay }
    return (next, id)
  }

  static func exercise(
    _ client: AgentProtocolClient, selected: String, expected: String, longPrompt: String,
    verifySocket: Bool = false
  ) async throws {
    let agent = try await client.agent(id: selected)
    guard agent.agentID.utf8.elementsEqual(selected.utf8), ProtocolChat.supports(agent, profile: .b4),
      ProtocolChat.accepts(try await client.schemas(agentID: selected), for: selected)
    else { throw Failure.catalog }

    let id = UUID()
    let created = try await client.createThread(.init(threadID: id))
    guard created.threadID == id else { throw Failure.identity }
    let baseline = try await client.recovery(id)
    let generation = baseline.generation.rawValue

    func send(_ text: String, after image: AgentProtocol.Recovery, interrupt: Bool) async throws -> UUID {
      guard image.generation.rawValue == generation, image.run?.phase != .running,
        image.pending.isEmpty
      else { throw Failure.identity }
      let replay = try AgentProtocol.Replay(
        recovery: image, channels: ["messages", "lifecycle"], namespaces: [[]])
      let stream = try await client.observe(threadID: id.uuidString.lowercased(), body: replay.body)
      defer { stream.cancel() }
      let outgoing = try AgentProtocol.Outgoing(
        id: UUID(), thread: id, generation: generation, agent: selected,
        action: .start(message: UUID(), text: text))
      // The Python fixture advertises SSE only. Subscribe on the first live run before admission.
      let key = id.uuidString.lowercased()
      let socket = verifySocket && !interrupt ? try await client.connect(threadID: key) : nil
      var subscription: String?
      if let socket {
        let command = try AgentProtocol.Command(
          id: .init(1), method: .subscriptionSubscribe,
          params: ["channels": .array([.string("lifecycle")]), "namespaces": .array([.array([])])])
        try await socket.send(command)
        guard case .success(let response) = try await socket.receive(), response.id == command.id,
          case .string(let value) = response.result["subscriptionId"], !value.isEmpty
        else { throw Failure.subscription }
        subscription = value
      }
      let ack = try await client.submit(outgoing)
      var start: (sequence: UInt64, id: String)?
      if let socket {
        start = try await lifecycle(
          socket, replay: replay, after: replay.through, run: ack.run, expected: "started")
        socket.close()
      }
      var cursor = replay.through
      var streamed = ""
      var observed = false
      for try await sample in stream.events {
        guard let next = try replay.next(sample.frame, after: cursor) else { continue }
        cursor = next
        guard case .event(let event) = sample.frame, event.correlation?.runID?.rawValue == ack.run else {
          continue
        }
        guard event.correlation?.turnID?.rawValue == ack.run else { throw Failure.identity }
        let data = event.params["data"]
        if event.method == "messages", data?["event"] == .string("content-block-delta"),
          data?["delta"]?["type"] == .string("text-delta"),
          case .string(let delta) = data?["delta"]?["text"], !delta.isEmpty
        {
          streamed += delta
          if interrupt {
            try await client.cancelRun(id: ack.run, wait: true)
            observed = true
            break
          }
        }
        if event.method == "lifecycle" {
          if data?["event"] == .string("started") || data?["event"] == .string("running") { continue }
          guard data?["event"] == .string("completed"), !interrupt else { throw Failure.settlement }
          observed = streamed.trimmingCharacters(in: .whitespacesAndNewlines) == expected
          break
        }
      }
      guard observed else { throw Failure.streaming }
      let matches = try await client.lookupOperation(outgoing.lookup)
      guard let admission = try outgoing.reconcile(matches), admission.run == ack.run,
        admission.root == ack.run, admission.destination == id
      else { throw Failure.identity }
      let run = try await client.run(id: ack.run)
      guard run.runID == ack.run, run.threadID == id, run.status == (interrupt ? .interrupted : .success)
      else { throw Failure.settlement }
      // Settlement is already confirmed over HTTP. A new socket must replay the missed events.
      if verifySocket && !interrupt {
        guard let subscription, let start else { throw Failure.subscription }
        let restored = try await client.connect(threadID: key)
        defer { restored.close() }
        let command = try AgentProtocol.Command(
          id: .init(2), method: .subscriptionReconnect,
          params: [
            "runId": .string(ack.run.uuidString.lowercased()), "lastEventId": .string(start.id),
            "subscriptions": .array([.string(subscription)]),
          ])
        try await restored.send(command)
        guard case .success(let response) = try await restored.receive(), response.id == command.id,
          response.result["restored"] == .bool(true)
        else { throw Failure.replay }
        let running = try await lifecycle(
          restored, replay: replay, after: start.sequence, run: ack.run, expected: "running")
        _ = try await lifecycle(
          restored, replay: replay, after: running.sequence, run: ack.run, expected: "completed")
      }
      return ack.run
    }

    let first = try await send(
      "Reply with exactly the word pong and nothing else.", after: baseline, interrupt: false)
    let thread = try await client.thread(id: id)
    guard thread.threadID == id, let reply = thread.messages?.last, reply.role == "assistant",
      reply.content.publicText?.trimmingCharacters(in: .whitespacesAndNewlines) == expected
    else { throw Failure.reply }
    let completed = try await client.recovery(id)
    guard completed.turn?.state == .completed, completed.turn?.turnID.rawValue == first,
      completed.run?.runID.rawValue == first, completed.run?.reason == .completed,
      completed.run?.effectsUncertain == false
    else { throw Failure.settlement }

    let second = try await send(longPrompt, after: completed, interrupt: true)
    let reopened = try await client.recovery(id)
    guard first != second, reopened.generation.rawValue == generation,
      reopened.turn?.state == .stopped, reopened.turn?.turnID.rawValue == second,
      reopened.run?.runID.rawValue == second, reopened.run?.reason == .userStop,
      reopened.run?.phase == .settled, reopened.run?.effectsUncertain == false, reopened.pending.isEmpty
    else { throw Failure.settlement }
    let previous = try await client.run(id: first)
    guard previous.runID == first, previous.threadID == id, previous.status == .success else {
      throw Failure.settlement
    }
  }
}

@Suite(.timeLimit(.minutes(1))) struct B4CandidateTests {
  @Test func remoteRequiresAuthenticationBeforeAccess() throws {
    let url = "https://example.invalid"
    for secret: String? in [nil, "", " ", "invalid\nheader"] {
      #expect(throws: CandidateProbe.Failure.authentication) {
        try CandidateProbe.client(url: url, agent: "/chat#agent", secret: secret)
      }
    }
    #expect(throws: AgentProtocolTransportError.invalidBaseURL) {
      try CandidateProbe.client(url: "http://example.invalid", agent: "/chat#agent", secret: "fixture")
    }
  }

  @Test func genericPeerRefusedBeforeThreadCreation() async throws {
    try await ProtocolFixture.withFixture { fixture in
      try await fixture.run { peer in
        let client = try CandidateProbe.client(url: peer.normalizedBaseURL, agent: "/chat#agent", secret: nil)
        await #expect(throws: CandidateProbe.Failure.catalog) {
          try await CandidateProbe.exercise(
            client, selected: "/chat#agent", expected: "pong", longPrompt: "hang")
        }
        #expect(try fixture.ledger().requests.map(\.method) == ["GET"])
      }
    }
  }

  @Test func cancellationAcknowledgementCannotProveInterruption() async throws {
    try await ProtocolFixture.withFixture(.negotiatedB4V1) { fixture in
      try await fixture.run(["FAKE_B4_FINISH_ON_CANCEL": "1"]) { peer in
        let client = try CandidateProbe.client(url: peer.normalizedBaseURL, agent: "/chat#agent", secret: nil)
        await #expect(throws: CandidateProbe.Failure.settlement) {
          try await CandidateProbe.exercise(
            client, selected: "/chat#agent", expected: "Hello from fake B4.", longPrompt: "hang")
        }
        #expect(try fixture.ledger().effects["cancel"] == 1)
      }
    }
  }

  @Test func authenticatedFixtureExercisesCandidateProbe() async throws {
    try await ProtocolFixture.withFixture(.negotiatedB4V1) { fixture in
      try await fixture.run(["FAKE_B4_TOKEN": "fixture"]) { peer in
        let client = try CandidateProbe.client(
          url: peer.normalizedBaseURL, agent: "/chat#agent", secret: "fixture")
        try await CandidateProbe.exercise(
          client, selected: "/chat#agent", expected: "Hello from fake B4.", longPrompt: "hang")
        let ledger = try fixture.ledger()
        #expect(ledger.requests.compactMap(\.command) == ["run.start", "run.start"])
        #expect(ledger.effects["cancel"] == 1)
      }
    }
  }
}

/// Opt-in only. Never print a live response, endpoint, or credential.
@Suite(.timeLimit(.minutes(4))) struct B4LiveTests {
  static var requested: Bool {
    let env = ProcessInfo.processInfo.environment
    return env["B4APP_LIVE_B4_URL"] != nil || env["B4APP_LIVE_B4_AGENT_ID"] != nil
  }

  @Test(.enabled(if: B4LiveTests.requested))
  func streamsInterruptsAndReopensAgainstARealServer() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let url = env["B4APP_LIVE_B4_URL"], let selected = env["B4APP_LIVE_B4_AGENT_ID"] else {
      throw CandidateProbe.Failure.configuration
    }
    let client = try CandidateProbe.client(url: url, agent: selected, secret: env["B4APP_LIVE_B4_SECRET"])
    try await CandidateProbe.exercise(
      client, selected: selected, expected: "pong",
      longPrompt: "Count slowly from one to two hundred, one number per line.", verifySocket: true)
  }
}
