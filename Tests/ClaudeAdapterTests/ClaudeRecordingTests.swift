import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// What the tracker says for the coordinator to record: which calls were sent with a change to the list,
/// and why a turn failed.
@Suite struct ClaudeRecordingTests {
  private func tracker() -> ClaudeTurnTracker {
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 1)
    tracker.beginTurn(uuid: "turn-1")
    return tracker
  }

  private func run(_ tracker: inout ClaudeTurnTracker, _ lines: String...) -> [AdapterEvent] {
    lines.flatMap { tracker.translate(ClaudeStream.decodeFrame($0)) }
  }

  private func use(
    _ id: String, _ name: String, _ input: String, message: String, parent: String = "null"
  ) -> String {
    #"{"type":"assistant","uuid":"u-\#(id)","message":{"id":"\#(message)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]},"parent_tool_use_id":\#(parent),"session_id":"s1"}"#
  }

  private func done(_ id: String) -> String {
    #"{"type":"user","uuid":"r-\#(id)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"ok"}]},"parent_tool_use_id":null,"session_id":"s1"}"#
  }

  private let todos =
    #"{"todos":[{"content":"Read","status":"completed"},{"content":"Write","status":"in_progress"}]}"#

  private func together(_ events: [AdapterEvent]) -> [[String]?] {
    events.filter { $0.payload["type"]?.stringValue == "taskList" }
      .map { $0.payload["sentTogether"]?.arrayValue?.compactMap(\.stringValue) }
  }

  @Test func aChangeNamesTheCallsOfItsOwnMessage() {
    var t = tracker()
    let events = run(
      &t,
      use("old", "Bash", #"{"command":"ls"}"#, message: "m1"), done("old"),
      use("list", "TodoWrite", todos, message: "m2"),
      use("new", "Bash", #"{"command":"make"}"#, message: "m2"),
      // A sub-agent's call is not one the session's own message sent.
      use("inner", "Bash", #"{"command":"pwd"}"#, message: "m3", parent: #""agent""#),
      done("list"))
    #expect(together(events) == [["new"]])
  }

  @Test func aChangeSentAloneNamesNone() {
    var t = tracker()
    #expect(together(run(&t, use("list", "TodoWrite", todos, message: "m1"), done("list"))) == [nil])
  }

  private func limit(_ status: String, _ extra: String = "") -> String {
    #"{"type":"rate_limit_event","rate_limit_info":{"status":"\#(status)"\#(extra)},"uuid":"u","session_id":"s1"}"#
  }

  private func failure(_ error: String?, before: String...) -> String? {
    var t = tracker()
    for line in before { _ = run(&t, line) }
    if let error {
      _ = run(
        &t,
        #"{"type":"assistant","uuid":"a","message":{"id":"m","role":"assistant","content":[{"type":"text","text":"Its own words"}]},"error":"\#(error)","parent_tool_use_id":null,"session_id":"s1"}"#
      )
    }
    let ended = run(
      &t,
      #"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"Its own words","user_message_uuid":"turn-1","session_id":"s1"}"#
    )
    return ended.last { $0.kind == .turnFinished }?.payload["turnFailure"]?.stringValue
  }

  @Test func theCauseComesFromTheErrorClaudeCodeNames() {
    #expect(failure("authentication_failed") == "signed_out")
    #expect(failure("billing_error") == "billing")
    #expect(failure("model_not_found") == "model_unavailable")
    #expect(failure("server_error") == "provider_busy")
    #expect(failure("account_on_hold") == "account_refused")
    #expect(failure("unknown") == nil)
    #expect(failure(nil) == nil)
  }

  @Test func aRetrySaysWhy() {
    func cause(_ fields: String) -> String? {
      var t = tracker()
      return run(&t, #"{"type":"system","subtype":"api_retry","attempt":1,\#(fields),"session_id":"s1"}"#)
        .first { $0.kind == .adapterError }?.payload["turnFailure"]?.stringValue
    }
    #expect(cause(#""error":"unknown","error_status":null"#) == "connection")
    #expect(cause(#""error":"server_error","error_status":529"#) == "provider_busy")
    #expect(cause(#""error":"rate_limit","error_status":429"#) == "rate_limit")
  }

  /// A plan's limit and a short burst are the same error; the plan's own state tells them apart.
  @Test func aRateLimitIsThePlansOnlyWhenThePlanRefuses() {
    #expect(failure("rate_limit") == "rate_limit")
    #expect(failure("rate_limit", before: limit("rejected")) == "usage_limit")
    #expect(failure("rate_limit", before: limit("rejected"), limit("allowed")) == "rate_limit")
    #expect(
      failure("rate_limit", before: limit("rejected", #","errorCode":"credits_required""#)) == "billing")
  }

  @Test func aProcessThatEndsSaysSo() {
    var t = tracker()
    let ended = t.processExited(status: "9").first { $0.kind == .turnFinished }
    #expect(ended?.payload["turnFailure"]?.stringValue == "runtime_exited")
  }
}
