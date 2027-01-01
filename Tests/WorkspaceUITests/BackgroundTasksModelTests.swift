import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// Background task rows for tests, built by decoding JSON as the wire does.
enum BackgroundTaskFixture {
  static func task(
    _ id: String, thread: String = "t1", status: String = "running", endReason: String? = nil,
    title: String = "npm run dev", details: JSONValue = ["v": 1, "command": "npm run dev"],
    startedAt: String = PhoneFixture.at(0), endedAt: String? = nil,
    updatedAt: String = PhoneFixture.at(0), displayItemId: String? = nil
  ) -> BackgroundTask {
    var object: [String: JSONValue] = [
      "id": .string(id), "threadId": .string(thread), "runtime": "claude", "kind": "terminal",
      "nativeId": .string("n-\(id)"), "status": .string(status), "title": .string(title),
      "details": details, "startedAt": .string(startedAt), "updatedAt": .string(updatedAt),
    ]
    if let endReason { object["endReason"] = .string(endReason) }
    if let endedAt { object["endedAt"] = .string(endedAt) }
    if let displayItemId { object["displayItemId"] = .string(displayItemId) }
    return try! JSONValue.object(object).decode(BackgroundTask.self)
  }

  static func event(_ kind: EventKind, _ task: BackgroundTask) -> AdapterEvent {
    if kind == .backgroundTaskRemoved {
      return AdapterEvent.backgroundTaskRemoved(id: task.id, threadId: task.threadId, connectionId: "c1")
    }
    return try! AdapterEvent.backgroundTaskChanged(task, connectionId: "c1")
  }
}

@Suite(.serialized) @MainActor struct BackgroundTasksModelTests {
  private func read(
    _ thread: ConversationThread = PhoneFixture.thread(), tasks: [BackgroundTask] = []
  ) -> ThreadRead.Result {
    ThreadRead.Result(thread: thread, turns: [], items: [], requests: [], backgroundTasks: tasks)
  }

  private func open(
    tasks: [BackgroundTask] = [], threads: [ConversationThread] = [PhoneFixture.thread()],
    refetchDelay: Duration = .zero
  ) async throws -> (WorkspaceModel, ScriptedTransport) {
    let transport = PhoneFixture.transport(threads: threads)
    transport.setRead(read(tasks: tasks))
    let model = try await PhoneFixture.model(transport, clock: TestClock())
    model.refetchDelay = refetchDelay
    return (model, transport)
  }

  @Test func thePageClosesWhenAnotherThreadIsSelected() async throws {
    let (model, _) = try await open(threads: [PhoneFixture.thread("t1"), PhoneFixture.thread("t2")])
    model.openBackgroundPage(threadId: "t1")
    #expect(model.backgroundPage == "t1")
    await model.openThread(id: "t2")
    #expect(model.backgroundPage == nil)
    await model.disconnect()
  }

  @Test func thePageOpensOnlyForTheSelectedThread() async throws {
    let (model, _) = try await open(threads: [PhoneFixture.thread("t1"), PhoneFixture.thread("t2")])
    model.openBackgroundPage(threadId: "t2")
    #expect(model.backgroundPage == nil)
    model.openBackgroundPage(threadId: "t1")
    model.closeBackgroundPage()
    #expect(model.backgroundPage == nil)
    await model.disconnect()
  }

  @Test func theCapsuleShowsWhileTheOpenThreadHasRows() async throws {
    let (model, transport) = try await open(
      tasks: [BackgroundTaskFixture.task("a")],
      threads: [PhoneFixture.thread("t1"), PhoneFixture.thread("t2")])
    let t1 = try #require(model.threads.first { $0.id == "t1" })
    let t2 = try #require(model.threads.first { $0.id == "t2" })
    #expect(model.showsBackgroundCapsule(for: t1))
    #expect(!model.showsBackgroundCapsule(for: t2))
    let ended = BackgroundTaskFixture.task(
      "b", status: "completed", startedAt: PhoneFixture.at(0), endedAt: PhoneFixture.at(1))
    transport.setRead(read(tasks: [ended]))
    await model.openThread(id: "t1")
    try await waitUntil("ended row") { model.detail?.backgroundTasks.map(\.id) == ["b"] }
    #expect(model.showsBackgroundCapsule(for: t1))
    transport.setRead(read(tasks: []))
    await model.openThread(id: "t2")
    transport.setRead(read(PhoneFixture.thread("t1"), tasks: []))
    await model.openThread(id: "t1")
    try await waitUntil("no rows") { model.detail?.backgroundTasks.isEmpty == true }
    #expect(!model.showsBackgroundCapsule(for: t1))
    await model.disconnect()
  }

