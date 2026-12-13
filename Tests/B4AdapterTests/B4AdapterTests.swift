import Foundation
import Testing
import WorkspaceProtocol

@testable import B4Adapter

@Suite struct B4AdapterTests {
  @Test func rawFramingAtEveryByteBoundary() throws {
    let wire =
      "\u{FEFF}: heartbeat\r\nid: cursor\rretry: 25\nevent: future\r\n"
      + "data: héllo 🌅\r\ndata: second\r\n\r\n"
      + "id: invalid\u{0}\nretry: -3\ndata: next\n\ndata: incomplete\n"
    let bytes = Array(wire.utf8)
    for index in 0...bytes.count {
      var parser = SSEParser()
      var events = parser.push(Array(bytes.prefix(index)))
      events += parser.push(Array(bytes.dropFirst(index)))
      #expect(parser.flush() == nil)
      #expect(
        events == [
          SSEEvent(event: "future", data: "héllo 🌅\nsecond", id: "cursor", retry: 25),
          SSEEvent(event: nil, data: "next", id: "cursor", retry: 25),
        ])
      let sample = try AgentProtocolDecoder.decode(try #require(events.first), policy: .generic)
      guard case .extensionEvent(let name, let data) = sample.frame else {
        Issue.record("An unknown SSE event must stay opaque")
        return
      }
      #expect(name == "future" && data == "héllo 🌅\nsecond")
    }
  }

  @Test func genericRefusesRetiredPathsAndUnnegotiatedMetadata() async throws {
    try await ProtocolFixture.withFixture { fixture in
      try await fixture.run { client in
        let id = UUID()
        let key = id.uuidString.lowercased()
        _ = try await client.createThread(.init(threadID: id))
        let root = "/threads/" + key
        let retired = [
          ("GET", "/healthz"), ("GET", "/readyz"), ("GET", "/routes"),
          ("GET", root + "/runs/stream"), ("POST", root + "/runs/stream"), ("GET", root + "/state"),
          ("POST", root + "/resume"), ("POST", root + "/cancel"), ("GET", root + "/turns"),
          ("GET", root + "/pending_interrupts"),
        ]
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        for (method, path) in retired {
          let url = try #require(URL(string: client.normalizedBaseURL + path))
          var request = URLRequest(url: url)
          request.httpMethod = method
          let (_, response) = try await session.data(for: request)
          #expect((response as? HTTPURLResponse)?.statusCode == 404)
        }
        await #expect(throws: AgentProtocolTransportError.http(status: 400)) {
          try await client.createThread(.init(threadID: UUID(), metadata: ["b4": .object([:])]))
        }
        let outgoing = try AgentProtocol.Outgoing(
          id: UUID(), thread: id, generation: UUID(), agent: "/chat#agent",
          action: .start(message: UUID(), text: "wrong profile"))
        let frame = try await client.command(threadID: key, command: #require(outgoing.command))
        guard case .failure(let failure) = frame else {
          Issue.record("Generic peer accepted a B4 submission")
          return
        }
        #expect(failure.code == .invalidArgument)
        #expect(try fixture.ledger().effects["run.start"] == 0)
      }
    }
  }
}
