import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

/// The Mac's answer to a request: the card goes with the coordinator's reply, not with the event
/// that follows it, so its buttons are never offered again in between (D-253).
@Suite @MainActor struct RequestAnswerTests {
  private let thread = ConversationThread(id: "th", connectionId: "c", nativeThreadId: "native")

  private func request(
    _ state: RuntimeRequestState, kind: RuntimeRequestKind = .commandApproval
  ) -> RuntimeRequest {
    RuntimeRequest(
      id: "r1", nativeRequestId: "n-r1", threadId: "th", adapterGeneration: 1, kind: kind,
      state: state,
      payload: kind == .userQuestion
        ? [
          "answerable": true,
          "request": [
            "questions": [
              ["id": "q0", "question": "Pick one", "options": [["label": "red", "description": ""]]]
            ]
          ],
        ]
        : ["answerable": true],
      createdAt: PhoneFixture.at(0),
      updatedAt: PhoneFixture.at(0))
  }

  private func model(
    _ transport: ScriptedTransport, open: Bool = true, pending: RuntimeRequest? = nil
  ) async throws -> WorkspaceModel {
    let pending = pending ?? request(.pending)
    transport.set(
      connections: [Connection(id: "c", kind: .codex, label: "Codex", target: "", status: .ready)],
      threads: [thread])
    transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: [pending]))
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try #require(await model.settledLink() == .ready)
    model.refetchDelay = .seconds(3600)
    if open {
      await model.openThread(id: thread.id)
      try #require(model.detail?.requests.map(\.id) == ["r1"])
      try #require(model.canAnswer(pending))
    }
    return model
  }

  @Test func anAnsweredRequestLeavesWithTheReplyBeforeItsEvent() async throws {
    let transport = ScriptedTransport()
    transport.script(
      .requestRespond,
      [.result(try JSONValue(encoding: RequestRespond.Result(request: request(.resolved))))])
    let model = try await model(transport)
    await model.respond(requestId: "r1", decision: .allowOnce)
    // No resolved event has arrived, and the reply is all the model has heard.
    #expect(model.detail?.requests.isEmpty == true)
    #expect(model.lastError == nil)
    #expect(!model.canAnswer(request(.pending)))
    await model.respond(requestId: "r1", decision: .allowOnce)
    await model.answer(requestId: "r1", answers: ["q0": ["red"]])
    #expect(transport.recorded(.requestRespond).count == 1)
    await model.disconnect()
  }

  @Test func answersToAQuestionLeaveWithTheReplyToo() async throws {
    let transport = ScriptedTransport()
    let pending = request(.pending, kind: .userQuestion)
    transport.script(
      .requestRespond,
      [
        .result(
          try JSONValue(encoding: RequestRespond.Result(request: request(.resolved, kind: .userQuestion))))
      ])
    let model = try await model(transport, pending: pending)
    await model.answer(requestId: "r1", answers: ["q0": ["red"]])
    #expect(model.detail?.requests.isEmpty == true)
    #expect(!model.canAnswer(pending))
    await model.answer(requestId: "r1", answers: ["q0": ["red"]])
    await model.respond(requestId: "r1", decision: .allowOnce)
    #expect(transport.recorded(.requestRespond).count == 1)
    let sent = try #require(transport.recorded(.requestRespond).first)
    #expect(sent.params["answers"] == ["q0": ["red"]])
    #expect(sent.params["decision"] == nil)
    await model.disconnect()
  }

  /// A refused answer, and a reply that says the request is still pending, keep the card. The refusal
  /// is the request's own (`answerStates`): the window's `lastError` and `lastFailure` stay as they were.
  @Test func aRequestThatWasNotAnsweredStays() async throws {
    let transport = ScriptedTransport()
    let refusal = WorkspaceError(.unsupportedCapability, "Nothing wider here.")
    transport.script(
      .requestRespond,
      [
        .failure(refusal),
        .result(try JSONValue(encoding: RequestRespond.Result(request: request(.pending)))),
      ])
    let model = try await model(transport)
    // An earlier failure on the window, both fields set together by `perform`.
    transport.script(.workspaceStopLocalWork, [.failure(WorkspaceError(.internalError, "Stop failed."))])
    _ = await model.stopLocalWork()
    let (error, failure) = (model.lastError, model.lastFailure)
    try #require(error != nil && failure?.code == .internalError)
    await model.respond(requestId: "r1", decision: .allowAlways)
    #expect(model.detail?.requests.map(\.id) == ["r1"])
    #expect(model.answerStates["r1"] == .failed(WorkspaceModel.describe(refusal)))
    #expect(model.lastError == error)
    #expect(model.lastFailure == failure)
    #expect(model.canAnswer(request(.pending)))
    await model.respond(requestId: "r1", decision: .allowOnce)
    #expect(model.answerStates["r1"] == nil)
    #expect(model.detail?.requests.map(\.id) == ["r1"])
    #expect(model.canAnswer(request(.pending)))
    #expect(transport.recorded(.requestRespond).count == 2)
    await model.disconnect()
  }

  private func reply(_ request: RuntimeRequest) throws -> ScriptedTransport.Reply {
    .result(try JSONValue(encoding: RequestRespond.Result(request: request)))
  }

  private func event(_ kind: EventKind, _ request: RuntimeRequest) throws -> AdapterEvent {
    AdapterEvent(
      kind: kind, connectionId: "c", threadId: thread.id,
      adapterGeneration: request.adapterGeneration,
      payload: ["runtimeRequest": try JSONValue(encoding: request)])
  }

  /// Exercise the public command across an actual transport suspension. Cleanup also releases it
  /// when a fixture assertion throws, so a broken precondition cannot leave a held command behind.
  private func withHeldAnswer(
    _ model: WorkspaceModel, _ transport: ScriptedTransport, question: Bool = false,
    returning response: RuntimeRequest,
    whileHeld: () async throws -> Void
  ) async throws {
    transport.script(.requestRespond, [.hold])
    let answer = Task {
      if question {
        await model.answer(requestId: "r1", answers: ["q0": ["red"]])
      } else {
        await model.respond(requestId: "r1", decision: .allowOnce)
      }
    }
    do {
      try await waitUntil("answer reached transport") { transport.heldCount(.requestRespond) == 1 }
      try await whileHeld()
    } catch {
      transport.release(.requestRespond, with: .failure(WorkspaceError(.internalError, "fixture cleanup")))
      await model.disconnect()
      await answer.value
      throw error
    }
    let released = transport.release(.requestRespond, with: try reply(response))
    await answer.value
    #expect(released)
  }

  @Test(arguments: ["decision", "question"])
  func matchingReplyRetiresTargetAfterSelectionChanges(action: String) async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    let other = ConversationThread(id: "other", connectionId: "c", nativeThreadId: "other-native")
    model.store(other)
    transport.setRead(ThreadRead.Result(thread: other, turns: [], items: [], requests: []))
    try await withHeldAnswer(
      model, transport, question: action == "question", returning: request(.resolved)
    ) {
      await model.openThread(id: other.id)
      try #require(model.detail?.thread.id == other.id)
    }
    #expect(model.detail?.thread.id == other.id && model.detail?.requests.isEmpty == true)
    #expect(!model.canAnswer(request(.pending)))
    #expect(model.pendingRequestTargets["r1"] == nil)
    await model.respond(requestId: "r1", decision: .allowOnce)
    await model.answer(requestId: "r1", answers: [:])
    #expect(transport.recorded(.requestRespond).count == 1)
    await model.disconnect()
  }

  @Test(arguments: ["id", "thread", "nativeRequestId", "adapterGeneration"])
  func mismatchedTerminalReplyPreservesPendingTarget(field: String) async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    var terminal = request(.resolved)
    switch field {
    case "id": terminal.id = "other"
    case "thread": terminal.threadId = "other"
    case "nativeRequestId": terminal.nativeRequestId = "other"
    default: terminal.adapterGeneration += 1
    }
    var readTask: Task<Void, Never>?
    try await withHeldAnswer(model, transport, returning: terminal) {
      transport.script(.threadRead, [.hold])
      readTask = Task { await model.openThread(id: thread.id) }
      try await waitUntil("read issued before mismatched reply") { transport.heldCount(.threadRead) == 1 }
    }
    #expect(model.detail?.requests == [request(.pending)])
    #expect(model.canAnswer(request(.pending)))
    #expect(model.lastError == nil)
    var newlyRead = request(.pending)
    newlyRead.id = "newly-read"
    newlyRead.nativeRequestId = "newly-read-native"
    let read = ThreadRead.Result(
      thread: thread, turns: [], items: [], requests: [request(.pending), newlyRead])
    #expect(transport.release(.threadRead, with: .result(try JSONValue(encoding: read))))
    await readTask?.value
    #expect(model.detail?.requests == [request(.pending), newlyRead])
    #expect(model.canAnswer(newlyRead))
    transport.script(.requestRespond, [try reply(request(.pending))])
    await model.respond(requestId: "r1", decision: .allowOnce)
    #expect(transport.recorded(.requestRespond).count == 2)
    await model.disconnect()
  }

  @Test(arguments: ["nativeRequestId", "adapterGeneration"])
  func replacedTargetSurvivesOlderTerminalReply(field: String) async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    var replacement = request(.pending)
    if field == "nativeRequestId" {
      replacement.nativeRequestId = "new-native"
    } else {
      replacement.adapterGeneration += 1
    }
    try await withHeldAnswer(model, transport, returning: request(.resolved)) {
      let replacementRead = ThreadRead.Result(thread: thread, turns: [], items: [], requests: [replacement])
      transport.script(.threadReconcile, [.result(try JSONValue(encoding: replacementRead))])
      await model.reconcileThread(id: thread.id)
    }
    #expect(model.detail?.requests == [replacement])
    #expect(model.canAnswer(replacement))
    #expect(!model.canAnswer(request(.pending)))
    await model.disconnect()
  }

  @Test(arguments: [
    "account", "client", "deletedThread", "missingThread", "connectionId", "threadNativeScope",
    "connectionKind", "connectionNativeScope",
  ])
  func changedAccountOrRuntimeContextRejectsOlderReply(change: String) async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    let oldClient = model.client
    var replacementClient: WorkspaceClient?
    try await withHeldAnswer(model, transport, returning: request(.resolved)) {
      switch change {
      case "account": model.accountGeneration += 1
      case "client":
        let client = WorkspaceClient(transport: ScriptedTransport())
        replacementClient = client
        model.client = client
      case "deletedThread": model.forget(threadId: thread.id)
      case "missingThread":
        let other = ConversationThread(id: "other", connectionId: "c", nativeThreadId: "other-native")
        model.store(other)
        transport.setRead(ThreadRead.Result(thread: other, turns: [], items: [], requests: []))
        await model.openThread(id: other.id)
        model.threads = []
      case "connectionId":
        var changed = thread
        changed.connectionId = "other"
        model.store(changed)
      case "threadNativeScope":
        var changed = thread
        changed.nativeScope = "rebound"
        model.store(changed)
      default:
        var changed = try #require(model.connection(id: "c"))
        if change == "connectionKind" { changed.kind = .claude } else { changed.nativeScope = "rebound" }
        model.merge(changed)
      }
    }
    if change == "deletedThread" {
      #expect(model.pendingRequestTargets["r1"] == nil && model.detail == nil)
    } else {
      #expect(model.pendingRequestTargets["r1"]?.nativeRequestId == "n-r1")
      if change != "missingThread" { #expect(model.detail?.requests == [request(.pending)]) }
    }
    if change == "client" { model.client = oldClient }
    await replacementClient?.close()
    await model.disconnect()
  }

  @Test(arguments: ["labelAndProfileRevision", "disabledAndStatus"])
  func cosmeticConnectionChangesStillPermitMatchingReply(change: String) async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    try await withHeldAnswer(model, transport, returning: request(.resolved)) {
      var connection = try #require(model.connection(id: "c"))
      if change == "labelAndProfileRevision" {
        connection.label = "Renamed"
        connection.profileRevision += 1
      } else {
        connection.enabled = false
        connection.status = .offline
        connection.authStatus = .required
      }
      model.merge(connection)
      // A different request's event advances this thread's revision, but does not change r1.
      var unrelated = request(.pending)
      unrelated.id = "unrelated"
      unrelated.nativeRequestId = "unrelated-native"
      model.apply(try event(.runtimeRequestOpened, unrelated))
    }
    #expect(!model.canAnswer(request(.pending)))
    #expect(model.pendingRequestTargets["r1"] == nil)
    #expect(model.detail?.requests.map(\.id) == ["unrelated"])
    await model.disconnect()
  }

  @Test(arguments: ["noReplacement", "newNative", "newGeneration"])
  func terminalEventBeforeReplyIsIdempotent(replacement: String) async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    var newer = request(.pending)
    if replacement == "newNative" { newer.nativeRequestId = "new-native" }
    if replacement == "newGeneration" { newer.adapterGeneration += 1 }
    try await withHeldAnswer(model, transport, returning: request(.resolved)) {
      model.apply(try event(.runtimeRequestResolved, request(.resolved)))
      if replacement != "noReplacement" { model.apply(try event(.runtimeRequestOpened, newer)) }
    }
    if replacement == "noReplacement" {
      #expect(model.pendingRequestTargets["r1"] == nil && model.detail?.requests.isEmpty == true)
    } else {
      #expect(model.canAnswer(newer))
      #expect(model.detail?.requests == [newer])
    }
    await model.disconnect()
  }

  @Test(arguments: ["loadDetail", "reconcileThread", "refetch"])
  func olderPendingReadCannotRestoreSettledRequest(path: String) async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    var stale = ThreadRead.Result(thread: thread, turns: [], items: [], requests: [request(.pending)])
    stale.turns = [
      PhoneFixture.turn("stale-read-turn", in: thread.id, operationId: "read", status: .terminal)
    ]
    let method: WorkspaceProtocol.Method = path == "reconcileThread" ? .threadReconcile : .threadRead
    var readTask: Task<Void, Never>?
    try await withHeldAnswer(model, transport, returning: request(.resolved)) {
      transport.script(method, [.hold])
      if path == "refetch" {
        model.refetchDelay = .zero
        model.apply(
          AdapterEvent(
            kind: .threadUpdated, connectionId: "c", threadId: thread.id,
            payload: ["thread": try JSONValue(encoding: thread)]))
      } else {
        readTask = Task {
          if path == "loadDetail" {
            await model.openThread(id: thread.id)
          } else {
            await model.reconcileThread(id: thread.id)
          }
        }
      }
      try await waitUntil("older read reached transport") { transport.heldCount(method) == 1 }
    }
    #expect(!model.canAnswer(request(.pending)))
    let released = transport.release(method, with: .result(try JSONValue(encoding: stale)))
    #expect(released)
    await readTask?.value
    try await waitUntil("nonrequest read fields applied") {
      model.detail?.turns.first?.id == "stale-read-turn"
    }
    #expect(model.detail?.requests.isEmpty == true)
    #expect(!model.canAnswer(request(.pending)))
    await model.disconnect()
  }

  @Test func staleInitialReadStillBuildsDetailWithoutSettledCard() async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport, open: false)
    model.apply(try event(.runtimeRequestOpened, request(.pending)))
    transport.script(.threadRead, [.hold])
    transport.script(.draftRead, [.hold])
    let opening = Task { await model.openThread(id: thread.id) }
    do {
      try await waitUntil("initial read held") { transport.heldCount(.threadRead) == 1 }
      let stale = ThreadRead.Result(thread: thread, turns: [], items: [], requests: [request(.pending)])
      let released = transport.release(.threadRead, with: .result(try JSONValue(encoding: stale)))
      #expect(released)
      try await waitUntil("initial draft held") { transport.heldCount(.draftRead) == 1 }
      // Settlement during the last await must fence the pending read too.
      transport.script(.requestRespond, [try reply(request(.resolved))])
      await model.respond(requestId: "r1", decision: .allowOnce)
      #expect(model.detail == nil && !model.canAnswer(request(.pending)))
      let draft = DraftRead.Result(draft: nil)
      #expect(transport.release(.draftRead, with: .result(try JSONValue(encoding: draft))))
      await opening.value
      #expect(model.detail?.thread.id == thread.id && model.detail?.requests.isEmpty == true)
    } catch {
      await model.disconnect()
      await opening.value
      throw error
    }
    await model.disconnect()
  }

  private func tool(ended: Bool) -> DisplayItem {
    DisplayItem(
      id: "tool-1", threadId: "th", turnId: "turn-1", nativeItemId: "native-tool-1", role: .tool,
      type: "commandExecution",
      payload: ended
        ? ["command": "ls", "status": "completed", "endedAt": .string(PhoneFixture.at(2))]
        : ["command": "ls", "status": "inProgress"],
      sequence: 1, provenance: .live, createdAt: PhoneFixture.at(1))
  }

  private func itemEvent(_ kind: EventKind, _ item: DisplayItem) throws -> AdapterEvent {
    AdapterEvent(
      kind: kind, connectionId: "c", threadId: "th", turnId: item.turnId,
      nativeIds: item.nativeItemId.map { ["itemId": $0] } ?? [:],
      payload: ["displayItem": try JSONValue(encoding: item)])
  }

  private func renamed(_ title: String) throws -> AdapterEvent {
    var thread = self.thread
    thread.title = title
    return try .threadUpdated(thread)
  }

  /// A read taken before a tool and its turn ended, landing after both ends were heard.
  /// `positioned`: whether the read says where it was taken.
  @Test(arguments: ["loadDetail", "reconcileThread", "refetch"], [false, true])
  func aReadFromBeforeAnEventDoesNotUndoIt(path: String, positioned: Bool) async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport, open: false)
    let running = PhoneFixture.turn("turn-1", in: "th", operationId: "op")
    let ended = PhoneFixture.turn("turn-1", in: "th", operationId: "op", status: .terminal)
    var before = ThreadRead.Result(
      thread: thread, turns: [running], items: [tool(ended: false)], requests: [])
    transport.setRead(before)
    await model.openThread(id: "th")
    try #require(model.activeTurns["th"]?.id == "turn-1")

    let method: WorkspaceProtocol.Method = path == "reconcileThread" ? .threadReconcile : .threadRead
    transport.script(method, [.hold])
    var readTask: Task<Void, Never>?
    switch path {
    case "loadDetail": readTask = Task { await model.openThread(id: "th") }
    case "reconcileThread": readTask = Task { await model.reconcileThread(id: "th") }
    default:
      model.refetchDelay = .zero
      model.apply(try renamed("asks for a read"))
    }
    try await waitUntil("the read is held") { transport.heldCount(method) == 1 }
    if positioned { before.position = transport.position }
    // The read that follows the turn's end would hide the fault.
    model.refetchDelay = .seconds(3600)
    // `emit`, not `apply`: only it gives a sequence.
    transport.emit(try itemEvent(.toolCompleted, tool(ended: true)))
    transport.emit(PhoneFixture.turnEvent(.turnFinished, ended))
    try await waitUntil("both ends show") {
      model.detail?.items == [tool(ended: true)] && model.activeTurns["th"] == nil
    }
    before.thread.title = "the read landed"
    #expect(transport.release(method, with: .result(try JSONValue(encoding: before))))
    await readTask?.value
    try await waitUntil("the read landed") { model.threads.first?.title == "the read landed" }
    #expect(model.detail?.items == [tool(ended: true)])
    #expect(model.detail?.turns.map(\.status) == [.terminal])
    #expect(model.activeTurns["th"] == nil)
    await model.disconnect()
  }

  /// What happens between choosing a thread and its detail showing is not lost.
  @Test(arguments: [false, true])
  func anEventDuringTheOpenIsShown(positioned: Bool) async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport, open: false)
    transport.setRead(
      ThreadRead.Result(
        thread: thread, turns: [PhoneFixture.turn("turn-1", in: "th", operationId: "op")],
        items: [tool(ended: false)], requests: [], position: positioned ? transport.position : nil))
    transport.script(.draftRead, [.hold])
    let opening = Task { await model.openThread(id: "th") }
    try await waitUntil("the draft is held") { transport.heldCount(.draftRead) == 1 }
    transport.emit(try itemEvent(.toolCompleted, tool(ended: true)))
    transport.emit(try renamed("heard"))
    try await waitUntil("both events applied") { model.threads.first?.title == "heard" }
    #expect(model.detail == nil)
    let draft = DraftRead.Result(draft: nil)
    #expect(transport.release(.draftRead, with: .result(try JSONValue(encoding: draft))))
    await opening.value
    #expect(model.detail?.items == [tool(ended: true)])
    await model.disconnect()
  }

  private func placed(
    _ read: ThreadRead.Result, _ sequence: Int, epoch: String = "scripted-epoch"
  ) throws -> ScriptedTransport.Reply {
    var read = read
    read.position = EventPosition(epoch: epoch, sequence: sequence)
    return .result(try JSONValue(encoding: read))
  }

  private var running: Turn { PhoneFixture.turn("turn-1", in: "th", operationId: "op") }
  private var ended: Turn {
    var turn = PhoneFixture.turn("turn-1", in: "th", operationId: "op", status: .terminal)
    turn.updatedAt = PhoneFixture.at(2)  // turns are judged by `updatedAt`, which the fixture leaves at 0
    return turn
  }

  private func opened(_ transport: ScriptedTransport, items: [DisplayItem]) async throws -> WorkspaceModel {
    let model = try await model(transport, open: false)
    transport.setRead(ThreadRead.Result(thread: thread, turns: [running], items: items, requests: []))
    await model.openThread(id: "th")
    try #require(model.detail?.items == items)
    return model
  }

  /// A read can land before the events it covers are applied: they must not undo it.
  @Test func aReadThatCoversAnEventIsNotUndoneByIt() async throws {
    let transport = ScriptedTransport()
    let model = try await opened(transport, items: [tool(ended: false)])
    let read = ThreadRead.Result(thread: thread, turns: [ended], items: [tool(ended: true)], requests: [])
    transport.script(.threadReconcile, [try placed(read, 2)])
    await model.reconcileThread(id: "th")
    transport.emit(try itemEvent(.toolStarted, tool(ended: false)))
    transport.emit(PhoneFixture.turnEvent(.turnStateChanged, running))
    transport.emit(try renamed("all applied"))
    try await waitUntil("all applied") { model.threads.first?.title == "all applied" }
    #expect(model.detail?.items == [tool(ended: true)])
    #expect(model.detail?.turns == [ended] && model.activeTurns["th"] == nil)
    await model.disconnect()
  }

  /// A guard, green before this change, for a read without a position: the history merge removes rows (D-031).
  @Test func aRowTheReadNoLongerHasGoes() async throws {
    let transport = ScriptedTransport()
    let model = try await opened(transport, items: [])
    transport.emit(try itemEvent(.toolCompleted, tool(ended: true)))
    try await waitUntil("heard") { model.detail?.items == [tool(ended: true)] }
    await model.openThread(id: "th")
    #expect(model.detail?.items == [])
    await model.disconnect()
  }

  /// A number from another stream says nothing about this one: what is heard once the read was asked for
  /// stands, whether the read lands before it or after it.
  @Test(arguments: [false, true])
  func aReadFromAnotherEpochIsPlacedByItsAsking(landsLate: Bool) async throws {
    let transport = ScriptedTransport()
    let model = try await opened(transport, items: [tool(ended: false)])
    let read = ThreadRead.Result(
      thread: thread, turns: [running], items: [tool(ended: false)], requests: [])
    transport.script(.threadReconcile, [.hold])
    let reconcile = Task { await model.reconcileThread(id: "th") }
    try await waitUntil("the read is out") { transport.heldCount(.threadReconcile) == 1 }
    func end() async throws {
      transport.emit(try itemEvent(.toolCompleted, tool(ended: true)))
      try await waitUntil("the event is taken") { model.detail?.items == [tool(ended: true)] }
    }
    if landsLate { try await end() }
    #expect(transport.release(.threadReconcile, with: try placed(read, 500, epoch: "another")))
    await reconcile.value
    if !landsLate { try await end() }
    #expect(model.detail?.items == [tool(ended: true)])
    // It was taken, and the row stood over it.
    #expect(model.inUse.faults.staleReadsRefused == (landsLate ? 1 : 0))
    await model.disconnect()
  }

  /// A read refused while its thread is still opening has no shown items to give way to: those of the read
  /// taken since show, with what was heard after it, and never its own.
  @Test func aReadRefusedDuringTheOpenShowsTheNewerItems() async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport, open: false)
    transport.setRead(
      ThreadRead.Result(thread: thread, turns: [running], items: [tool(ended: false)], requests: []))
    transport.script(.draftRead, [.hold])
    let opening = Task { await model.openThread(id: "th") }
    try await waitUntil("the draft is held") { transport.heldCount(.draftRead) == 1 }
    transport.emit(try renamed("one"))  // 1, so that the next read is asked for after the open's
    try await waitUntil("the first event") { model.threads.first?.title == "one" }
    let newer = ThreadRead.Result(thread: thread, turns: [running], items: [tool(ended: true)], requests: [])
    transport.script(.threadReconcile, [.result(try JSONValue(encoding: newer))])
    await model.reconcileThread(id: "th")
    var next = tool(ended: false)
    next.id = "tool-2"
    next.nativeItemId = "native-tool-2"
    next.sequence = 2
    transport.emit(try itemEvent(.toolStarted, next))  // 2
    transport.emit(try renamed("three"))  // 3
    try await waitUntil("the last event") { model.threads.first?.title == "three" }
    try #require(model.detail == nil && model.inUse.faults.staleReadsRefused == 0)
    let draft = DraftRead.Result(draft: nil)
    #expect(transport.release(.draftRead, with: .result(try JSONValue(encoding: draft))))
    await opening.value
    #expect(model.detail?.items == [tool(ended: true), next])
    #expect(model.inUse.faults.staleReadsRefused == 1)
    await model.disconnect()
  }

  /// The read covers the reply's end, so its row is not written again; its live text still ends.
  @Test func aCoveredEndStillCompletesItsStream() async throws {
    func reply(_ text: String) -> DisplayItem {
      DisplayItem(
        id: "reply", threadId: "th", turnId: "turn-1", nativeItemId: "native-reply", role: .assistant,
        type: "agentMessage", payload: ["text": .string(text)], sequence: 1, provenance: .live,
        createdAt: PhoneFixture.at(1))
    }
    let transport = ScriptedTransport()
    let model = try await opened(transport, items: [reply("")])
    transport.emit(
      AdapterEvent(
        kind: .messageDelta, connectionId: "c", threadId: "th", nativeIds: ["itemId": "native-reply"],
        payload: ["delta": "Hel"]))
    try await waitUntil("streaming") { model.streams.isStreaming("native-reply") }
    let read = ThreadRead.Result(thread: thread, turns: [running], items: [reply("Hello")], requests: [])
    transport.script(.threadReconcile, [try placed(read, 2)])
    await model.reconcileThread(id: "th")
    #expect(model.streams.isStreaming("native-reply"))
    transport.emit(try itemEvent(.messageCompleted, reply("Hello")))
    try await waitUntil("the stream ends") { !model.streams.isStreaming("native-reply") }
    #expect(model.detail?.items == [reply("Hello")])
    await model.disconnect()
  }

  /// Reads, not rows: one refused whole is one, and one in which any number of newer rows stood is one.
  @Test func aStaleReadIsCountedOnce() async throws {
    let transport = ScriptedTransport()
    let model = try await opened(transport, items: [tool(ended: false)])
    let old = ThreadRead.Result(thread: thread, turns: [running], items: [tool(ended: false)], requests: [])
    let new = ThreadRead.Result(thread: thread, turns: [ended], items: [tool(ended: true)], requests: [])
    // The open merged one read and refused nothing: measured, and 0.
    #expect(model.inUse.faults.staleReadsRefused == 0)
    func reconcile() -> Task<Void, Never> { Task { await model.reconcileThread(id: "th") } }

    // Taken, with two newer rows kept: an item and a turn.
    transport.script(.threadReconcile, [.hold])
    let first = reconcile()
    try await waitUntil("the first is out") { transport.heldCount(.threadReconcile) == 1 }
    transport.emit(try itemEvent(.toolCompleted, tool(ended: true)))  // 1
    transport.emit(PhoneFixture.turnEvent(.turnFinished, ended))  // 2
    try await waitUntil("both ends") {
      model.activeTurns["th"] == nil && model.detail?.items == [tool(ended: true)]
    }
    #expect(transport.release(.threadReconcile, with: try placed(old, 0)))
    await first.value
    #expect(model.detail?.items == [tool(ended: true)] && model.detail?.turns == [ended])
    #expect(model.inUse.faults.staleReadsRefused == 1)

    // Taken whole.
    transport.script(.threadReconcile, [try placed(new, 2), .hold, .hold])
    await model.reconcileThread(id: "th")
    #expect(model.inUse.faults.staleReadsRefused == 1)

    // Refused whole: a newer read is shown while it is out.
    let older = reconcile()
    try await waitUntil("the older is out") { transport.heldCount(.threadReconcile) == 1 }
    let newer = reconcile()
    try await waitUntil("the newer is out") { transport.heldCount(.threadReconcile) == 2 }
    #expect(transport.release(.threadReconcile, with: try placed(new, 3), newest: true))
    await newer.value
    #expect(model.inUse.faults.staleReadsRefused == 1)
    #expect(transport.release(.threadReconcile, with: try placed(old, 2)))
    await older.value
    #expect(model.detail?.items == [tool(ended: true)] && model.detail?.turns == [ended])
    #expect(model.inUse.faults.staleReadsRefused == 2)
    await model.disconnect()
  }

  /// Each alone is enough: a newer item, a newer turn, or a newer read for one that does not say its place.
  @Test(arguments: ["a tool's end", "a turn's end", "a newer read"])
  func aReadOvertakenByOneThingIsCounted(by overtaker: String) async throws {
    let transport = ScriptedTransport()
    let model = try await opened(transport, items: [tool(ended: false)])
    let old = ThreadRead.Result(thread: thread, turns: [running], items: [tool(ended: false)], requests: [])
    transport.script(.threadReconcile, [.hold, .hold])
    let late = Task { await model.reconcileThread(id: "th") }
    try await waitUntil("the read is out") { transport.heldCount(.threadReconcile) == 1 }
    var answer = try placed(old, 0)
    switch overtaker {
    case "a tool's end":
      transport.emit(try itemEvent(.toolCompleted, tool(ended: true)))
      try await waitUntil("the tool's end") { model.detail?.items == [tool(ended: true)] }
    case "a turn's end":
      transport.emit(PhoneFixture.turnEvent(.turnFinished, ended))
      try await waitUntil("the turn's end") { model.activeTurns["th"] == nil }
    default:
      // The turn is the same in both, or it would be counted too.
      let new = ThreadRead.Result(thread: thread, turns: [running], items: [tool(ended: true)], requests: [])
      let newer = Task { await model.reconcileThread(id: "th") }
      try await waitUntil("the newer is out") { transport.heldCount(.threadReconcile) == 2 }
      #expect(transport.release(.threadReconcile, with: try placed(new, 3), newest: true))
      await newer.value
      answer = .result(try JSONValue(encoding: old))
    }
    #expect(model.inUse.faults.staleReadsRefused == 0)
    #expect(transport.release(.threadReconcile, with: answer))
    await late.value
    #expect(model.inUse.faults.staleReadsRefused == 1)
    let byTurn = overtaker == "a turn's end"
    #expect(model.detail?.items == [tool(ended: !byTurn)])
    #expect(model.detail?.turns == [byTurn ? ended : running])
    await model.disconnect()
  }

  @Test func staleInitialReadKeepsOnlyExactSurvivingPendingIdentities() async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport, open: false)
    let survivor = request(.pending)
    var second = survivor
    second.id = "second"
    second.nativeRequestId = "second-native"
    var unknown = survivor
    unknown.id = "unknown"
    var wrongThread = survivor
    wrongThread.id = "wrong-thread"
    wrongThread.threadId = "elsewhere"
    var oldGeneration = survivor
    oldGeneration.adapterGeneration += 1
    var oldNative = survivor
    oldNative.id = "second"
    oldNative.nativeRequestId = "older-native"
    let terminal = request(.resolved)
    transport.script(.threadRead, [.hold])
    let opening = Task { await model.openThread(id: thread.id) }
    do {
      try await waitUntil("initial read held") { transport.heldCount(.threadRead) == 1 }
      model.apply(try event(.runtimeRequestOpened, survivor))
      model.apply(try event(.runtimeRequestOpened, second))
      let read = ThreadRead.Result(
        thread: thread, turns: [], items: [],
        requests: [unknown, second, wrongThread, oldGeneration, terminal, oldNative, survivor])
      let released = transport.release(.threadRead, with: .result(try JSONValue(encoding: read)))
      #expect(released)
      await opening.value
      #expect(model.detail?.requests == [second, survivor])
      #expect(model.canAnswer(survivor) && model.canAnswer(second))
    } catch {
      await model.disconnect()
      await opening.value
      throw error
    }
    await model.disconnect()
  }

  @Test func staleReadPreservesNewerSameThreadCards() async throws {
    let transport = ScriptedTransport()
    let model = try await model(transport)
    var newer = request(.pending)
    newer.id = "new-card"
    newer.nativeRequestId = "new-card-native"
    transport.script(.threadRead, [.hold])
    let opening = Task { await model.openThread(id: thread.id) }
    do {
      try await waitUntil("older read held") { transport.heldCount(.threadRead) == 1 }
      model.apply(try event(.runtimeRequestResolved, request(.resolved)))
      model.apply(try event(.runtimeRequestOpened, newer))
      let current = model.detail?.requests
      let stale = ThreadRead.Result(thread: thread, turns: [], items: [], requests: [request(.pending)])
      let released = transport.release(.threadRead, with: .result(try JSONValue(encoding: stale)))
      #expect(released)
      await opening.value
      #expect(model.detail?.requests == current && current == [newer])
      #expect(model.canAnswer(newer) && !model.canAnswer(request(.pending)))
    } catch {
      await model.disconnect()
      await opening.value
      throw error
    }
    await model.disconnect()
  }
}
