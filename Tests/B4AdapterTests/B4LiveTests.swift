import Foundation
import Testing
import WorkspaceProtocol

@testable import B4Adapter

/// Opt-in only. Supply B4APP_LIVE_B4_URL and B4APP_LIVE_B4_AGENT_ID for a B4 v1 candidate.
/// B4APP_LIVE_B4_SECRET, when supplied, is an endpoint bearer. Never print live content.
@Suite(.serialized, .timeLimit(.minutes(4))) struct B4LiveTests {
  static var url: String? { ProcessInfo.processInfo.environment["B4APP_LIVE_B4_URL"] }
  static var agent: String? { ProcessInfo.processInfo.environment["B4APP_LIVE_B4_AGENT_ID"] }

  @Test(.enabled(if: B4LiveTests.url != nil && B4LiveTests.agent != nil))
  func streamsInterruptsAndReopensAgainstARealServer() async throws {
    let selected = try #require(Self.agent)
    let secret = ProcessInfo.processInfo.environment["B4APP_LIVE_B4_SECRET"]
    let client = try AgentProtocolClient(
      baseURL: #require(Self.url), authentication: secret == nil ? .none : .bearer(.make()),
      decodingPolicy: .negotiatedB4V1, resolveSecret: { _ in secret }, timeout: 120)
    let agent = try await client.agent(id: selected)
    try #require(agent.agentID == selected)
    _ = try await client.schemas(agentID: selected)
    let id = UUID()
    _ = try await client.createThread(.init(threadID: id))

    func send(_ text: String, interrupt: Bool) async throws -> UUID {
      let image = try await client.recovery(id)
      let replay = try AgentProtocol.Replay(
        recovery: image, channels: ["messages", "lifecycle"], namespaces: [[]])
      let stream = try await client.observe(threadID: id.uuidString.lowercased(), body: replay.body)
      defer { stream.cancel() }
      let ack = try await client.submit(
        .init(
          id: UUID(), thread: id, generation: image.generation.rawValue, agent: selected,
          action: .start(message: UUID(), text: text)))
      var cursor = replay.through
      var streamed = false
      for try await sample in stream.events {
        guard let next = try replay.next(sample.frame, after: cursor) else { continue }
        cursor = next
        guard case .event(let event) = sample.frame, event.correlation?.runID?.rawValue == ack.run else {
          continue
        }
        if event.method == "messages", event.params["data"]?["event"] == .string("content-block-delta") {
          streamed = true
          if interrupt {
            try await client.cancelRun(id: ack.run, wait: true)
            break
          }
        }
        if event.method == "lifecycle", event.params["data"]?["event"] == .string("completed") { break }
      }
      try #require(streamed)
      let run = try await client.run(id: ack.run)
      #expect(run.status == (interrupt ? .interrupted : .success))
      return ack.run
    }

    let first = try await send("Reply with exactly the word pong and nothing else.", interrupt: false)
    let thread = try await client.thread(id: id)
    let pong = thread.messages?.last?.content.publicText?.lowercased().contains("pong") == true
    try #require(pong)
    let second = try await send("Count slowly from one to two hundred, one number per line.", interrupt: true)
    let reopened = try await client.recovery(id)
    #expect(reopened.turn?.state == .stopped && reopened.run?.runID.rawValue == second)
    #expect(try await client.run(id: first).status == .success)
  }
}