  @Test func signingOutClosesThePage() async throws {
    let (model, _) = try await open()
    model.openBackgroundPage(threadId: "t1")
    #expect(model.backgroundPage == "t1")
    model.forgetWorkspace()
    #expect(model.backgroundPage == nil)
    await model.disconnect()
  }

  @Test func revealInTranscriptAsksForTheLaunchingStep() async throws {
    let task = BackgroundTaskFixture.task("a", displayItemId: "i1")
    let (model, _) = try await open(tasks: [task])
    model.revealInTranscript(task)
    #expect(model.transcriptReveal == TranscriptReveal(threadId: "t1", itemId: "i1", serial: 1))
    model.revealInTranscript(task)
    #expect(model.transcriptReveal?.serial == 2)
    await model.disconnect()
  }

  @Test func aStepThatCannotBeShownIsSaidForTheNewestRequestOnly() async throws {
    let task = BackgroundTaskFixture.task("a", displayItemId: "i1")
    let (model, _) = try await open(tasks: [task])
    var heard: [String] = []
    model.announce = { heard.append($0) }
    model.revealInTranscript(task)
    let old = try #require(model.transcriptReveal)
    model.revealInTranscript(task)
    let new = try #require(model.transcriptReveal)
    model.revealed(old, .missing)
    for outcome in [RevealOutcome.shown, .inCard, .superseded] { model.revealed(new, outcome) }
    #expect(heard.isEmpty)
    model.revealed(new, .missing)
    model.revealed(new, .notDrawn)
    #expect(heard == Array(repeating: "That step is not in the transcript.", count: 2))
    await model.disconnect()
  }

  /// A transcript is given a request until one has answered it, whatever the answer.
  @Test(arguments: [RevealOutcome.shown, .inCard, .missing, .notDrawn, .superseded])
  func anAnsweredRequestIsGivenToNoTranscript(_ outcome: RevealOutcome) async throws {
    let task = BackgroundTaskFixture.task("a", displayItemId: "i1")
    let (model, _) = try await open(tasks: [task])
    model.announce = { _ in }
    #expect(model.unansweredReveal == nil)
    model.revealInTranscript(task)
    let first = try #require(model.unansweredReveal)
    model.revealed(first, outcome)
    #expect(model.unansweredReveal == nil)
    // The serial counts on, and an older answer does not stand for a newer request.
    model.revealInTranscript(task)
    let second = try #require(model.unansweredReveal)
    model.revealInTranscript(task)
    let third = try #require(model.unansweredReveal)
    #expect([first, second, third].map(\.serial) == [1, 2, 3])
    model.revealed(second, .superseded)
    #expect(model.unansweredReveal == third)
    // Nor does one that comes late open a newer one again.
    model.revealed(third, outcome)
    model.revealed(second, .superseded)
    #expect(model.unansweredReveal == nil && model.transcriptReveal == third)
    await model.disconnect()
  }

