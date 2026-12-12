import Foundation
import Testing
import WorkspaceProtocol

@testable import B4Adapter
@testable import Coordinator
@testable import WorkspaceStorage

/// The account test restarts the real coordinator with this same authorized fixture peer.
actor RecoveryPeer: ProtocolRecoveryTransport {
  let native = "871e7ea2-7a46-4678-bcac-3a912de1b008"
  let generation = "0da04590-7139-4020-b6c0-de2c25b34f8c"
  var reads = 0
  var observations = 0
  var commands = 0
  var changed = false
  var denied = false
  var sequence = 2

  nonisolated var link: StagedProtocolLink {
    StagedProtocolLink(
      online: { true }, observing: { _, _, _ in true }, receiptSeconds: 604_800, transport: { _ in self })
  }

  private struct Corpus: Decodable {
    struct Entry: Decodable { let name: String; let value: AgentProtocol.Value }
    let b4: [Entry]
  }

  private static let corpus = Result<Corpus, Error> {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("B4AdapterTests/Fixtures/agent-protocol/agent-protocol.fixtures.json")
    return try JSONDecoder().decode(Corpus.self, from: Data(contentsOf: url))
  }

  private func fixture(_ name: String) throws -> AgentProtocol.Value {
    let values = try Self.corpus.get().b4
    return try #require(values.first { $0.name == name }).value
  }

  private func message(_ id: String, _ text: String) -> AgentProtocol.Value {
    .object(["role": .string("assistant"), "id": .string(id), "content": .string(text)])
  }

  func changeProposal() { changed = true }
  func denyReads() { denied = true }

  func thread(id: UUID) async throws -> AgentProtocol.Thread {
    reads += 1
    guard !denied else { throw AgentProtocolTransportError.http(status: 403) }
    #expect(id.uuidString.lowercased() == native)
    var source = try fixture("authorized Thread recovery envelope")
    var pending = try fixture("pending")
    var second = pending
    second["data"]?["interruptId"] = .string("another")
    second["data"]?["payload"]?["request"]?["detail"] = .string("another request")
    if changed { pending["data"]?["b4"]?["proposalHash"] = .string("new proposal") }
    var image = try fixture("recovery")
    image["pending"] = .array([pending, second])
    image["throughSeq"] = .integer(Int64(sequence))
    image["eventId"] = .string("b4e1.\(generation).\(sequence)")
    image["history"]?["nextBefore"] = .string("b4h1.original")
    image["history"]?["complete"] = .bool(false)
    source["metadata"] = .object(["b4": image])
    source["messages"] = .array([message("answer", "partial \(sequence)")])
    return try JSONDecoder().decode(AgentProtocol.Thread.self, from: JSONEncoder().encode(source))
  }

  func observe(threadID: String, body: AgentProtocol.Value) async throws -> AgentProtocolClient.Observation {
    #expect(body["since"] == .unsignedInteger(2))
    #expect(body["b4"]?["generation"] == .string(generation))
    observations += 1
    if observations == 1 { throw AgentProtocolTransportError.http(status: 409) }
    sequence = 7
    let data = """
      {"type":"event","method":"custom","params":{},"seq":7,
       "eventId":"b4e1.\(generation).7","b4":{"v":1,"generation":"\(generation)"}}
      """
    let frame = try AgentProtocolDecoder.decode(Data(data.utf8), policy: .negotiatedB4V1)
    let pair = AsyncThrowingStream<AgentProtocolReceivedEvent, any Error>.makeStream()
    pair.continuation.yield(AgentProtocolReceivedEvent(lastEventID: nil, frame: frame))
    pair.continuation.finish()
    return AgentProtocolClient.Observation(events: pair.stream, cancel: {})
  }

  func history(thread: UUID, before: String) async throws -> [AgentProtocol.B4ThreadState] {
    #expect(before == "b4h1.original")
    var row = try fixture("history fragment resource envelope")
    row["messages"] = .array([message("old", "older"), message("answer", "stale")])
    row["metadata"]?["b4"]?["revision"] = .string("opaque-revision")
    row["metadata"]?["b4"]?["history"]?["nextBefore"] = .null
    row["metadata"]?["b4"]?["history"]?["complete"] = .bool(true)
    return [try JSONDecoder().decode(AgentProtocol.B4ThreadState.self, from: JSONEncoder().encode(row))]
  }

  func command(threadID: String, command: AgentProtocol.Command) async throws -> AgentProtocolFrame {
    commands += 1
    #expect(command.method == .inputRespond)
    guard case .array(let entries) = command.params["responses"] else {
      Issue.record("Expected one complete response set")
      throw AgentProtocolTransportError.invalidResponse
    }
    #expect(entries.count == 2)
    #expect(entries.allSatisfy { $0["response"]?["grant"] != nil })
    #expect(command.params["metadata"]?["b4"]?["expected"]?["runId"] == .string(native))
    throw AgentProtocolTransportError.unavailable(code: nil)
  }

  func lookupOperation(_ query: AgentProtocol.OperationLookupRequest) async throws -> [AgentProtocol.B4Run] {
    #expect(query.targetRunID?.rawValue.uuidString.lowercased() == native)
    var row = try fixture("B4 Run public messages UTC envelope")
    row["thread_id"] = .string(native)
    let token = AgentProtocol.Value.string(query.submissionID.rawValue.uuidString.lowercased())
    var receipt = try fixture("receipt")
    receipt["submissionId"] = token
    row["metadata"]?["b4"]?["lookup"] = .object([
      "submissionKind": .string("b4"), "submissionId": token,
      "state": .string("accepted"), "receipt": receipt,
    ])
    return [try JSONDecoder().decode(AgentProtocol.B4Run.self, from: JSONEncoder().encode(row))]
  }

  func createThread(_ request: AgentProtocol.ThreadCreateRequest) async throws -> AgentProtocol.Thread {
    throw AgentProtocolTransportError.invalidResponse
  }

  func run(id: UUID) async throws -> AgentProtocol.Run { throw AgentProtocolTransportError.invalidResponse }
  func cancelRun(id: UUID, wait: Bool) async throws { throw AgentProtocolTransportError.invalidResponse }
}

