import Foundation
import Testing

@testable import WorkspaceProtocol

@Suite struct BackgroundTaskTests {
  private func task(
    status: String = "running", endReason: String? = nil, endedAt: String? = nil, details: JSONValue = [:]
  ) -> BackgroundTask {
    BackgroundTask(
      id: "t1", threadId: "th", runtime: "claude", kind: "terminal", nativeId: "n1", status: status,
      endReason: endReason, title: "sleep", details: details, startedAt: "2026-12-14T00:00:00Z",
      endedAt: endedAt, updatedAt: "2026-12-14T00:00:00Z")
  }

  @Test func everyFieldDecodesLeniently() throws {
    let task = try JSONCoding.decoder.decode(BackgroundTask.self, from: Data("{}".utf8))
    #expect(task.id == "")
    #expect(task.status == "")
    #expect(task.details == .object([:]))
    #expect(task.startedAt == "")
    #expect(task.endedAt == nil)
  }

  @Test func anUnknownStatusIsRunningUntilItHasAnEnd() {
    let open = task(status: "paused")
    #expect(open.state == .running)
    #expect(open.isOpen)
    let ended = task(status: "paused", endedAt: "2026-12-14T00:01:00Z")
    #expect(ended.state == .stopped)
    #expect(!ended.isOpen)
    #expect(task(status: "stopping").isOpen)
  }

  @Test func onlyFailedAndTwoKindsOfLostAreFailures() {
    #expect(task(status: "failed").isFailure)
    #expect(task(status: "lost", endReason: "vanished").isFailure)
    #expect(task(status: "lost", endReason: "runtimeExited").isFailure)
    #expect(!task(status: "lost", endReason: "coordinatorRestarted").isFailure)
    #expect(!task(status: "lost", endReason: "runtimeStopped").isFailure)
    #expect(!task(status: "stopped").isFailure)
    #expect(!task(status: "completed").isFailure)
  }

  @Test func detailsAccessorsReadVersionOne() {
    let one = task(details: [
      "v": .number(1), "url": "http://localhost:3000", "command": "npm run dev", "exitCode": .number(3),
      "monitor": .bool(true),
    ])
    #expect(one.url == "http://localhost:3000")
    #expect(one.command == "npm run dev")
    #expect(one.exitCode == 3)
    #expect(one.isMonitor)
    let two = task(details: [
      "v": .number(2), "url": "x", "command": "y", "exitCode": .number(3), "monitor": .bool(true),
    ])
    #expect(two.url == nil)
    #expect(two.command == nil)
    #expect(two.exitCode == nil)
    #expect(!two.isMonitor)
  }

  @Test func anExitCodeThatIsNotAnIntReadsNil() {
    func code(_ value: Double) -> Int? {
      task(details: ["v": .number(1), "exitCode": .number(value)]).exitCode
    }
    #expect(code(3) == 3)
    #expect(code(3.5) == nil)
    #expect(code(1e30) == nil)
    #expect(code(.infinity) == nil)
    #expect(code(.nan) == nil)
  }

  @Test func threadActivityCountsDefaultToZero() throws {
    let json = #"{"pendingRequests":0,"lastActivityAt":"2026-12-14T00:00:00Z"}"#
    let activity = try JSONCoding.decoder.decode(ThreadActivity.self, from: Data(json.utf8))
    #expect(activity.runningTasks == 0)
    #expect(activity.failedTasks == 0)
  }

  @Test func threadReadResultDecodesWithoutBackgroundTasks() throws {
    let thread = ConversationThread(id: "th", connectionId: "c", nativeThreadId: "n")
    let old = ThreadRead.Result(thread: thread, turns: [], items: [], requests: [])
    var object = try #require(try JSONValue(encoding: old).objectValue)
    object["backgroundTasks"] = nil
    let decoded = try JSONValue.object(object).decode(ThreadRead.Result.self)
    #expect(decoded.backgroundTasks == [])
    #expect(decoded.thread.tasksSeenAt == nil)
  }

  @Test func aReportRoundTripsThroughItsEvent() throws {
    let report = BackgroundTaskReport(
      nativeId: "bc5", kind: "terminal", phase: .started, nativeItemId: "toolu_1", title: "sleep",
      details: ["v": .number(1)], outputPath: "/tmp/x.output")
    let event = AdapterEvent.backgroundTaskReported(
      connectionId: "c", nativeThreadId: "s1", adapterGeneration: 2, report)
    #expect(event.kind == .backgroundTaskReported)
    #expect(event.nativeIds == ["threadId": "s1"])
    #expect(event.adapterGeneration == 2)
    #expect(event.backgroundTaskReport == report)
    let snapshot = AdapterEvent.backgroundTaskSnapshot(
      connectionId: "c", nativeThreadId: "s1", adapterGeneration: 2, nativeIds: ["a", "b"], reported: true)
    #expect(snapshot.kind == .backgroundTaskSnapshot)
    #expect(snapshot.backgroundTaskReport == nil)
    #expect(snapshot.payload["reported"]?.boolValue == true)
    #expect(snapshot.payload["nativeIds"]?.arrayValue?.compactMap(\.stringValue) == ["a", "b"])
  }

  @Test func coordinatorEventsCarryTheRowAndTheIds() throws {
    let row = task()
    let changed = try AdapterEvent.backgroundTaskChanged(row, connectionId: "c")
    #expect(changed.kind == .backgroundTaskChanged)
    #expect(changed.threadId == "th")
    #expect(try changed.payload["backgroundTask"]?.decode(BackgroundTask.self) == row)
    let removed = AdapterEvent.backgroundTaskRemoved(id: "t1", threadId: "th", connectionId: "c")
    #expect(removed.kind == .backgroundTaskRemoved)
    #expect(removed.threadId == "th")
    #expect(removed.payload["id"]?.stringValue == "t1")
    #expect(removed.payload["threadId"]?.stringValue == "th")
  }

  @Test func theNewKindsAreLastInTheSheetsOrder() {
    #expect(
      EventKind.allCases.suffix(4).map(\.rawValue) == [
        "background_task.reported", "background_task.snapshot", "background_task.changed",
        "background_task.removed",
      ])
  }

  private struct Bare: AgentAdapter {
    var kind: ConnectionKind { .codex }
    func inspectConnection() async throws -> ConnectionInspection { fatalError() }
    func createSession(_ input: NewSessionInput) async throws -> NativeSessionRef { fatalError() }
    func loadSession(_ ref: NativeSessionRef) async throws -> SessionSnapshot { fatalError() }
    func sendTurn(_ ref: NativeSessionRef, input: TurnInput) async throws -> SubmissionReceipt {
      fatalError()
    }
    func interrupt(_ ref: NativeSessionRef, turn: ActiveTurnRef) async throws -> StopReceipt { fatalError() }
    func respond(_ ref: RuntimeRequestRef, response: RuntimeResponse) async throws {}
    func reconcile(_ ref: NativeSessionRef, turn: ActiveTurnRef?) async throws -> ReconcileResult {
      fatalError()
    }
    func events() -> AsyncStream<AdapterEvent> { AsyncStream { $0.finish() } }
    func dispose() async {}
  }

  @Test func anAdapterWithoutTaskStopSaysUnsupported() async {
    let ref = NativeSessionRef(nativeSessionId: "s", nativeScope: "")
    await #expect {
      try await Bare().stopBackgroundTask(ref, nativeId: "n", stopHandle: nil)
    } throws: { error in
      (error as? WorkspaceError)?.code == .unsupportedCapability
    }
  }
}