  /// The iPhone's pager cannot be hosted here, so the sources say what each transcript is given.
  @Test func everyTranscriptIsGivenOnlyAnUnansweredRequest() throws {
    let code = try SourceScan.code(in: "Sources/WorkspaceUI")
    func files(giving request: String) throws -> Set<String> {
      let given = "\\breveal:.*\\b\(request)\\b"
      return Set(try code.filter { try !SourceScan.matches(of: given, in: $0.value).isEmpty }.keys)
    }
    #expect(
      try files(giving: "unansweredReveal") == [
        "Sources/WorkspaceUI/ThreadsView.swift", "Sources/WorkspaceUI/Tabs/ThreadPager.swift",
      ])
    #expect(try files(giving: "transcriptReveal").isEmpty)
  }

  @Test func aTaskWithoutAStepRevealsNothing() async throws {
    let task = BackgroundTaskFixture.task("a")
    let (model, _) = try await open(tasks: [task])
    model.revealInTranscript(task)
    #expect(model.transcriptReveal == nil)
    await model.disconnect()
  }

  @Test func aTaskOfAnotherThreadRevealsNothing() async throws {
    let task = BackgroundTaskFixture.task("a", thread: "other", displayItemId: "i1")
    let (model, _) = try await open()
    model.revealInTranscript(task)
    #expect(model.transcriptReveal == nil)
    await model.disconnect()
  }

  @Test func threadReadFillsTheDetailsTasks() async throws {
    let b = BackgroundTaskFixture.task("b", startedAt: PhoneFixture.at(10))
    let a = BackgroundTaskFixture.task("a", startedAt: PhoneFixture.at(5))
    let (model, _) = try await open(tasks: [b, a])
    #expect(model.detail?.backgroundTasks.map(\.id) == ["a", "b"])
    await model.disconnect()
  }

  // The next four tests hold the refetch back for a minute, so `detail` shows only the event's patch.

  @Test func aChangedEventUpsertsTheRow() async throws {
    let (model, transport) = try await open(refetchDelay: .seconds(60))
    transport.emit(BackgroundTaskFixture.event(.backgroundTaskChanged, BackgroundTaskFixture.task("a")))
    try await waitUntil("the row") { model.detail?.backgroundTasks.count == 1 }
    transport.emit(
      BackgroundTaskFixture.event(
        .backgroundTaskChanged,
        BackgroundTaskFixture.task("a", status: "stopping", updatedAt: PhoneFixture.at(5))))
    try await waitUntil("stopping") { model.detail?.backgroundTasks.first?.state == .stopping }
    #expect(model.detail?.backgroundTasks.count == 1)
    await model.disconnect()
  }

  @Test func aRemovedEventDropsTheRow() async throws {
    let task = BackgroundTaskFixture.task("a")
    // The read keeps returning the row, so only the removal patch can empty the detail.
    let (model, transport) = try await open(tasks: [task], refetchDelay: .seconds(60))
    #expect(model.detail?.backgroundTasks.count == 1)
    transport.emit(BackgroundTaskFixture.event(.backgroundTaskRemoved, task))
    try await waitUntil("gone") { model.detail?.backgroundTasks.isEmpty == true }
    await model.disconnect()
  }

  @Test func aTerminalRowNeverReopens() async throws {
    let failed = BackgroundTaskFixture.task(
      "a", status: "failed", endedAt: PhoneFixture.at(5), updatedAt: PhoneFixture.at(5))
    let (model, transport) = try await open(tasks: [failed], refetchDelay: .seconds(60))
    transport.emit(
      BackgroundTaskFixture.event(
        .backgroundTaskChanged, BackgroundTaskFixture.task("a", updatedAt: PhoneFixture.at(9))))
    // Events apply in order: once the marker row is in, the reopening event has been applied.
    transport.emit(
      BackgroundTaskFixture.event(
        .backgroundTaskChanged, BackgroundTaskFixture.task("m", startedAt: PhoneFixture.at(50))))
    try await waitUntil("the marker") { model.detail?.backgroundTasks.count == 2 }
    #expect(model.detail?.backgroundTasks.first?.state == .failed)
    await model.disconnect()
  }

  @Test func anOlderRowDoesNotReplaceANewerOne() async throws {
    let current = BackgroundTaskFixture.task("a", updatedAt: PhoneFixture.at(20))
    let (model, transport) = try await open(tasks: [current], refetchDelay: .seconds(60))
    transport.emit(
      BackgroundTaskFixture.event(
        .backgroundTaskChanged,
        BackgroundTaskFixture.task("a", title: "old", updatedAt: PhoneFixture.at(10))))
    transport.emit(
      BackgroundTaskFixture.event(
        .backgroundTaskChanged, BackgroundTaskFixture.task("m", startedAt: PhoneFixture.at(50))))
    try await waitUntil("the marker") { model.detail?.backgroundTasks.count == 2 }
    #expect(model.detail?.backgroundTasks.first?.title == "npm run dev")
    await model.disconnect()
  }

  @Test func aRefetchReplacesTheTasksFromTheRead() async throws {
    let (model, transport) = try await open()
    transport.setRead(read(tasks: [BackgroundTaskFixture.task("z")]))
    transport.emit(
      AdapterEvent(
        kind: .threadUpdated, connectionId: "c1", threadId: "t1",
        payload: ["thread": try JSONValue(encoding: PhoneFixture.thread())]))
    try await waitUntil("the read's row") { model.detail?.backgroundTasks.map(\.id) == ["z"] }
    await model.disconnect()
  }

  /// A read issued before a row ended answers with it still open: the ended row stays ended. The read
  /// also carries a marker row, so the test knows the read has been applied.
  @Test func aStaleReadNeverReopensAnEndedRow() async throws {
    typealias F = BackgroundTaskFixture
    let (model, transport) = try await open(tasks: [F.task("a")])
    let marker = F.task("m", startedAt: PhoneFixture.at(50))
    transport.setRead(read(tasks: [F.task("a", updatedAt: PhoneFixture.at(1)), marker]))
    transport.emit(
      F.event(
        .backgroundTaskChanged,
        F.task("a", status: "failed", endedAt: PhoneFixture.at(5), updatedAt: PhoneFixture.at(5))))
    try await waitUntil("the read") { model.detail?.backgroundTasks.contains { $0.id == "m" } == true }
    #expect(model.detail?.backgroundTasks.first?.state == .failed)
    // A later read of the open thread (any thread change) keeps it ended too.
    transport.setRead(read(tasks: [F.task("a", updatedAt: PhoneFixture.at(2))]))
    transport.emit(
      AdapterEvent(
        kind: .threadUpdated, connectionId: "c1", threadId: "t1",
        payload: ["thread": try JSONValue(encoding: PhoneFixture.thread())]))
    try await waitUntil("the second read") { model.detail?.backgroundTasks.count == 1 }
    #expect(model.detail?.backgroundTasks.first?.state == .failed)
    await model.disconnect()
  }

  @Test func anEventForAnotherThreadLeavesTheDetailAndRereadsItsRow() async throws {
    let mine = BackgroundTaskFixture.task("a")
    let (model, transport) = try await open(
      tasks: [mine], threads: [PhoneFixture.thread(), PhoneFixture.thread("t2")])
    let before = transport.recorded(.threadRead).count
    transport.emit(
      BackgroundTaskFixture.event(
        .backgroundTaskChanged, BackgroundTaskFixture.task("b", thread: "t2")))
    try await waitUntil("a read of t2") {
      transport.recorded(.threadRead).dropFirst(before).contains {
        $0.params["threadId"] == "t2" && $0.params["peek"] == true
      }
    }
    #expect(model.detail?.backgroundTasks.map(\.id) == ["a"])
    await model.disconnect()
  }
}