enum ProtocolPermissionTests {
  static func coverage(wide: Bool = false) throws -> ProtocolProjectionCoverage {
    ProtocolProjectionCoverage(
      channels: wide ? ["messages", "input", "custom"] : ["messages", "input"], namespaces: [[]],
      descriptor: try ProtocolProjectionJSON(utf8: Data("{}".utf8)))
  }

  static func seed(_ scope: AccountScope, _ peer: RecoveryPeer) async throws {
    let profile = Connection(
      id: "recovery", kind: .agentProtocol, label: "Recovery", target: "https://example.invalid",
      nativeScope: #"["agent-protocol-v1","b4","https://example.invalid"]"#,
      peerProfile: .b4, agentId: "/chat#agent", authMode: .some(.none))
    try await scope.sessions.insertStagedProtocolProfile(profile)
    _ = try scope.database.insertThread(
      ConversationThread(
        id: "recover", connectionId: profile.id, nativeThreadId: peer.native,
        nativeScope: try #require(profile.nativeScope), pinned: true))
    _ = try scope.database.saveDraft(threadId: "recover", text: "unsent")
    try await scope.sessions.observeStagedProtocolThread(
      connectionId: profile.id, threadId: "recover", coverage: coverage(), via: peer.link)
    #expect(await peer.observations == 2)
    #expect(await peer.reads == 3)
    let current = try await scope.sessions.recoverStagedProtocolThread(
      connectionId: profile.id, threadId: "recover", coverage: coverage(), via: peer.link)
    #expect(try await scope.sessions.loadStagedProtocolHistory(current, via: peer.link))
    let more = try await scope.sessions.loadStagedProtocolHistory(current, via: peer.link)
    #expect(!more)
    let requests = try scope.database.pendingRuntimeRequests(threadId: "recover")
    #expect(requests.count == 2)
    let first = try #require(requests.first { $0.payload["detail"]?.stringValue == "echo ok" })
    let draft = try await scope.sessions.answerStagedProtocolRequest(
      current, request: first.id, decision: .once, via: peer.link)
    #expect(draft == .draft)
    #expect(await peer.commands == 0)
  }

  static func verify(_ scope: AccountScope, _ peer: RecoveryPeer) async throws {
    let db = scope.database
    let sessions = scope.sessions
    let link = peer.link
    #expect(try db.thread(id: "recover")?.pinned == true)
    #expect(try db.draft(threadId: "recover")?.text == "unsent")
    let texts = try db.displayItems(threadId: "recover").map { $0.payload["text"]?.stringValue }
    #expect(texts == ["older", "partial 7"])
    let old = try db.pendingRuntimeRequests(threadId: "recover")
    #expect(old.count == 2)
    let publicData = try JSONEncoder().encode(old)
    #expect(!String(decoding: publicData, as: UTF8.self).contains("private-authorized-token"))
    #expect(try db.rowCount(table: "protocolGrantSecrets") == 2)
    #expect(try db.rowCount(table: "protocolPromptAnswers") == 1)
    let current = try await sessions.recoverStagedProtocolThread(
      connectionId: "recovery", threadId: "recover", coverage: coverage(wide: true), via: link)
    #expect(current.projection.precondition.appliedSequence == 7)
    #expect(try db.rowCount(table: "protocolGrantSecrets") == 2)
    let oldID = try #require(old.first).id
    await peer.changeProposal()
    await #expect(throws: WorkspaceError.self) {
      try await sessions.answerStagedProtocolRequest(current, request: oldID, decision: .once, via: link)
    }
    #expect(try db.rowCount(table: "protocolPromptAnswers") == 0)
    let updated = try db.pendingRuntimeRequests(threadId: "recover")
    let one = try #require(updated.first).id
    let two = try #require(updated.last).id
    let draft = try await sessions.answerStagedProtocolRequest(
      current, request: one, decision: .once, via: link)
    #expect(draft == .draft)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.answerStagedProtocolRequest(current, request: one, decision: .deny, via: link)
    }
    let sent = try await sessions.answerStagedProtocolRequest(
      current, request: two, decision: .deny, via: link)
    guard case .uncertain(let id) = sent else {
      Issue.record("A lost receipt must stay uncertain")
      return
    }
    #expect(try db.pendingRuntimeRequests(threadId: "recover").count == 2)
    let refreshed = try await sessions.recoverStagedProtocolThread(
      connectionId: "recovery", threadId: "recover", coverage: coverage(wide: true), via: link)
    let result = try await sessions.checkStagedProtocolAnswer(refreshed, id: id, via: link)
    #expect(result == .accepted(id))
    #expect(try db.pendingRuntimeRequests(threadId: "recover").isEmpty)
    #expect(try db.turns(threadId: "recover").isEmpty)
    #expect(await peer.commands == 1)
    await peer.denyReads()
    await #expect(throws: WorkspaceError.self) {
      try await sessions.answerStagedProtocolRequest(refreshed, request: two, decision: .deny, via: link)
    }
    #expect(await peer.commands == 1)
  }
}
