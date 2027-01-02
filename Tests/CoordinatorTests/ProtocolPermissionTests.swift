import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol

@testable import B4Adapter
@testable import Coordinator
@testable import WorkspaceStorage

/// The account test restarts the real coordinator with this same authorized fixture peer.
actor RecoveryPeer: ProtocolRecoveryTransport {
  let native = "871e7ea2-7a46-4678-bcac-3a912de1b008"
  let generation = "0da04590-7139-4020-b6c0-de2c25b34f8c"
  let offersAlways: Bool

  init(offersAlways: Bool = false) {
    self.offersAlways = offersAlways
  }

  var reads = 0
  var observations = 0
  var commands = 0
  var changed = false
  var denied = false
  var rolledBack = false
  var advanced = false
  var leaking = false
  var unavailable = false
  var unsafeMessage = false
  var sequence = 2
  /// What the first subscribes are refused with, one per attempt, before one is served.
  var refusals: [any Error] = [AgentProtocolTransportError.http(status: 409)]

  var keepOpen = false
  func holdOpen() { keepOpen = true; refusals = [] }

  func refuse(_ errors: [any Error]) { refusals = errors }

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

  fileprivate func fixture(_ name: String) throws -> AgentProtocol.Value {
    let values = try Self.corpus.get().b4
    return try #require(values.first { $0.name == name }).value
  }

  private func message(_ id: String, _ text: String) -> AgentProtocol.Value {
    let parts = [String(text.prefix(4)), String(text.dropFirst(4))]
    let blocks = parts.map { AgentProtocol.Value.object(["type": .string("text"), "text": .string($0)]) }
    return .object(["role": .string("assistant"), "id": .string(id), "content": .array(blocks)])
  }

  func changeProposal(_ value: Bool) { changed = value }
  func failAgentLookup(_ value: Bool) { unavailable = value }
  func echoGrant(_ value: Bool) { unsafeMessage = value }
  private var toolResult: AgentProtocol.Value?
  func showTool(_ result: AgentProtocol.Value) { toolResult = result }
  func advanceHead() { advanced = true }
  private var reply: (draft: String?, checkpoint: String, independent: Bool, state: String, ended: Bool)?
  /// `state` is the draft record's. The run and its turn go on while there is a draft, unless they `ended`
  /// and left its record as it was.
  func showReply(
    _ draft: String?, checkpoint: String = "ready", independent: Bool = false, state: String = "open",
    ended: Bool = false
  ) {
    reply = (draft, checkpoint, independent, state, ended)
    sequence += 1
  }
  private var heldRead: (stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation)?
  /// The thread moves on, and its next read waits for `releaseRead`.
  func holdNextRead() {
    sequence += 1
    heldRead = AsyncStream<Void>.makeStream()
  }
  func releaseRead() {
    heldRead?.continuation.finish()
    heldRead = nil
  }
  func rollback() { rolledBack = true; sequence += 1 }
  func repeatGrant(_ value: Bool) { leaking = value }

  func agent(id: String) async throws -> AgentProtocol.Agent {
    if unavailable { throw AgentProtocolTransportError.unavailable(code: nil) }
    #expect(id == "/chat#agent")
    var row = try fixture("supported injection advertises schema and limits")
    row["capabilities"]?["run.b4.permissions"] = .object([
      "v": .integer(1), "completeSet": .bool(true), "allowAlways": .bool(offersAlways),
      "decisions": .array([.string("once"), .string("always"), .string("deny")]),
      "grants": .string("required"), "responseSchema": .object(["type": .string("object")]),
    ])
    return try JSONDecoder().decode(AgentProtocol.Agent.self, from: JSONEncoder().encode(row))
  }

  func denyReads() { denied = true }

  func thread(id: UUID) async throws -> AgentProtocol.Thread {
    reads += 1
    guard !denied else { throw AgentProtocolTransportError.http(status: 403) }
    if let heldRead { for await _ in heldRead.stream {} }
    #expect(id.uuidString.lowercased() == native)
    var source = try fixture("authorized Thread recovery envelope")
    var pending = try fixture("pending")
    var second = pending
    // Only the first proposal offers a persistent decision, even with an agent that supports it.
    if offersAlways { pending["data"]?["payload"]?["allowAlways"] = .bool(true) }
    second["data"]?["interruptId"] = .string("another")
    second["data"]?["payload"]?["request"]?["detail"] = .string("another request")
    if leaking {
      second["data"]?["b4"]?["grant"] = .string("different-token")
      second["data"]?["payload"]?["request"]?["detail"] = .string("echo private-authorized-token")
    }
    if changed { pending["data"]?["b4"]?["proposalHash"] = .string("new proposal") }
    var image = try fixture("recovery")
    image["pending"] = .array([pending, second])
    if case .array(let activities) = image["activity"], var first = activities.first {
      first["id"] = .string("answer")
      first["namespace"] = .array([])
      first["type"] = .string("message")
      first["state"] = .string("open")
      first["effectsUncertain"] = .bool(false)
      first["payload"] = .object(["id": .string("answer")])
      image["activity"] = .array(activities + [first])
    }
    image["throughSeq"] = .integer(Int64(sequence))
    image["eventId"] = .string("b4e1.\(generation).\(sequence)")
    image["history"]?["nextBefore"] = .string("b4h1.original")
    image["history"]?["complete"] = .bool(false)

    source["messages"] = .array([message("answer", "partial \(sequence)")])
    if sequence == 2 {
      source["messages"] = .array([message("removed", "rolled back")])
    } else {
      image["revision"] = .string("after-event")
    }
    image["checkpoint"] = .object(["checkpoint_id": .string(native), "namespace": .array([])])
    if advanced { image["revision"] = .string("same-checkpoint") }
    if unsafeMessage {
      source["messages"] = .array([message("answer", "echo private-authorized-token")])
    }
    if rolledBack {
      image["activity"] = .array([])
      image["run"]?["effectsUncertain"] = .bool(false)
      image["revision"] = .string("rollback")
      image["checkpoint"] = nil
      source["messages"] = .array([])
    }
    if let reply {
      let run = AgentProtocol.Value.string("f6698de1-057b-47be-87e1-6e7ba95706ad")
      let drafted = reply.draft != nil
      let open = drafted && !reply.ended
      image["pending"] = .array([])
      image["turn"]?["currentRunId"] = run
      image["turn"]?["state"] = .string(open ? "running" : "completed")
      image["turn"]?["continuation"] = .string("none")
      image["run"]?["previousRunId"] = .string(native)
      image["run"]?["runId"] = run
      image["run"]?["phase"] = .string(open ? "running" : "settled")
      image["run"]?["status"] = .string(open ? "pending" : "success")
      image["run"]?["reason"] = open ? nil : .string("completed")
      image["run"]?["continuation"] = .string("none")
      let draft = AgentProtocol.Value.object([
        "id": .string("draft"), "runId": run, "turnId": .string(native),
        "type": .string("message"), "namespace": .array([]),
        "state": .string(drafted ? reply.state : "completed"), "sourceSeq": .integer(Int64(sequence)),
        "effectsUncertain": .bool(false),
        "payload": .object(["messageId": .string(drafted ? "draft" : "checkpoint")]),
      ])
      var earlier = draft
      earlier["id"] = .string("other")
      earlier["state"] = .string("completed")
      earlier["sourceSeq"] = .integer(1)
      earlier["payload"]?["messageId"] = .string("checkpoint")
      image["activity"] = .array(reply.independent ? [earlier, draft] : [draft])
      var messages = [message("checkpoint", reply.checkpoint)]
      if let draft = reply.draft { messages.insert(message("draft", draft), at: 0) }
      source["messages"] = .array(messages)
    }
    if let toolResult { source["messages"] = .array([toolResult]) }
    source["metadata"] = .object(["b4": image])
    return try JSONDecoder().decode(AgentProtocol.Thread.self, from: JSONEncoder().encode(source))
  }

  func observe(threadID: String, body: AgentProtocol.Value) async throws -> AgentProtocolClient.Observation {
    #expect(body["since"] == .unsignedInteger(2))
    #expect(body["b4"]?["generation"] == .string(generation))
    observations += 1
    if observations <= refusals.count { throw refusals[observations - 1] }
    if keepOpen {
      let pair = AsyncThrowingStream<AgentProtocolReceivedEvent, any Error>.makeStream()
      return AgentProtocolClient.Observation(events: pair.stream, cancel: { pair.continuation.finish() })
    }
    sequence = 7
    let data = """
      {"type":"event","method":"custom","params":{},"seq":6,
       "eventId":"b4e1.\(generation).6","b4":{"v":1,"generation":"\(generation)"}}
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
    row["metadata"]?["b4"]?["revision"] = .string("after-event")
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
    if offersAlways {
      #expect(entries.map { $0["response"]?["decision"] } == [.string("always"), .string("deny")])
    }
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
  @Test static func pendingToolDoesNotImplyUncertainEffects() async throws {
    var image = try await RecoveryPeer().fixture("recovery")
    let inputs = try #require(image["pending"])
    guard case .array(let requests) = inputs else { throw SessionService.recoveryRefusal }
    var pending = try #require(requests.first)
    pending["data"]?["payload"]?["request"]?["kind"] = .string("tool")
    image["pending"] = .array([pending])
    image["run"]?["effectsUncertain"] = .bool(false)
    guard case .array(let activity) = image["activity"] else { throw SessionService.recoveryRefusal }
    var tool = try #require(activity.first)
    tool["namespace"] = .array([])
    tool["id"] = .string("call-1")
    tool["state"] = .string("open")
    tool["payload"] = .object(["toolCallId": .string("call-1"), "status": .string("running")])
    func warning(_ activity: [AgentProtocol.Value]) throws -> Bool {
      var snapshot = image
      snapshot["activity"] = .array(activity)
      let recovery = try JSONDecoder().decode(
        AgentProtocol.Recovery.self, from: JSONEncoder().encode(snapshot))
      return recovery.hasUncertainEffects
    }
    #expect(try !warning([tool]))
    var other = tool
    other["namespace"] = .array([.string("worker")])
    #expect(try warning([tool, other]))
    other = tool
    other["state"] = .string("interrupted")
    #expect(try warning([other]))
    pending["data"]?["payload"]?["request"]?["toolCallId"] = .string("call-2")
    image["pending"] = .array([pending])
    #expect(try warning([tool]))
    // A resume leaves the open record on the paused run and completes the tool on a new run.
    let resumed = AgentProtocol.Value.string(UUID().uuidString.lowercased())
    image["pending"] = .array([])
    image["turn"]?["state"] = .string("completed")
    image["turn"]?["currentRunId"] = resumed
    image["run"]?["runId"] = resumed
    image["run"]?["reason"] = .string("completed")
    var pause = tool
    pause["type"] = .string("outcome")
    pause["state"] = .string("interrupted")
    pause["effectsUncertain"] = .bool(false)
    pause["payload"] = .object(["reason": .string("permission")])
    pause["sourceSeq"] = .integer(3)
    var completed = tool
    completed["runId"] = resumed
    completed["sourceSeq"] = .integer(4)
    completed["state"] = .string("completed")
    completed["effectsUncertain"] = .bool(false)
    completed["payload"]?["status"] = .string("completed")
    #expect(try !warning([tool, pause, completed]))
    #expect(try warning([tool, completed]))
    #expect(try warning([tool, pause]))
    // Between the decision and the result only the original permission pause is on record.
    let finished = image
    image["run"]?["previousRunId"] = tool["runId"]
    image["run"]?["phase"] = .string("running")
    image["run"]?["status"] = .string("pending")
    image["run"]?["reason"] = nil
    image["run"]?["continuation"] = .string("none")
    image["turn"]?["state"] = .string("running")
    image["turn"]?["continuation"] = .string("none")
    image["turn"]?["reason"] = nil
    #expect(try !warning([tool, pause]))
    var executing = tool
    executing["runId"] = resumed
    executing["sourceSeq"] = .integer(4)
    #expect(try warning([tool, pause, executing]))
    image["run"]?["previousRunId"] = .string(UUID().uuidString.lowercased())
    #expect(try warning([tool, pause]))
    image = finished
    completed["turnId"] = resumed
    #expect(try warning([tool, pause, completed]))
    image["run"]?["effectsUncertain"] = .bool(true)
    #expect(try warning([]))
  }

  @Test static func anOpenRecordIsLiveOnlyWhileItsOwnTurnGoesOn() async throws {
    let image = try await RecoveryPeer().fixture("recovery")
    guard case .array(let records) = image["activity"], let record = records.first,
      let summary = image["turn"]
    else { throw SessionService.recoveryRefusal }
    func live(_ state: String, turn: String?, sameTurn: Bool = true) throws -> Bool {
      var row = record
      row["state"] = .string(state)
      if !sameTurn { row["turnId"] = .string(UUID().uuidString.lowercased()) }
      let activity = try JSONDecoder().decode(AgentProtocol.Activity.self, from: JSONEncoder().encode(row))
      guard let turn else { return activity.isLive(in: nil) }
      var changed = summary
      changed["state"] = .string(turn)
      return activity.isLive(
        in: try JSONDecoder().decode(AgentProtocol.TurnSummary.self, from: JSONEncoder().encode(changed)))
    }
    #expect(try live("open", turn: "running"))
    #expect(try live("open", turn: "waiting"))
    for ended in ["completed", "stopped", "error", "timeout"] { #expect(try !live("open", turn: ended)) }
    for state in ["interrupted", "completed", "failed", "cancelled"] {
      #expect(try !live(state, turn: "running"))
    }
    #expect(try !live("open", turn: "running", sameTurn: false))
    // A page of older history names no turn.
    #expect(try !live("open", turn: nil))
  }

  static func verifyResumedReply(in scope: AccountScope) async throws {
    let peer = RecoveryPeer()
    let db = scope.database
    let sessions = scope.sessions
    let thread = "resume"
    try insertThread(thread, in: scope, peer)
    func read() async throws -> RecoveredProtocolThread {
      try await sessions.recoverStagedProtocolThread(
        connectionId: profile.id, threadId: thread, coverage: coverage(), via: peer.link)
    }
    let paused = try await read()
    let state = paused.projection
    let root = try #require(UUID(uuidString: peer.native))
    let start = ProtocolIntent(
      id: UUID(), kind: .start, target: nil, payload: Data("{}".utf8), optimistic: (UUID(), "hello"))
    for status in [ProtocolOperationState.Status.unknown, .accepted, .waiting] {
      _ = try db.protocolOperation(
        state.precondition, intent: start, admission: state.admission, insertIfMissing: status == .unknown,
        resolution: status == .unknown ? nil : ProtocolResolution(status, run: root, root: root))
    }
    let turn = try #require(try db.activeTurn(threadId: thread))
    let prompts = try db.pendingRuntimeRequests(threadId: thread)
    let first = try #require(prompts.first)
    let last = try #require(prompts.last)
    _ = try await sessions.answerStagedProtocolRequest(
      paused, request: first.id, decision: .once, via: peer.link)
    let sent = try await sessions.answerStagedProtocolRequest(
      paused, request: last.id, decision: .deny, via: peer.link)
    guard case .uncertain(let id) = sent else { throw SessionService.recoveryRefusal }
    #expect(try db.turn(id: turn.id)?.status == .waitingForUser)
    let fresh = try await read()
    let result = try await sessions.checkStagedProtocolAnswer(fresh, id: id, via: peer.link)
    #expect(result == .accepted(id))
    #expect(try db.pendingRuntimeRequests(threadId: thread).isEmpty)
    #expect(try db.turn(id: turn.id)?.status == .running)
    // An older run lookup can finish after the response receipt.
    _ = try db.protocolOperation(
      fresh.projection.precondition, intent: start, admission: state.admission,
      resolution: ProtocolResolution(.waiting, run: root, root: root))
    #expect(try db.turn(id: turn.id)?.status == .running)

    // A restart can also find an old waiting turn before receipt lookup catches up.
    _ = try db.updateTurn(id: turn.id) { $0.status = .waitingForUser }
    func replies() async throws -> [DisplayItem] {
      _ = try await read()
      return try db.displayItems(threadId: thread).filter { $0.role == .assistant }
    }
    for text in ["rea", "ready"] {
      await peer.showReply(text)
      let items = try await replies()
      #expect(items.map { $0.payload["text"]?.stringValue } == [text])
      #expect(items.first?.payload["partial"] == true)
      #expect(items.first?.payload["live"] == true)
      #expect(try db.turn(id: turn.id)?.status == .running)
    }
    await peer.showReply("ready", independent: true)
    #expect(try await replies().map { $0.payload["text"]?.stringValue } == ["ready", "ready"])
    _ = try db.updateTurn(id: turn.id) { $0.status = .stopping }
    await peer.showReply("rea", checkpoint: "other")
    #expect(try await replies().map { $0.payload["text"]?.stringValue } == ["rea", "other"])
    #expect(try db.turn(id: turn.id)?.status == .stopping)
    // An interrupted record really is partial, though its turn goes on.
    await peer.showReply("rea", checkpoint: "other", state: "interrupted")
    let interrupted = try #require(try await replies().first { $0.payload["text"] == "rea" })
    #expect(interrupted.payload["partial"] == true)
    #expect(interrupted.payload["live"] == nil)
    // So is one whose turn ended with its record still open.
    await peer.showReply("rea", checkpoint: "other", ended: true)
    let left = try #require(try await replies().first { $0.payload["text"] == "rea" })
    #expect(left.payload["partial"] == true)
    #expect(left.payload["live"] == nil)
    await peer.showReply(nil)
    let final = try await replies()
    #expect(final.map { $0.payload["text"]?.stringValue } == ["ready"])
    #expect(final.first?.payload["partial"] == nil)
    #expect(final.first?.payload["live"] == nil)
    #expect(await peer.commands == 1)
  }

  static func verifyCoordinator(in scope: AccountScope, cliDecline: Bool) async throws {
    let peer = RecoveryPeer(offersAlways: true)
    await peer.holdOpen()
    try insertThread("batch", in: scope, peer)
    var context = await scope.sessions.context
    context.configureProtocolExecution(
      flavor: .beta, accountHubURL: "https://hub.test.b4.run",
      bundleID: "com.cacheplane.b4app.beta.coordinator", bundleFlavor: "beta")
    context.protocolTransport = { _ in peer }
    let sessions = SessionService(context: context)
    defer { Task { await sessions.shutdown() } }
    _ = try await sessions.threadRead(.init(threadId: "batch"))
    let requests = try scope.database.pendingRuntimeRequests(threadId: "batch")
    let one = try #require(requests.first { $0.payload["allowAlways"]?.boolValue == true })
    let two = try #require(requests.first { $0.payload["allowAlways"]?.boolValue == false })
    await #expect(throws: WorkspaceError.self) {
      try await scope.sessions.requestRespond(
        .init(requestId: one.id, decision: .deny), fromAnotherDevice: true)
    }
    await #expect(throws: WorkspaceError.self) {
      try await sessions.requestRespond(
        .init(requestId: two.id, decision: .allowAlways), fromAnotherDevice: true)
    }
    if cliDecline {
      for invalid in [
        RequestRespond.Params(requestId: two.id, decision: .allowOnce, decline: true),
        RequestRespond.Params(requestId: two.id, answers: ["q": ["value"]], decline: true),
        RequestRespond.Params(requestId: two.id),
      ] {
        await #expect(throws: WorkspaceError.self) { try await sessions.requestRespond(invalid) }
      }
    }
    func marked() async throws -> [String] {
      try await sessions.threadBrief(.init(threadId: "batch")).requests
        .filter { $0.payload["answerKept"] == true }.map(\.id)
    }
    #expect(try await marked().isEmpty)
    // The phone tells an answer that is only kept by its reply's pending request. So is the last one's when
    // the command's own reply is lost. The row says so too, for whoever did not get the reply.
    let before = await context.eventLog.sequence
    let kept = try await sessions.requestRespond(.init(requestId: one.id, decision: .allowAlways))
    #expect(kept.request.state == .pending)
    #expect(kept.request.payload["answerKept"] == true)
    #expect(kept.request.updatedAt > one.updatedAt)
    #expect(await peer.commands == 0)
    #expect(try await marked() == [one.id])
    // Every other surface hears that the thread moved.
    let row = try #require(try scope.database.thread(id: "batch"))
    #expect(row.activity?.lastActivityAt == kept.request.updatedAt)
    let events = try #require(
      await context.eventLog.replay(epoch: context.eventLog.epoch, afterSequence: before))
    let told = events.contains {
      let thread = try? $0.event.payload["thread"]?.decode(ConversationThread.self)
      return $0.event.kind == .threadUpdated
        && thread?.activity?.lastActivityAt == kept.request.updatedAt
    }
    #expect(told)
    // The projection writes the prompts' rows again whenever the thread is read from the peer.
    _ = try await sessions.threadReconcile(.init(threadId: "batch"))
    #expect(try await marked() == [one.id])
    #expect(try scope.database.runtimeRequest(id: one.id) == kept.request)
    // A second answer is refused and changes nothing.
    await #expect(throws: WorkspaceError.self) {
      try await sessions.requestRespond(.init(requestId: one.id, decision: .deny))
    }
    #expect(try scope.database.runtimeRequest(id: one.id) == kept.request)
    // The peer checks the actual input.respond batch for exactly one "always" and one "deny".
    let sent = try await sessions.requestRespond(
      cliDecline ? .init(requestId: two.id, decline: true) : .init(requestId: two.id, decision: .deny),
      fromAnotherDevice: !cliDecline)
    #expect(sent.request.state == .pending)
    #expect(try await Set(marked()) == [one.id, two.id])
    #expect(await peer.commands == 1)
    #expect(try scope.database.pendingRuntimeRequests(threadId: "batch").count == 2)
    _ = try await sessions.threadReconcile(.init(threadId: "batch"))
    #expect(try scope.database.pendingRuntimeRequests(threadId: "batch").isEmpty)
    #expect(await peer.commands == 1)
  }

  /// An answer reads the thread by itself. If the observer ends during that read, the image still says that
  /// the reply grows, and no observer is left to take that back.
  static func verifyAnswerAfterItsObserver(in scope: AccountScope) async throws {
    let peer = RecoveryPeer()
    await peer.holdOpen()
    let thread = "late"
    try insertThread(thread, in: scope, peer)
    var context = await scope.sessions.context
    context.protocolTransport = { _ in peer }
    let sessions = SessionService(context: context)
    defer { Task { await sessions.shutdown() } }
    _ = try await sessions.threadRead(.init(threadId: thread))
    let request = try #require(try scope.database.pendingRuntimeRequests(threadId: thread).first)
    let held = await sessions.protocolConversations[Data(thread.utf8)]
    let observer = try #require(held?.task)

    let reads = await peer.reads
    await peer.holdNextRead()
    let answer = Task { try await sessions.requestRespond(.init(requestId: request.id, decision: .deny)) }
    let deadline = ContinuousClock.now + .seconds(20)
    while await peer.reads == reads, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await peer.reads == reads + 1)
    await sessions.closeProtocolConversation(Data(thread.utf8))
    await observer.value
    await peer.releaseRead()
    await #expect(throws: WorkspaceError.self) { try await answer.value }

    // The text is from the image that came after the end.
    let reply = try #require(
      try scope.database.displayItems(threadId: thread).last { $0.role == .assistant })
    #expect(reply.payload == ["text": "partial 3", "partial": true])
    #expect(await peer.commands == 0)
  }

  static func coverage(wide: Bool = false) throws -> ProtocolProjectionCoverage {
    ProtocolProjectionCoverage(
      channels: wide ? ["messages", "input", "custom"] : ["messages", "input"], namespaces: [[]],
      descriptor: try ProtocolProjectionJSON(utf8: Data("{}".utf8)))
  }

  static let profile = Connection(
    id: "recovery", kind: .agentProtocol, label: "Recovery", target: "https://example.invalid",
    nativeScope: #"["agent-protocol-v1","b4","https://example.invalid"]"#,
    peerProfile: .b4, agentId: "/chat#agent", authMode: .some(.none))

  static func insertThread(_ id: String, in scope: AccountScope, _ peer: RecoveryPeer) throws {
    _ = try scope.database.insertThread(
      ConversationThread(
        id: id, connectionId: profile.id, nativeThreadId: peer.native,
        nativeScope: try #require(profile.nativeScope), pinned: true))
  }

  /// Observes a new thread whose first `refused` subscribes answer `resync_required`, as b4run does
  /// when the thread moved between the GET and the subscribe.
  static func observe(
    _ scope: AccountScope, _ peer: RecoveryPeer, thread: String, refused: Int
  ) async throws {
    try insertThread(thread, in: scope, peer)
    await peer.refuse(
      Array(repeating: AgentProtocolRESTFailure(status: 409, diagnostic: .resyncRequired), count: refused))
    try await scope.sessions.observeStagedProtocolThread(
      connectionId: profile.id, threadId: thread, coverage: coverage(), via: peer.link)
  }

  static func seed(_ scope: AccountScope, _ peer: RecoveryPeer) async throws {
    try await scope.sessions.insertStagedProtocolProfile(profile)
    try insertThread("recover", in: scope, peer)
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
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/sync/agent-protocol.json")
    let wire = try JSONCoding.decoder.decode([JSONValue].self, from: Data(contentsOf: url))
    let connection = try #require(wire.first { $0["table"] == "connections" })
    let opaque = SyncFilter.opaqueScope(.string(try #require(profile.nativeScope)))
    #expect(connection["value"]?["nativeScope"] == opaque)
    let prompt = try #require(wire.first { $0["table"] == "runtimeRequests" })
    let reply = try #require(wire.first { $0["table"] == "displayItems" })
    let items = try scope.database.displayItems(threadId: "recover")
    #expect(first.payload == prompt["value"]?["payload"])
    // No local turn says that this reply goes on: only the image does.
    #expect(try scope.database.turns(threadId: "recover").isEmpty)
    #expect(items.last { $0.role == .assistant }?.payload == reply["value"]?["payload"])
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
    let items = try db.displayItems(threadId: "recover")
    let texts = items.map { $0.payload["text"]?.stringValue }
    let replies = items.filter { $0.role == .assistant }
    #expect(replies.map { $0.payload["text"]?.stringValue } == ["older", "partial 7"])
    #expect(replies.last?.payload["partial"]?.boolValue == true)
    // The restart took this back: no observer has said since that the reply still grows.
    #expect(replies.last?.payload["live"] == nil)
    #expect(replies.last?.payload["effectsUncertain"] == nil)
    #expect(items.filter { $0.role == .system && $0.type == "protocolEffects" }.count == 1)
    let old = try db.pendingRuntimeRequests(threadId: "recover")
    #expect(old.count == 2)
    let publicData = try JSONEncoder().encode(old)
    #expect(!String(decoding: publicData, as: UTF8.self).contains("private-authorized-token"))
    #expect(try db.rowCount(table: "protocolGrantSecrets") == 2)
    #expect(try db.rowCount(table: "protocolPromptAnswers") == 1)
    await peer.advanceHead()
    let current = try await sessions.recoverStagedProtocolThread(
      connectionId: "recovery", threadId: "recover", coverage: coverage(wide: true), via: link)
    #expect(current.projection.precondition.appliedSequence == 7)
    #expect(try db.rowCount(table: "protocolGrantSecrets") == 2)
    let oldID = try #require(old.first).id
    await peer.failAgentLookup(true)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.answerStagedProtocolRequest(current, request: oldID, decision: .once, via: link)
    }
    await peer.failAgentLookup(false)
    await peer.echoGrant(true)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.recoverStagedProtocolThread(
        connectionId: "recovery", threadId: "recover", coverage: coverage(wide: true), via: link)
    }
    await peer.echoGrant(false)
    let retained = try db.displayItems(threadId: "recover").map { $0.payload["text"]?.stringValue }
    #expect(retained == texts)
    #expect(try db.rowCount(table: "protocolPromptAnswers") == 1)
    await peer.repeatGrant(true)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.answerStagedProtocolRequest(current, request: oldID, decision: .once, via: link)
    }
    let remaining = try db.pendingRuntimeRequests(threadId: "recover")
    #expect(Set(remaining.map(\.id)) == Set(old.map(\.id)))
    await peer.repeatGrant(false)
    await peer.changeProposal(true)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.answerStagedProtocolRequest(current, request: oldID, decision: .once, via: link)
    }
    #expect(try db.rowCount(table: "protocolPromptAnswers") == 0)
    await peer.changeProposal(false)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.answerStagedProtocolRequest(current, request: oldID, decision: .once, via: link)
    }
    let updated = try db.pendingRuntimeRequests(threadId: "recover")
    #expect(updated.count == 2)
    #expect(Set(updated.map(\.id)).isDisjoint(with: old.map(\.id)))
    let one = try #require(updated.first).id
    let two = try #require(updated.last).id
    let draft = try await sessions.answerStagedProtocolRequest(
      current, request: one, decision: .once, via: link)
    #expect(draft == .draft)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.answerStagedProtocolRequest(current, request: one, decision: .deny, via: link)
    }
    let fresh = try await sessions.recoverProtocolImage(
      connectionId: "recovery", threadId: "recover", coverage: coverage(wide: true), via: link)
    let prepared = fresh.thread.projection
    #expect(throws: WorkspaceError.self) {
      try db.claimProtocolAnswer(
        prepared.precondition, admission: prepared.admission, prompts: fresh.prompts, request: two,
        decision: "deny", operation: UUID()
      ) { _ -> Bool in throw AgentProtocolTransportError.invalidResponse }
    }
    #expect(try db.rowCount(table: "protocolPromptAnswers") == 1)
    #expect(try db.rowCount(table: "protocolOperations") == 0)
    let sent = try await sessions.answerStagedProtocolRequest(
      current, request: two, decision: .deny, via: link)
    guard case .uncertain(let id) = sent else {
      Issue.record("A lost receipt must stay uncertain")
      return
    }
    #expect(try db.pendingRuntimeRequests(threadId: "recover").count == 2)
    let refreshed = try await sessions.recoverStagedProtocolThread(
      connectionId: "recovery", threadId: "recover", coverage: coverage(wide: true), via: link)
    let unresolved = try db.unresolvedProtocolAnswers(
      refreshed.projection.precondition, admission: refreshed.projection.admission)
    #expect(unresolved == [id])
    let result = try await sessions.checkStagedProtocolAnswer(refreshed, id: id, via: link)
    #expect(result == .accepted(id))
    #expect(try db.pendingRuntimeRequests(threadId: "recover").isEmpty)
    #expect(try db.turns(threadId: "recover").isEmpty)
    #expect(await peer.commands == 1)
    await peer.rollback()
    let replaced = try await sessions.recoverStagedProtocolThread(
      connectionId: "recovery", threadId: "recover", coverage: coverage(wide: true), via: link)
    #expect(try db.displayItems(threadId: "recover").isEmpty)
    #expect(try db.draft(threadId: "recover")?.text == "unsent")
    await #expect(throws: WorkspaceError.self) {
      try await sessions.loadStagedProtocolHistory(refreshed, via: link)
    }
    #expect(try db.displayItems(threadId: "recover").isEmpty)
    await peer.denyReads()
    await #expect(throws: WorkspaceError.self) {
      try await sessions.answerStagedProtocolRequest(replaced, request: two, decision: .deny, via: link)
    }
    #expect(await peer.commands == 1)
    let reads = await peer.reads
    var rotated = try #require(try db.hubLink())
    rotated.tokenRef = SecretRef.make().rawValue
    try db.saveHubLink(rotated)
    await #expect(throws: WorkspaceError.self) {
      try await sessions.recoverStagedProtocolThread(
        connectionId: "recovery", threadId: "recover", coverage: coverage(wide: true), via: link)
    }
    #expect(await peer.reads == reads)
  }
}