@Suite(.serialized) @MainActor struct BackgroundTaskActionTests {
  private typealias F = BackgroundTaskFixture

  private func stopReply(_ tasks: [BackgroundTask]) -> ScriptedTransport.Reply {
    .result(try! JSONValue(encoding: BackgroundTaskStop.Result(tasks: tasks)))
  }

  private func open(
    tasks: [BackgroundTask], threads: [ConversationThread] = [PhoneFixture.thread()],
    refetchDelay: Duration = .seconds(60), online: Bool? = true
  ) async throws -> (WorkspaceModel, ScriptedTransport) {
    let transport = PhoneFixture.transport(threads: threads)
    transport.setRead(
      ThreadRead.Result(
        thread: threads[0], turns: [], items: [], requests: [], backgroundTasks: tasks))
    let model = try await PhoneFixture.model(transport, clock: TestClock(), online: online)
    model.refetchDelay = refetchDelay
    return (model, transport)
  }

  private func state(_ model: WorkspaceModel, _ id: String) -> BackgroundTask.State? {
    model.detail?.backgroundTasks.first { $0.id == id }?.state
  }

  private func failing(_ count: Int) -> ConversationThread {
    var thread = PhoneFixture.thread()
    thread.activity?.failedTasks = count
    return thread
  }

  @Test func stopSendsTheTaskIdAndShowsStoppingAtOnce() async throws {
    let (model, transport) = try await open(tasks: [F.task("a")])
    transport.script(.backgroundTaskStop, [.hold])
    let stop = Task { await model.stopBackgroundTask(id: "a") }
    try await waitUntil("stopping") { state(model, "a") == .stopping }
    try await waitUntil("held") { transport.heldCount(.backgroundTaskStop) == 1 }
    let call = try #require(transport.recorded(.backgroundTaskStop).first)
    #expect(call.params["taskId"] == "a")
    #expect(call.operationId != nil)
    transport.release(
      .backgroundTaskStop,
      with: stopReply([F.task("a", status: "stopping", updatedAt: PhoneFixture.at(5))]))
    await stop.value
    #expect(state(model, "a") == .stopping)
    #expect(model.backgroundTaskNotes["t1"] == nil)
    await model.disconnect()
  }

