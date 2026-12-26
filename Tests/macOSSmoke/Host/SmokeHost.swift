import Coordinator
import Foundation
import NIOTransport
import WorkspaceClient
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

/// Test-only host: its lifetime is independent of the UI, so relaunch must read persisted state.
@main struct SmokeHost {
  static func main() async {
    do {
      try await run()
    } catch {
      FileHandle.standardError.write(Data("Fixture setup failed: \(error)\n".utf8))
      exit(1)
    }
  }

  static func run() async throws {
    guard (3...4).contains(CommandLine.arguments.count) else {
      throw WorkspaceError(.protocolInvalid, "Expected private fixture root and fake executable.")
    }
    let root = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
    let fake = CommandLine.arguments[2]
    let historicalB4 = FileManager.default.fileExists(
      atPath: root.appendingPathComponent("historical-b4").path)
    guard root.deletingLastPathComponent().path == "/tmp", root.lastPathComponent.hasPrefix("b4smk-"),
      FileManager.default.isExecutableFile(atPath: fake)
    else { throw WorkspaceError(.protocolInvalid, "Refusing non-fixture paths.") }
    // SIGTERM closes the coordinator and reaches normal exit (including PostgreSQL's atexit).
    signal(SIGTERM, SIG_IGN)
    let stopped = AsyncStream<Void> { continuation in
      let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
      source.setEventHandler { continuation.yield(()) }
      source.resume()
      continuation.onTermination = { _ in source.cancel() }
      // EOF also ends ownership if the UI test runner crashes before executing teardown.
      DispatchQueue.global(qos: .utility).async {
        _ = FileHandle.standardInput.readDataToEndOfFile()
        continuation.yield(())
      }
    }
    trace("Starting private PostgreSQL")
    let paths = try EphemeralPostgres.paths(
      runtimeDir: root.appendingPathComponent("rt").path,
      dataDir: root.appendingPathComponent("data").path)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("work"), withIntermediateDirectories: true)
    trace("Seeding fixture account")
    let registry = try AccountRegistry(
      endpoint: paths.postgres, binDir: paths.postgres.binDir!,
      databaseName: AccountManager.registryDatabaseName(for: paths.postgres))
    let account = AccountRow(
      id: AccountRegistry.newId(), hubURL: "http://localhost:8080", hubUserId: "o-smoke/u-smoke",
      deviceId: "local", database: paths.postgres.database, displayName: "Smoke", orgName: "Fixture")
    try registry.insert(account)
    try registry.activate(id: account.id, tokenRef: SecretRef.make().rawValue)
    registry.close()
    // An allowlist prevents credentials or runtime overrides from the caller leaking into fixtures.
    var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "B4APP_NODE_PATH": "/nonexistent/node"]
    environment["TMPDIR"] = NSTemporaryDirectory()
    environment["FAKE_CODEX_PARAMS"] = root.appendingPathComponent("runtime-requests.jsonl").path
    let second = CommandLine.arguments.count == 4 ? CommandLine.arguments[3] : nil
    if let second {
      guard FileManager.default.isExecutableFile(atPath: second) else {
        throw WorkspaceError(.protocolInvalid, "Missing second fixture.")
      }
      let projects = root.appendingPathComponent("projects")
      environment["FAKE_CODEX_CWD"] = root.appendingPathComponent("work").path
      environment["FAKE_CLAUDE_PROJECTS"] = projects.path
      for (folder, prompt) in [("work", "Map the sidebar"), ("other/work", "Check layouts")] {
        let cwd = root.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        let project = projects.appendingPathComponent(folder == "work" ? "first" : "second")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        let user: JSONValue = [
          "type": "user", "uuid": "u", "sessionId": .string(id), "cwd": .string(cwd.path),
          "message": ["role": "user", "content": .string(prompt)],
        ]
        let reply: JSONValue = [
          "type": "assistant", "uuid": "a", "parentUuid": "u", "sessionId": .string(id),
          "cwd": .string(cwd.path),
          "message": ["role": "assistant", "content": [["type": "text", "text": "The layout is ready"]]],
        ]
        var lines = Data()
        for row in [user, reply] { lines.append(try JSONCoding.encoder.encode(row)); lines.append(10) }
        try lines.write(to: project.appendingPathComponent(id + ".jsonl"))
      }
    }
    trace("Starting coordinator")
    guard
      case .running(let coordinator) = try await Coordinator.start(
        options: CoordinatorOptions(
          paths: paths, environment: environment, secretStore: MemorySecretStore(), flavor: .local,
          checkRetryDelays: [.zero], threadDeleteSweep: .zero))
    else { throw WorkspaceError(.internalError, "Fixture coordinator did not start.") }
    do {
      trace(
        historicalB4
          ? "Seeding historical cache and current native thread" : "Adding fake runtime and cached thread")
      let client = WorkspaceClient(
        transport: try await UnixSocketTransport.connect(path: paths.socketPath))
      let threadId: String
      var currentThreadId: String?
      do {
        if historicalB4 {
          guard let database = coordinator.accounts.current?.database else {
            throw WorkspaceError(.internalError, "Fixture account did not open.")
          }
          currentThreadId = try await B4SmokeSeed.create(
            root: root, client: client, database: database, fake: fake)
          threadId = B4SmokeSeed.threadId
        } else {
          if let second {
            _ = try await client.request(
              ConnectionAdd.self, .init(kind: .claude, label: "Other fixture", executablePath: second),
              options: .init(operationId: UUID().uuidString))
          }
          let connection = try await client.request(
            ConnectionAdd.self, .init(kind: .codex, label: "Fixture runtime", executablePath: fake),
            options: .init(operationId: UUID().uuidString)
          ).connection
          guard let database = coordinator.accounts.current?.database else {
            throw WorkspaceError(.internalError, "Fixture account did not open.")
          }
          let thread = try database.insertThread(
            ConversationThread(
              id: "smoke-archived", connectionId: connection.id, nativeThreadId: "thr_archived",
              nativeScope: connection.nativeScope ?? "", title: "Archived recovery fixture",
              context: root.appendingPathComponent("work").path))
          _ = try database.insertDisplayItem(
            DisplayItem(
              id: "smoke-history", threadId: thread.id, role: .assistant, type: "agentMessage",
              payload: ["text": .string(String(repeating: "Earlier cached transcript.\n", count: 100))],
              sequence: 1, provenance: .cache))
          _ = try database.insertDisplayItem(
            DisplayItem(
              id: "smoke-cached", threadId: thread.id, role: .assistant, type: "agentMessage",
              payload: ["text": "Cached transcript remains readable."], sequence: 2, provenance: .cache))
          _ = try database.saveDraft(threadId: thread.id, text: "Keep this smoke-test draft.")
          // A second thread to read: only for the test that leaves `reading` in its root, so the
          // other journeys' list has the one row it always had.
          if FileManager.default.fileExists(atPath: root.appendingPathComponent("reading").path) {
            try seedReading(database, connection: connection, root: root)
          }
          threadId = thread.id
        }
      } catch {
        await client.close()
        throw error
      }
      await client.close()
      var ready: [String: String] = ["socket": paths.socketPath, "threadId": threadId]
      if let currentThreadId { ready["currentThreadId"] = currentThreadId }
      try JSONEncoder().encode(ready).write(to: root.appendingPathComponent("ready.json"), options: .atomic)
      trace("Fixture ready")
      for await _ in stopped { break }
      trace("Closing coordinator")
      // A failed snapshot still reaches the existing independent coordinator close below.
      if historicalB4, let database = coordinator.accounts.current?.database {
        try B4SmokeSeed.snapshot(database, root: root, name: "historical-database-final.json")
      }
      await coordinator.close()
    } catch {
      await coordinator.close()
      throw error
    }
  }

  /// A long cached thread that ends with a reply holding a fenced block, then a last line.
  static let readingCode =
    "swift test --filter SyncTests \\\n  --parallel   # two spaces before, three before the comment"

  static func seedReading(_ database: WorkspaceDatabase, connection: Connection, root: URL) throws {
    let mode = try? String(contentsOf: root.appendingPathComponent("reading"), encoding: .utf8)
    let thread = try database.insertThread(
      ConversationThread(
        id: "smoke-reading", connectionId: connection.id, nativeThreadId: "thr_reading",
        nativeScope: connection.nativeScope ?? "", title: "Reading fixture",
        context: root.appendingPathComponent("work").path, archived: mode == "archived"))
    if mode == "archived" || mode == "failed" {
      let turn = try database.insertTurn(
        Turn(
          id: "reading-reply", threadId: thread.id, operationId: "reading-op",
          status: .terminal, submission: .acknowledged, outcome: mode == "failed" ? .failed : .completed))
      _ = try database.insertDisplayItem(
        DisplayItem(
          id: "reading-message", threadId: thread.id, turnId: turn.id, role: .assistant,
          type: "agentMessage", payload: ["text": mode == "failed" ? "Failed reply." : "Archived reply."],
          sequence: 1, provenance: .cache))
      return
    }
    let fence = "```"
    // Forty short replies, not one tall one: a single message several windows tall does not open at
    // its end in the running app (seen on main too; the hill-climb record's defect 18).
    var texts: [(DisplayItemRole, String, String)] = [(.user, "userMessage", "How do I run the sync tests?")]
    if mode == "tall" {
      // One reply several windows tall, as a long answer or a pasted log is.
      texts.append(
        (
          .assistant, "agentMessage",
          (1...120).map { "Earlier line \($0) of the reading fixture." }.joined(separator: "\n")
        ))
    } else if mode == "long" {
      // More rows than the transcript draws at once, so "Show earlier" stands above them. Each reply
      // answers a message of its own: replies that follow one message are one activity line (D-255).
      texts = (1...100).flatMap {
        [
          (DisplayItemRole.user, "userMessage", "Earlier question \($0) of the reading fixture."),
          (DisplayItemRole.assistant, "agentMessage", "Earlier reply \($0) of the reading fixture."),
        ]
      }
      texts.append((.user, "userMessage", "How do I run the sync tests?"))
    } else {
      texts += (1...40).map {
        (.assistant, "agentMessage", "Earlier reply \($0) of the reading fixture.\nIts second line.")
      }
    }
    texts += [
      (
        .assistant, "agentMessage",
        "Run them like this:\n\n\(fence)bash\n\(readingCode)\n\(fence)\n\nThe filter is a regular expression."
      ),
      (.assistant, "agentMessage", "End of the reading fixture."),
    ]
    for (index, entry) in texts.enumerated() {
      _ = try database.insertDisplayItem(
        DisplayItem(
          id: "smoke-reading-\(index)", threadId: thread.id, role: entry.0, type: entry.1,
          payload: ["text": .string(entry.2)], sequence: index + 1, provenance: .cache))
    }
  }

  static func trace(_ phase: String) {
    FileHandle.standardError.write(Data("\(Date().timeIntervalSince1970): \(phase)\n".utf8))
  }
}
