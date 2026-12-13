import Foundation
import Testing
import WorkspaceProtocol

@testable import B4Adapter

@Suite struct B4DeleteTests {
  @Test func deletionAndConfirmedAbsence() async throws {
    try await ProtocolFixture.withFixture { fixture in
      try await fixture.run { client in
        let id = UUID()
        _ = try await client.createThread(.init(threadID: id))
        #expect(try await client.deleteThread(id: id) == .deleted)
        #expect(try await client.deleteThread(id: id) == .alreadyGone)
        #expect(try await client.deleteThread(id: UUID()) == .alreadyGone)
        #expect(try fixture.ledger().effects["delete"] == 1)
      }
    }
  }

  @Test func deferredDeletionIsNotReportedAsComplete() async throws {
    try await ProtocolFixture.withFixture { fixture in
      try await fixture.run(["FAKE_B4_DEFER_DELETE": "1"]) { client in
        let id = UUID()
        _ = try await client.createThread(.init(threadID: id))
        await #expect(throws: AgentProtocolTransportError.invalidResponse) {
          try await client.deleteThread(id: id)
        }
        #expect(try await client.thread(id: id).threadID == id)
      }
    }
  }

  @Test(arguments: ["FAKE_B4_DELETE_404", "FAKE_B4_NO_DELETE"])
  func unsupportedDeleteLeavesThreadIntact(option: String) async throws {
    try await ProtocolFixture.withFixture { fixture in
      try await fixture.run([option: "1"]) { client in
        let id = UUID()
        _ = try await client.createThread(.init(threadID: id))
        #expect(try await client.deleteThread(id: id) == .unsupported)
        #expect(try await client.thread(id: id).threadID == id)
        #expect(try fixture.ledger().effects["delete"] == 0)
      }
    }
  }
}