  @Test func aRefusedStopPutsTheRowBackAndSaysWhy() async throws {
    let (model, transport) = try await open(tasks: [F.task("a")])
    transport.script(.backgroundTaskStop, [.failure(WorkspaceError(.deviceOffline, "offline"))])
    await model.stopBackgroundTask(id: "a")
    #expect(state(model, "a") == .running)
    #expect(model.backgroundTaskNotes["t1"] != nil)
    #expect(model.lastError == nil)
    #expect(!model.busy)
    // The next Stop clears the note.
    transport.script(.backgroundTaskStop, [stopReply([F.task("a", status: "stopping")])])
    await model.stopBackgroundTask(id: "a")
    #expect(model.backgroundTaskNotes["t1"] == nil)
    await model.disconnect()
  }

  @Test func stopAllSendsTheThreadAndAll() async throws {
    let (model, transport) = try await open(tasks: [F.task("a"), F.task("b", startedAt: PhoneFixture.at(1))])
    transport.script(.backgroundTaskStop, [.hold])
    let stop = Task { await model.stopAllBackgroundTasks(threadId: "t1") }
    try await waitUntil("held") { transport.heldCount(.backgroundTaskStop) == 1 }
    let call = try #require(transport.recorded(.backgroundTaskStop).first)
    #expect(call.params["threadId"] == "t1")
    #expect(call.params["all"] == true)
    #expect(state(model, "a") == .stopping)
    #expect(state(model, "b") == .stopping)
    transport.release(.backgroundTaskStop, with: stopReply([]))
    await stop.value
    await model.disconnect()
  }

  @Test func stopAllWithNothingOpenSendsNothing() async throws {
    let done = F.task("a", status: "completed", endedAt: PhoneFixture.at(2))
    let (model, transport) = try await open(tasks: [done])
    await model.stopAllBackgroundTasks(threadId: "t1")
    #expect(transport.recorded(.backgroundTaskStop).isEmpty)
    await model.disconnect()
  }

  @Test func stopOfAnEndedOrStoppingRowSendsNothing() async throws {
    let (model, transport) = try await open(tasks: [
      F.task("done", status: "completed", endedAt: PhoneFixture.at(2)),
      F.task("stopping", status: "stopping", startedAt: PhoneFixture.at(1)),
    ])
    await model.stopBackgroundTask(id: "done")
    await model.stopBackgroundTask(id: "stopping")
    await model.stopBackgroundTask(id: "nope")
    #expect(transport.recorded(.backgroundTaskStop).isEmpty)
    await model.disconnect()
  }

