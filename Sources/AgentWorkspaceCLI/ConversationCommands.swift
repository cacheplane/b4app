import ArgumentParser
import Coordinator
import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// Shared plumbing for commands that talk to the coordinator.
enum Link {
  static func open() async throws -> WorkspaceClient {
    try await CoordinatorLauncher.ensure().client
  }

  static func mutation(timeout: Duration = .seconds(60)) -> RequestOptions {
    RequestOptions(operationId: UUID().uuidString.lowercased(), timeout: timeout)
  }

  /// Resolve a connection by id, label, or kind (`codex`), or the only connection when unambiguous.
  static func connection(_ client: WorkspaceClient, matching text: String?) async throws -> Connection {
    let all = try await client.request(ConnectionList.self, ConnectionList.Params()).connections
    if let text {
      if let exact = all.first(where: { $0.id == text || $0.label == text }) { return exact }
      let byKind = all.filter { $0.kind.rawValue == text }
      if byKind.count == 1 { return byKind[0] }
      throw WorkspaceError(
        .notFound,
        "No connection matches \"\(text)\". Known: \(all.map { "\($0.label) (\($0.id))" }.joined(separator: ", "))"
      )
    }
    if all.count == 1 { return all[0] }
    throw WorkspaceError(
      .protocolInvalid,
      all.isEmpty
        ? "No connections yet. Run `agent-workspace connection add --kind codex`."
        : "Several connections exist; pass --connection.")
  }
}

