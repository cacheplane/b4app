import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// Defect 9: VoiceOver hears a request that needs the owner and how a turn ended, once each.
@Suite struct AnnouncementTests {
  func ended(
    _ id: String, _ outcome: TurnOutcome?, submission: SubmissionState = .acknowledged
  ) -> AdapterEvent {
    var turn = PhoneFixture.turn(id, operationId: "op-\(id)", status: .terminal)
    turn.outcome = outcome
    turn.submission = submission
    return PhoneFixture.turnEvent(.turnFinished, turn)
  }

  func opened(_ id: String, _ kind: RuntimeRequestKind, state: RuntimeRequestState = .pending) -> AdapterEvent
  {
    let request = RuntimeRequest(
      id: id, nativeRequestId: "n-\(id)", threadId: "t1", adapterGeneration: 1, kind: kind, state: state,
      payload: [:])
    return AdapterEvent(
      kind: .runtimeRequestOpened, connectionId: "c1", threadId: "t1",
      payload: ["runtimeRequest": try! JSONValue(encoding: request)])
  }

  @Test func aTurnsEndSaysHowItEnded() {
    #expect(Announcement.of(ended("A", .completed)) == .init(key: "turn:A", text: "Turn finished."))
    #expect(Announcement.of(ended("A", .failed))?.text == "Turn failed.")
    #expect(Announcement.of(ended("A", .cancelled))?.text == "Turn stopped.")
    #expect(Announcement.of(ended("A", .failed, submission: .prepared))?.text == "Not sent.")
    #expect(Announcement.of(ended("A", nil))?.text == "Turn ended.")
  }

  @Test func archivedRefusalIsSpokenWithoutTheNativeDiagnostic() {
    func spoken(_ submission: SubmissionState) -> String? {
      var event = ended("A", .failed, submission: submission)
      var fields = event.payload.objectValue ?? [:]
      fields["sendFailure"] = "native_session_archived"
      fields["error"] = ["message": "private diagnostic"]
      event.payload = .object(fields)
      return Announcement.of(event)?.text
    }
    #expect(spoken(.prepared) == ArchivedSendRecovery.explanation)
    #expect(spoken(.acknowledged) == "Turn failed.")
  }

  @Test func aRequestSaysWhatItAsks() {
    #expect(
      Announcement.of(opened("r1", .commandApproval))
        == .init(key: "request:r1", text: "The agent wants to run a command."))
    #expect(Announcement.of(opened("r2", .userQuestion))?.text == "The agent has a question.")
    #expect(Announcement.of(opened("r3", .commandApproval, state: .resolved)) == nil)
  }

  @Test func otherEventsSayNothing() {
    var running = PhoneFixture.turn("A", operationId: "op-A")
    running.status = .running
    #expect(Announcement.of(PhoneFixture.turnEvent(.turnStateChanged, running)) == nil)
    #expect(Announcement.of(PhoneFixture.turnEvent(.turnFinished, running)) == nil)
  }
}

@Suite(.serialized) @MainActor struct AnnouncementModelTests {
  @Test func theOpenThreadIsHeardOnceAndOthersNotAtAll() async throws {
    let transport = PhoneFixture.transport(threads: [PhoneFixture.thread("t1"), PhoneFixture.thread("t2")])
    let model = try await PhoneFixture.model(transport, clock: TestClock())
    var heard: [String] = []
    model.announce = { heard.append($0) }
    let tests = AnnouncementTests()
    transport.emit(tests.opened("r1", .commandApproval))
    transport.emit(tests.opened("r1", .commandApproval))
    var other = PhoneFixture.turn("B", in: "t2", operationId: "op-B", status: .terminal)
    other.outcome = .failed
    transport.emit(PhoneFixture.turnEvent(.turnFinished, other))
    transport.emit(tests.ended("A", .failed))
    transport.emit(tests.ended("A", .failed))
    try await waitUntil("heard") { heard.count >= 2 }
    try await Task.sleep(for: .milliseconds(100))
    #expect(heard == ["The agent wants to run a command.", "Turn failed."])
    await model.disconnect()
  }
}