  @Test func stopDoesNothingWhileTheMacIsOffline() async throws {
    let (model, transport) = try await open(tasks: [F.task("a")], online: nil)
    transport.emit(PhoneFixture.presence(online: false, lastSeen: -120))
    let thread = try #require(model.detail?.thread)
    try await waitUntil("offline") { model.controlsDisabledReason(for: thread) != nil }
    #expect(!model.canStopBackgroundTasks(in: thread))
    await model.stopBackgroundTask(id: "a")
    await model.stopAllBackgroundTasks(threadId: "t1")
    #expect(transport.recorded(.backgroundTaskStop).isEmpty)
    #expect(state(model, "a") == .running)
    await model.disconnect()
  }

  @Test func theMacCanAlwaysStop() async throws {
    let (model, _) = try await open(tasks: [], online: nil)
    model.accountSource = .coordinator
    #expect(model.canStopBackgroundTasks(in: PhoneFixture.thread()))
    await model.disconnect()
  }

  @Test func theReplysRowsStayOverAnOlderRead() async throws {
    let (model, transport) = try await open(
      tasks: [F.task("a", updatedAt: PhoneFixture.at(1))], refetchDelay: .zero)
    transport.script(
      .backgroundTaskStop,
      [stopReply([F.task("a", status: "stopping", updatedAt: PhoneFixture.at(20))])])
    await model.stopBackgroundTask(id: "a")
    func reread(_ tasks: [BackgroundTask]) async throws {
      let before = transport.recorded(.threadRead).count
      transport.setRead(
        ThreadRead.Result(
          thread: PhoneFixture.thread(), turns: [], items: [], requests: [], backgroundTasks: tasks))
      transport.emit(
        AdapterEvent(
          kind: .threadUpdated, connectionId: "c1", threadId: "t1",
          payload: ["thread": try JSONValue(encoding: PhoneFixture.thread())]))
      try await waitUntil("a read") { transport.recorded(.threadRead).count > before }
      try await waitUntil("settled") { model.refetchTasks["t1"] == nil }
    }
    try await reread([F.task("a", updatedAt: PhoneFixture.at(10))])
    #expect(state(model, "a") == .stopping)
    try await reread([
      F.task("a", status: "stopped", endedAt: PhoneFixture.at(30), updatedAt: PhoneFixture.at(30))
    ])
    try await waitUntil("stopped") { state(model, "a") == .stopped }
    await model.disconnect()
  }

  /// The Stop's reply (`stopping`, newer than the read) is held in the overlay; a stale read after the
  /// row's end must not put the overlay's `stopping` back over `stopped`.
  @Test func aStaleReadNeverPutsTheOverlayOverAStoppedRow() async throws {
    let (model, transport) = try await open(
      tasks: [F.task("a", updatedAt: PhoneFixture.at(1))], refetchDelay: .zero)
    transport.script(
      .backgroundTaskStop,
      [stopReply([F.task("a", status: "stopping", updatedAt: PhoneFixture.at(20))])])
    await model.stopBackgroundTask(id: "a")
    let marker = F.task("m", startedAt: PhoneFixture.at(50))
    transport.setRead(
      ThreadRead.Result(
        thread: PhoneFixture.thread(), turns: [], items: [], requests: [],
        backgroundTasks: [F.task("a", updatedAt: PhoneFixture.at(10)), marker]))
    transport.emit(
      F.event(
        .backgroundTaskChanged,
        F.task("a", status: "stopped", endedAt: PhoneFixture.at(30), updatedAt: PhoneFixture.at(30))))
    try await waitUntil("the read") { state(model, "m") != nil }
    #expect(state(model, "a") == .stopped)
    await model.disconnect()
  }

  @Test func aReadDuringAStopStillShowsStoppingUntilItFails() async throws {
    let (model, transport) = try await open(
      tasks: [F.task("a", updatedAt: PhoneFixture.at(1))], refetchDelay: .zero)
    transport.script(.backgroundTaskStop, [.hold])
    let stop = Task { await model.stopBackgroundTask(id: "a") }
    try await waitUntil("held") { transport.heldCount(.backgroundTaskStop) == 1 }
    let before = transport.recorded(.threadRead).count
    transport.emit(
      AdapterEvent(
        kind: .threadUpdated, connectionId: "c1", threadId: "t1",
        payload: ["thread": try JSONValue(encoding: PhoneFixture.thread())]))
    try await waitUntil("a read") { transport.recorded(.threadRead).count > before }
    try await waitUntil("settled") { model.refetchTasks["t1"] == nil }
    #expect(state(model, "a") == .stopping)
    transport.release(.backgroundTaskStop, with: .failure(WorkspaceError(.deviceOffline, "offline")))
    await stop.value
    #expect(state(model, "a") == .running)
    #expect(model.pendingStops.isEmpty)
    await model.disconnect()
  }

