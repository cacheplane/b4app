import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol

@testable import B4Adapter

func fakeB4Path() -> String {
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/fake-b4.py")
    .path
}

/// The Python fixture server as a child process. `port: 0` picks a free port; pass the same port
/// and `FAKE_B4_STATE` again to simulate a server restart with its stores preserved.
final class FakeB4Server: Sendable {
  let process: StreamingProcess
  let port: Int
  var baseURL: String { "http://127.0.0.1:\(port)" }

  private init(process: StreamingProcess, port: Int) {
    self.process = process
    self.port = port
  }

  static func start(port: Int = 0, environment extra: [String: String] = [:]) async throws -> FakeB4Server {
    var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("FAKE_B4_") }
    for (key, value) in extra { env[key] = value }
    let process = try StreamingProcess.start(
      executable: fakeB4Path(), arguments: ["--port", String(port)], environment: env)
    var buffer = ""
    for await chunk in process.stdout {
      buffer += String(decoding: chunk, as: UTF8.self)
      if let range = buffer.range(of: "listening on http://127.0.0.1:"),
        let newline = buffer[range.upperBound...].firstIndex(of: "\n")
      {
        guard let bound = Int(buffer[range.upperBound..<newline]) else { break }
        return FakeB4Server(process: process, port: bound)
      }
    }
    process.terminate()
    _ = await process.waitForExit()
    throw WorkspaceError(.internalError, "Protocol fixture did not start")
  }

  func stop() async {
    process.terminate()
    _ = await process.waitForExit()
  }
}

struct ProtocolFixture {
  struct Ledger: Decodable {
    struct Request: Decodable {
      let method: String
      let path: String
      let query: String
      let command: String?
    }

    let requests: [Request]
    let effects: [String: Int]
  }

  let directory: URL
  let policy: AgentProtocolDecodingPolicy

  static func withFixture(
    _ policy: AgentProtocolDecodingPolicy = .generic,
    _ body: (ProtocolFixture) async throws -> Void
  ) async throws {
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: directory) }
    try await body(ProtocolFixture(directory: directory, policy: policy))
  }

  private var ledgerURL: URL { directory.appendingPathComponent("requests.json") }

  func ledger() throws -> Ledger {
    try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: ledgerURL))
  }

  /// Restart against the same durable state without sharing processes or client sessions.
  func run(
    _ options: [String: String] = [:], _ body: (AgentProtocolClient) async throws -> Void
  ) async throws {
    var environment = options
    environment["FAKE_B4_STATE"] = directory.appendingPathComponent("state.json").path
    environment["FAKE_B4_LEDGER"] = ledgerURL.path
    environment["FAKE_B4_MODE"] = policy == .generic ? "generic" : "b4"
    let peer = try await FakeB4Server.start(environment: environment)
    do {
      let token = options["FAKE_B4_TOKEN"]
      let client = try AgentProtocolClient(
        baseURL: peer.baseURL, authentication: token == nil ? .none : .bearer(.make()),
        decodingPolicy: policy, resolveSecret: { _ in token })
      try await body(client)
    } catch {
      await peer.stop()
      throw error
    }
    await peer.stop()
  }
}

extension AgentProtocolClient {
  func recovery(_ id: UUID) async throws -> AgentProtocol.Recovery {
    let image = try await thread(id: id)
    return try JSONDecoder().decode(AgentProtocol.B4Thread.self, from: JSONEncoder().encode(image)).recovery
  }

  func submit(_ outgoing: AgentProtocol.Outgoing) async throws -> AgentProtocol.Acknowledgement {
    let command = try #require(outgoing.command)
    let frame = try await self.command(threadID: outgoing.thread.uuidString.lowercased(), command: command)
    return try outgoing.acknowledge(frame)
  }
}