extension ConnectionCommand {
  struct AddHarness: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      commandName: "add",
      abstract:
        "Register an installed harness (codex, claude) or attach a B4 endpoint (b4 with --url and --route).")
    @OptionGroup var global: GlobalOptions
    @Option(help: "codex, claude, or b4.") var kind: ConnectionKind = .codex
    @Option var name: String?
    @Option(help: "Explicit executable path; otherwise PATH and common install directories are searched.")
    var path: String?
    @Option(help: "B4 endpoint base URL: https://…, or http://127.0.0.1:<port> for a local server.") var url:
      String?
    @Option(help: "B4 route key, for example /chat#agent.") var route: String?
    @Option(
      name: .customLong("auth-ref"),
      help: "Credential reference from `credential add` (secret:…), sent as a bearer."
    )
    var authRef: String?
    @Option(help: "A managed server (name or id) from `server add`; the route runs on that server.")
    var server: String?

    func run() async throws {
      do {
        if kind == .b4, server != nil, url != nil || authRef != nil {
          throw WorkspaceError(
            .protocolInvalid, "--server takes --route only; --url and --auth-ref do not apply.")
        }
        if kind == .b4, server == nil, url == nil || route == nil {
          throw WorkspaceError(
            .protocolInvalid,
            "A B4 connection needs --url and --route (for example /chat#agent), or --server and --route.")
        }
        if kind == .b4, server != nil, route == nil {
          throw WorkspaceError(
            .protocolInvalid, "A managed route connection needs --route (for example /chat#agent).")
        }
        if kind != .b4, url != nil || route != nil || authRef != nil || server != nil {
          throw WorkspaceError(
            .protocolInvalid, "--url, --route, --auth-ref, and --server apply to --kind b4 only.")
        }
        let client = try await Link.open()
        var serverId: String?
        if let server { serverId = try await Server.resolve(client, server).id }
        let result = try await client.request(
          ConnectionAdd.self,
          ConnectionAdd.Params(
            kind: kind, label: name, executablePath: path, url: url, route: route, authReference: authRef,
            serverId: serverId),
          options: Link.mutation())
        await client.close()
        print(global.json ? try Format.jsonOk(result) : Format.connection(result))
        Foundation.exit(result.connection.status == .ready ? Exit.ok : Exit.unavailable)
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }

  struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List connections.")
    @OptionGroup var global: GlobalOptions
    @Flag(help: "Include removed connections retained for history.") var all = false
    func run() async throws {
      do {
        let client = try await Link.open()
        let result = try await client.request(
          ConnectionList.self, ConnectionList.Params(includeDisabled: all))
        await client.close()
        print(global.json ? try Format.jsonOk(result) : Format.connections(result.connections))
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }

  struct Remove: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Remove an unused standalone connection by ID. Archived threads stay readable.")
    @OptionGroup var global: GlobalOptions
    @Argument var id: String

    func run() async throws {
      do {
        let client = try await Link.open()
        let list = try await client.request(ConnectionList.self, ConnectionList.Params())
        guard let target = list.connections.first(where: { $0.id == id }) else {
          throw WorkspaceError(.notFound, "Supply an enabled connection ID from connection list.")
        }
        let result = try await client.request(
          ConnectionRemove.self,
          ConnectionRemove.Params(connectionId: target.id, profileRevision: target.profileRevision),
          options: Link.mutation())
        await client.close()
        print(global.json ? try Format.jsonOk(result) : "Removed \(result.connection.label)")
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }

  struct Inspect: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Re-check a connection's executable, version, and account.")
    @OptionGroup var global: GlobalOptions
    @Argument var connection: String?
    func run() async throws {
      do {
        let client = try await Link.open()
        let target = try await Link.connection(client, matching: connection)
        let result = try await client.request(
          ConnectionInspect.self, ConnectionInspect.Params(connectionId: target.id), options: Link.mutation())
        await client.close()
        print(global.json ? try Format.jsonOk(result) : Format.connection(result))
        Foundation.exit(result.connection.status == .ready ? Exit.ok : Exit.unavailable)
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }

  struct Login: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Start the runtime's official sign-in and print the URL to open.")
    @OptionGroup var global: GlobalOptions
    @Argument var connection: String?
    @Flag(help: "Open the sign-in URL in the default browser.") var open = false
    func run() async throws {
      do {
        let client = try await Link.open()
        let target = try await Link.connection(client, matching: connection)
        let result = try await client.request(
          ConnectionLogin.self, ConnectionLogin.Params(connectionId: target.id), options: Link.mutation())
        await client.close()
        if global.json {
          print(try Format.jsonOk(result))
        } else {
          print("Open this URL to sign in (login \(result.loginId)):\n\(result.authUrl)")
        }
        if open, let url = URL(string: result.authUrl) {
          let opener = Process()
          opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
          opener.arguments = [url.absoluteString]
          try opener.run()
        }
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }
}

struct ThreadCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "thread", abstract: "Create, list, read, and organize conversation threads.",
    subcommands: [New.self, Import.self, List.self, Show.self, Update.self])

  struct New: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Start a new thread on a connection.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Connection id, label, or kind.") var connection: String?
    @Option(help: "Working directory for local sessions. B4 and Agent Protocol ignore this option.")
    var cwd: String?
    @Flag(help: "Start with no folder: the app makes one for the thread, which has no environment.")
    var noFolder = false
    @Option var title: String?
    func validate() throws {
      if cwd != nil && noFolder { throw ValidationError("Use --cwd or --no-folder, not both.") }
    }
    /// The `thread.create` this command sends to `target`.
    func createParams(for target: Connection) -> ThreadCreate.Params {
      let directory: String?
      switch target.kind {
      case .agentProtocol, .b4: directory = nil
      case .codex, .claude: directory = noFolder ? nil : (cwd ?? FileManager.default.currentDirectoryPath)
      }
      return ThreadCreate.Params(connectionId: target.id, workingDirectory: directory, title: title)
    }
    func run() async throws {
      do {
        let client = try await Link.open()
        let target = try await Link.connection(client, matching: connection)
        let result = try await client.request(
          ThreadCreate.self, createParams(for: target), options: Link.mutation())
        await client.close()
        print(global.json ? try Format.jsonOk(result) : Format.thread(result.thread, connection: target))
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }

  struct Import: AsyncParsableCommand {
    static let adoptionNotice = """
      Imported history syncs to your b4app account. Deleting the thread can delete the original session. \
      Archive the thread to keep the original.
      """
    static let configuration = CommandConfiguration(
      abstract: "Make a thread of a session the runtime already has, read from its history.",
      discussion:
        """
        Use the original project folder and a Codex thread id or Claude Code session id. \
        Finish any running work and close the original writer first. \
        Claude Code transcript files cannot prove that another process has stopped.

        \(adoptionNotice)
        """
    )
    @OptionGroup var global: GlobalOptions
    @Option(help: "Connection id, label, or kind.") var connection: String?
    @Option(help: "The runtime's id for the session.") var session: String
    @Option(help: "The folder the session works in (default: current directory).") var cwd: String?
    @Option(help: "Title (default: the runtime's name for the session, else the folder's name).")
    var title: String?
    /// The `thread.import` this command sends to `target`.
    func importParams(for target: Connection) -> ThreadImport.Params {
      let path = ((cwd ?? FileManager.default.currentDirectoryPath) as NSString).expandingTildeInPath
      let absolute = path.hasPrefix("/") ? path : URL(fileURLWithPath: path).standardizedFileURL.path
      return ThreadImport.Params(
        connectionId: target.id, nativeSessionId: session,
        workingDirectory: absolute, title: title)
    }
    func run() async throws {
      do {
        let client = try await Link.open()
        let target = try await Link.connection(client, matching: connection)
        FileHandle.standardError.write(Data((Self.adoptionNotice + "\n").utf8))
        let result = try await client.request(
          ThreadImport.self, importParams(for: target), options: Link.mutation())
        await client.close()
        print(global.json ? try Format.jsonOk(result) : Format.thread(result.thread, connection: target))
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }

  struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List threads.")
    @OptionGroup var global: GlobalOptions
    @Option var connection: String?
    @Flag var archived = false
    func run() async throws {
      do {
        let client = try await Link.open()
        var connectionId: String?
        if let connection { connectionId = try await Link.connection(client, matching: connection).id }
        let result = try await client.request(
          ThreadList.self, ThreadList.Params(connectionId: connectionId, includeArchived: archived))
        let connections = try await client.request(
          ConnectionList.self, ConnectionList.Params(includeDisabled: true))
        await client.close()
        print(
          global.json
            ? try Format.jsonOk(result) : Format.threads(result.threads, connections: connections.connections)
        )
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }

  struct Update: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Rename, pin, or archive a thread. Local only; the runtime's history is untouched.")
    @OptionGroup var global: GlobalOptions
    @Argument var threadId: String
    @Option var title: String?
    @Flag var pin = false
    @Flag var unpin = false
    @Flag var archive = false
    @Flag var unarchive = false
    func validate() throws {
      if pin && unpin { throw ValidationError("Pass --pin or --unpin, not both.") }
      if archive && unarchive { throw ValidationError("Pass --archive or --unarchive, not both.") }
      if title == nil, !pin, !unpin, !archive, !unarchive {
        throw ValidationError("Nothing to change: pass --title, --pin/--unpin, or --archive/--unarchive.")
      }
    }
    func run() async throws {
      do {
        let client = try await Link.open()
        let result = try await client.request(
          ThreadUpdate.self,
          ThreadUpdate.Params(
            threadId: threadId, title: title, pinned: pin ? true : (unpin ? false : nil),
            archived: archive ? true : (unarchive ? false : nil)),
          options: Link.mutation())
        let connection = try? await Link.connection(client, matching: result.thread.connectionId)
        await client.close()
        print(global.json ? try Format.jsonOk(result) : Format.thread(result.thread, connection: connection))
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }

  struct Show: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Print a thread's cached transcript and state.")
    @OptionGroup var global: GlobalOptions
    @Argument var threadId: String
    @Flag(
      help:
        "Ask the runtime first: settle an unresolved turn, merge native history into the cache, and check that the thread can still be continued. Never re-sends."
    )
    var reconcile = false
    func run() async throws {
      do {
        let client = try await Link.open()
        let result =
          reconcile
          ? try await client.request(
            ThreadReconcile.self, ThreadReconcile.Params(threadId: threadId),
            options: Link.mutation(timeout: .seconds(120)))
          : try await client.request(
            ThreadRead.self, ThreadRead.Params(threadId: threadId),
            options: RequestOptions(timeout: .seconds(60)))
        await client.close()
        print(global.json ? try Format.jsonOk(result) : Format.transcript(result))
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }
}

struct TurnCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "turn",
    abstract: "Send a message to a thread, stop its active turn, or abandon an unknown outcome.",
    subcommands: [Send.self, Interrupt.self, Abandon.self])

  struct Send: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Send one user message and stream the reply until the turn finishes.")
    @OptionGroup var global: GlobalOptions
    @Argument var threadId: String
    /// Options are read wherever they appear, so `--no-wait` after the text is a flag, not part of the
    /// message (it used to be sent as text, and the command then waited for the whole turn).
    @Argument(
      help: "Message text. Quote it; a message that starts with a dash goes after `--`.") var text: [String]
    @Flag(name: .customLong("no-wait"), help: "Return as soon as the turn is acknowledged.") var noWait =
      false
    @Option(help: "Seconds to wait for the turn to finish (default 600).") var timeout: Int = 600
    @Flag(
      name: .customLong("allow-restart"),
      help: "Let Claude Code restart to apply the thread's settings; this ends its background work.")
    var allowRestart = false

    /// What `turn.send` is asked; `allowRestart` only when the flag is given.
    var sendParams: TurnSend.Params {
      TurnSend.Params(
        threadId: threadId, text: text.joined(separator: " "), allowRestart: allowRestart ? true : nil)
    }

    func run() async throws {
      do {
        let client = try await Link.open()
        let snapshot = try await client.request(EventsSnapshot.self, EmptyParams())
        await client.resetCursor(epoch: snapshot.epoch, sequence: snapshot.sequence)
        let events = await client.events()
        let operationId = UUID().uuidString.lowercased()
        let sent = try await client.request(
          TurnSend.self, sendParams,
          options: RequestOptions(operationId: operationId, timeout: .seconds(60)))
        if noWait {
          await client.close()
          print(global.json ? try Format.jsonOk(sent) : "turn \(sent.turn.id) \(sent.turn.status.rawValue)")
          Foundation.exit(Exit.ok)
        }
        let printer = EventPrinter(turn: sent.turn, snapshot: snapshot, json: global.json)
        let outcome = try await printer.follow(events, timeout: .seconds(timeout))
        if !global.json, printer.protocolConnectionId != nil, let outcome {
          let replies = try await printer.finalProtocolReplies(outcome: outcome) { params in
            try await client.request(ThreadReconcile.self, params, options: Link.mutation()).items
          }
          for reply in replies { print(reply) }
          print("[turn \(outcome.rawValue)]")
        }
        await client.close()
        if global.json {
          let final = try await Link.open()
          let read = try await final.request(
            ThreadRead.self, ThreadRead.Params(threadId: threadId, peek: printer.protocolConnectionId != nil))
          await final.close()
          print(
            try Format.jsonOk(
              [
                "turn": try JSONValue(encoding: read.turns.first { $0.id == sent.turn.id }),
                "requests": try JSONValue(encoding: read.requests),
              ] as [String: JSONValue]))
        }
        switch outcome {
        case .completed: Foundation.exit(Exit.ok)
        case .cancelled: Foundation.exit(130)
        case .failed: Foundation.exit(Exit.failure)
        case .none: Foundation.exit(Exit.unavailable)
        }
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }

  struct Interrupt: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Stop the active turn on a thread.")
    @OptionGroup var global: GlobalOptions
    @Argument var threadId: String
    func run() async throws {
      do {
        let client = try await Link.open()
        let result = try await client.request(
          TurnInterrupt.self, TurnInterrupt.Params(threadId: threadId), options: Link.mutation())
        await client.close()
        print(
          global.json ? try Format.jsonOk(result) : "turn \(result.turn.id) \(result.turn.status.rawValue)")
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }

  struct Abandon: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract:
        "Give up on a turn whose outcome the runtime never reported (status reconciling). It ends failed with a note; nothing is re-sent. Use `thread show --reconcile` first to ask the runtime again."
    )
    @OptionGroup var global: GlobalOptions
    @Argument var threadId: String
    func run() async throws {
      do {
        let client = try await Link.open()
        let result = try await client.request(
          TurnAbandon.self, TurnInterrupt.Params(threadId: threadId), options: Link.mutation())
        await client.close()
        print(
          global.json
            ? try Format.jsonOk(result)
            : "turn \(result.turn.id) \(result.turn.status.rawValue) \(result.turn.outcome?.rawValue ?? "") (abandoned)"
        )
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }
}

struct RequestCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "request", abstract: "Answer runtime requests (approvals and questions).",
    subcommands: [Respond.self])

  struct Respond: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Answer one pending runtime request.")
    @OptionGroup var global: GlobalOptions
    @Argument var requestId: String
    @Flag(help: "Allow once.") var accept = false
    @Flag(
      name: .customLong("accept-session"),
      help: "Allow for the session, or always on B4: only where the request offers it.")
    var acceptSession = false
    @Flag(help: "Deny an approval or dismiss a question.") var decline = false
    @Option(name: .customLong("answer"), parsing: .upToNextOption, help: "questionId=value (repeatable).")
    var answers: [String] = []

    func validate() throws {
      guard [accept, acceptSession, decline, !answers.isEmpty].filter({ $0 }).count <= 1 else {
        throw ValidationError("Choose only one of --accept, --accept-session, --decline, or --answer.")
      }
    }

    func responseParams() throws -> RequestRespond.Params {
      var params = RequestRespond.Params(requestId: requestId)
      if accept { params.decision = .allowOnce }
      if acceptSession { params.decision = .allowAlways }
      if decline { params.decline = true }
      if !answers.isEmpty {
        var map: [String: [String]] = [:]
        for pair in answers {
          guard let equals = pair.firstIndex(of: "=") else {
            throw WorkspaceError(.protocolInvalid, "--answer expects questionId=value, got \"\(pair)\".")
          }
          map[String(pair[..<equals]), default: []].append(String(pair[pair.index(after: equals)...]))
        }
        params.answers = map
      }
      if params.decision == nil, params.answers == nil, params.decline != true {
        throw WorkspaceError(.protocolInvalid, "Pass --accept, --accept-session, --decline, or --answer.")
      }
      return params
    }

    func run() async throws {
      do {
        let params = try responseParams()
        let client = try await Link.open()
        let result = try await client.request(RequestRespond.self, params, options: Link.mutation())
        await client.close()
        print(
          global.json
            ? try Format.jsonOk(result) : "request \(result.request.id) \(result.request.state.rawValue)")
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }
}

extension ConnectionKind: ExpressibleByArgument {}

/// Streams one turn's events to the terminal: assistant text as it arrives, tool cards, and pending
/// runtime requests with the command that answers them.
struct EventPrinter: Sendable {
  let turn: Turn
  let protocolConnectionId: String?
  let json: Bool
  private var threadId: String { turn.threadId }
  private var turnId: String { turn.id }

  init(turn: Turn, snapshot: EventsSnapshot.Result, json: Bool) {
    self.turn = turn
    self.json = json
    let connectionId = snapshot.threads.first { $0.id == turn.threadId }?.connectionId
    protocolConnectionId =
      snapshot.connections.first {
        $0.id == connectionId && $0.kind == .agentProtocol
      }?.id
  }

  /// A receipt can settle the turn before the observer has saved the last message.
  /// Reconcile even when the send itself returned a terminal turn.
  func finalProtocolReplies(
    outcome: TurnOutcome, reconcile: (ThreadReconcile.Params) async throws -> [DisplayItem]
  ) async throws -> [String] {
    do {
      return protocolReplies(try await reconcile(.init(threadId: threadId)))
    } catch {
      // A transcript read failure cannot turn a cancellation or a failed send into another exit code.
      if outcome == .completed { throw error }
      return []
    }
  }

  func protocolReplies(_ items: [DisplayItem]) -> [String] {
    // As in the transcript, a turnless reply follows the preceding user message.
    var current: String?
    return items.compactMap { item in
      guard item.threadId == threadId else { return nil }
      if item.turnId != nil || item.role == .user { current = item.turnId }
      guard current == turnId, item.role == .assistant, item.type == "agentMessage" else { return nil }
      return item.payload["text"]?.stringValue
    }
  }

  func follow(_ events: AsyncStream<EventEnvelope>, timeout: Duration) async throws -> TurnOutcome? {
    if protocolConnectionId != nil, turn.status == .terminal, let outcome = turn.outcome { return outcome }
    let deadline = ContinuousClock.now + timeout
    return try await withThrowingTaskGroup(of: TurnOutcome?.self) { group in
      group.addTask { try await followEvents(events, deadline: deadline) }
      group.addTask {
        try await ContinuousClock().sleep(until: deadline)
        return nil
      }
      defer { group.cancelAll() }
      return try await group.next() ?? nil
    }
  }

  private func followEvents(
    _ events: AsyncStream<EventEnvelope>, deadline: ContinuousClock.Instant
  ) async throws -> TurnOutcome? {
    var streaming = false
    for await envelope in events {
      if ContinuousClock.now > deadline { break }
      let event = envelope.event
      guard event.threadId == threadId else { continue }
      if json {
        if event.kind != .messageDelta {
          print(String(decoding: try JSONCoding.encoder.encode(event), as: UTF8.self))
        }
      } else {
        switch event.kind {
        case .messageDelta:
          if let delta = event.payload["delta"]?.stringValue {
            print(delta, terminator: "")
            fflush(stdout)
            streaming = true
          }
        case .messageCompleted:
          if streaming {
            print()
            streaming = false
          } else if event.payload["role"]?.stringValue == "assistant",
            let text = event.payload["item"]?["text"]?.stringValue
          {
            print(text)
          }
        case .toolStarted:
          print("[\(event.payload["type"]?.stringValue ?? "tool") started]")
        case .toolCompleted:
          let item = event.payload["item"]
          let status = item?["status"]?.stringValue ?? "done"
          var line = "[\(event.payload["type"]?.stringValue ?? "tool") \(status)]"
          if let command = item?["command"]?.stringValue { line += " \(command)" }
          print(line)
          if let output = item?["aggregatedOutput"]?.stringValue, !output.isEmpty {
            print(output.split(separator: "\n").prefix(20).map { "  | \($0)" }.joined(separator: "\n"))
          }
        case .runtimeRequestOpened:
          if let request = try? event.payload["runtimeRequest"]?.decode(RuntimeRequest.self) {
            print(Format.runtimeRequest(request))
          }
        case .runtimeRequestExpired:
          print("[request expired: the runtime exited]")
        case .adapterError:
          print("[error] \(event.payload["message"]?.stringValue ?? "")")
        case .turnStateChanged where event.turnId == turnId:
          if let status = event.payload["status"]?.stringValue, status == "reconciling" {
            print("[turn outcome unknown: the runtime exited; reopen the thread to reconcile]")
          }
        default:
          break
        }
      }
      // Agent Protocol publishes only the committed thread projection. Other adapters
      // can update the thread before their turn.finished event carries the final error.
      if event.kind == .threadUpdated, event.connectionId == protocolConnectionId,
        let thread = try? event.payload["thread"]?.decode(ConversationThread.self),
        thread.id == threadId, thread.connectionId == event.connectionId,
        let activity = thread.activity, activity.latestTurnId == turnId,
        activity.latestTurnStatus == .terminal, let outcome = activity.latestTurnOutcome
      {
        return outcome
      }
      if event.kind == .turnFinished, event.turnId == turnId {
        let outcome = event.payload["outcome"]?.stringValue.flatMap(TurnOutcome.init(rawValue:))
        if !json {
          if streaming { print() }
          var line = "[turn \(outcome?.rawValue ?? "unresolved")]"
          if let message = event.payload["error"]?["message"]?.stringValue { line += " \(message)" }
          print(line)
        }
        return outcome
      }
      if event.kind == .turnStateChanged, event.turnId == turnId,
        event.payload["status"]?.stringValue == "reconciling"
      {
        return nil
      }
    }
    return nil
  }
}

struct TaskCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "task",
    abstract: "Stop a background task a runtime left running.",
    subcommands: [Stop.self])

  struct Stop: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract:
        "Ask the runtime to stop one background task, or with --thread and --all every open task of a thread."
    )
    @OptionGroup var global: GlobalOptions
    @Argument(help: "The task to stop.") var taskId: String?
    @Option(name: .long, help: "With --all, the thread whose open tasks to stop.") var thread: String?
    @Flag(name: .long, help: "Stop every open task of --thread.") var all = false

    func validate() throws {
      if taskId != nil {
        guard thread == nil, !all else {
          throw ValidationError("Give a task id, or --thread with --all, not both.")
        }
      } else if thread == nil || !all {
        throw ValidationError("Give a task id, or --thread <thread-id> with --all.")
      }
    }

    func run() async throws {
      do {
        let client = try await Link.open()
        let params =
          taskId.map { BackgroundTaskStop.Params(taskId: $0) }
          ?? BackgroundTaskStop.Params(threadId: thread, all: true)
        let result = try await client.request(
          BackgroundTaskStop.self, params, options: Link.mutation())
        await client.close()
        if global.json {
          print(try Format.jsonOk(result))
        } else {
          for task in result.tasks { print("\(task.id) \(task.status) \(task.title)") }
        }
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }
}