  @Test func aStopUsesTheRelaysLongTimeout() {
    #expect(WorkspaceModel.relayTimeout(for: .backgroundTaskStop) == .seconds(100))
  }

  @Test func markTasksSeenSendsNowOnceWhileAFailureIsUnseen() async throws {
    let (model, transport) = try await open(tasks: [], threads: [failing(1)])
    transport.script(
      .threadUpdate, [.result(try JSONValue(encoding: ThreadCreate.Result(thread: failing(0))))])
    await model.markTasksSeen(threadId: "t1")
    await model.markTasksSeen(threadId: "t1")
    let calls = transport.recorded(.threadUpdate)
    #expect(calls.count == 1)
    #expect(calls.first?.params["tasksSeenAt"] == .string(Timestamp.string(from: model.now())))
    await model.disconnect()
  }

  @Test func aSeenStampIsNeverBeforeTheNewestFailedEnd() async throws {
    // The Mac's clock runs ahead: the failed row ended after this clock's now.
    let failed = F.task(
      "a", status: "failed", endedAt: PhoneFixture.at(100), updatedAt: PhoneFixture.at(100))
    let earlier = F.task(
      "b", status: "lost", startedAt: PhoneFixture.at(1), endedAt: PhoneFixture.at(50),
      updatedAt: PhoneFixture.at(50))
    let (model, transport) = try await open(tasks: [failed, earlier], threads: [failing(2)])
    transport.script(
      .threadUpdate, [.result(try JSONValue(encoding: ThreadCreate.Result(thread: failing(0))))])
    await model.markTasksSeen(threadId: "t1")
    #expect(transport.recorded(.threadUpdate).first?.params["tasksSeenAt"] == .string(PhoneFixture.at(100)))
    await model.disconnect()
  }

  @Test func aSeenStampKeepsTheStoredEndStringItself() async throws {
    // `.002Z` parses to a Date that formats back as `.001Z`: a stamp made through a Date would sit a
    // millisecond before the end, and the coordinator would count the failure unseen.
    let ahead = PhoneFixture.at(100).replacingOccurrences(of: ".000Z", with: ".002Z")
    #expect(ahead != PhoneFixture.at(100))
    #expect(Timestamp.date(from: ahead).map { Timestamp.string(from: $0) } != ahead)
    let failed = F.task("a", status: "failed", endedAt: ahead, updatedAt: ahead)
    let (model, transport) = try await open(tasks: [failed], threads: [failing(1)])
    transport.script(
      .threadUpdate, [.result(try JSONValue(encoding: ThreadCreate.Result(thread: failing(0))))])
    await model.markTasksSeen(threadId: "t1")
    #expect(transport.recorded(.threadUpdate).first?.params["tasksSeenAt"] == .string(ahead))
    await model.disconnect()
  }

  @Test func aReplyStillCountingAFailureLetsTheNextMarkSendAgain() async throws {
    let (model, transport) = try await open(tasks: [], threads: [failing(1)])
    transport.script(
      .threadUpdate,
      [
        .result(try JSONValue(encoding: ThreadCreate.Result(thread: failing(1)))),
        .result(try JSONValue(encoding: ThreadCreate.Result(thread: failing(0)))),
      ])
    await model.markTasksSeen(threadId: "t1")
    await model.markTasksSeen(threadId: "t1")
    await model.markTasksSeen(threadId: "t1")
    #expect(transport.recorded(.threadUpdate).count == 2)
    await model.disconnect()
  }

  @Test func markTasksSeenDoesNothingWithoutAFailure() async throws {
    let (model, transport) = try await open(tasks: [], threads: [failing(0)])
    await model.markTasksSeen(threadId: "t1")
    #expect(transport.recorded(.threadUpdate).isEmpty)
    await model.disconnect()
  }

  @Test func aNewFailureAfterASeenOneIsSentAgain() async throws {
    let (model, transport) = try await open(tasks: [], threads: [failing(1)])
    transport.script(
      .threadUpdate,
      [
        .result(try JSONValue(encoding: ThreadCreate.Result(thread: failing(0)))),
        .result(try JSONValue(encoding: ThreadCreate.Result(thread: failing(0)))),
      ])
    await model.markTasksSeen(threadId: "t1")
    model.store(failing(0))
    model.store(failing(1))
    await model.markTasksSeen(threadId: "t1")
    #expect(transport.recorded(.threadUpdate).count == 2)
    await model.disconnect()
  }

  @Test func aFailedSeenSendIsTriedAgain() async throws {
    let (model, transport) = try await open(tasks: [], threads: [failing(1)])
    transport.script(
      .threadUpdate,
      [
        .failure(WorkspaceError(.deviceOffline, "offline")),
        .result(try JSONValue(encoding: ThreadCreate.Result(thread: failing(1)))),
      ])
    await model.markTasksSeen(threadId: "t1")
    await model.markTasksSeen(threadId: "t1")
    #expect(transport.recorded(.threadUpdate).count == 2)
    await model.disconnect()
  }
}

@Suite struct BackgroundTaskMergeTests {
  private typealias F = BackgroundTaskFixture

  @Test func insertsSortedByStart() {
    let late = F.task("a", startedAt: PhoneFixture.at(9))
    let early = F.task("b", startedAt: PhoneFixture.at(1))
    let merged = BackgroundTaskMerge.merged([late], with: early)
    #expect(merged.map(\.id) == ["b", "a"])
  }

  @Test func keepsATerminalRowAgainstAnOpenOne() {
    let done = F.task("a", status: "completed", endedAt: PhoneFixture.at(2), updatedAt: PhoneFixture.at(2))
    let merged = BackgroundTaskMerge.merged([done], with: F.task("a", updatedAt: PhoneFixture.at(8)))
    #expect(merged == [done])
  }

  @Test func anOverlayRowWinsUntilTheReadCatchesUp() {
    let overlay = F.task("a", status: "stopping", updatedAt: PhoneFixture.at(20))
    let older = F.task("a", updatedAt: PhoneFixture.at(10))
    let equal = F.task("a", updatedAt: PhoneFixture.at(20))
    let newer = F.task("a", updatedAt: PhoneFixture.at(30))
    #expect(BackgroundTaskMerge.merged(read: [older], over: ["a": overlay]) == [overlay])
    #expect(BackgroundTaskMerge.merged(read: [equal], over: ["a": overlay]) == [equal])
    #expect(BackgroundTaskMerge.merged(read: [newer], over: ["a": overlay]) == [newer])
  }

  @Test func aFoldedReadKeepsEndedAndNewerRowsAndDropsMissingOnes() {
    let failed = F.task("a", status: "failed", endedAt: PhoneFixture.at(5), updatedAt: PhoneFixture.at(5))
    let newer = F.task("b", title: "newer", updatedAt: PhoneFixture.at(20))
    let gone = F.task("c")
    let read = [F.task("a", updatedAt: PhoneFixture.at(9)), F.task("b", updatedAt: PhoneFixture.at(10))]
    #expect(BackgroundTaskMerge.folded(read: read, over: [failed, newer, gone]) == [failed, newer])
    let caughtUp = F.task("b", title: "caught up", updatedAt: PhoneFixture.at(30))
    #expect(BackgroundTaskMerge.folded(read: [caughtUp], over: [newer]) == [caughtUp])
  }

  @Test func anOverlayRowNotInTheReadIsDropped() {
    let overlay = F.task("gone", updatedAt: PhoneFixture.at(20))
    #expect(BackgroundTaskMerge.merged(read: [], over: ["gone": overlay]).isEmpty)
  }
}
