import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

private func frames(_ text: String) -> [ClaudeStream.Frame] {
  text.split(separator: "\n").map { ClaudeStream.decodeFrame(String($0)) }
}

private func run(_ tracker: inout ClaudeTurnTracker, _ text: String) -> [AdapterEvent] {
  frames(text).flatMap { tracker.translate($0) }
}

private let streamedTurn = """
  {"type":"system","subtype":"hook_started","hook_name":"SessionStart:startup","session_id":"s1"}
  {"type":"system","subtype":"init","session_id":"s1","cwd":"/w","model":"claude-x","permissionMode":"default","apiKeySource":"none","claude_code_version":"2.1.282","tools":[],"capabilities":["interrupt_receipt_v1"]}
  {"type":"user","message":{"role":"user","content":[{"type":"text","text":"hi"}]},"session_id":"s1","uuid":"turn-1","isReplay":true}
  {"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_1","role":"assistant","content":[]}},"session_id":"s1","user_message_uuid":"turn-1"}
  {"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}},"session_id":"s1"}
  {"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hel"}},"session_id":"s1"}
  {"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"lo"}},"session_id":"s1"}
  {"type":"stream_event","event":{"type":"message_stop"},"session_id":"s1"}
  {"type":"assistant","message":{"id":"msg_1","role":"assistant","model":"claude-x","content":[{"type":"text","text":"Hello"}]},"session_id":"s1","uuid":"a1","user_message_uuid":"turn-1"}
  {"type":"result","subtype":"success","is_error":false,"duration_ms":5,"num_turns":1,"total_cost_usd":0.01,"result":"Hello","session_id":"s1","user_message_uuid":"turn-1"}
  """

@Suite struct ClaudeTurnTrackerTests {
  /// A tracker whose send `turn-1` is written and not yet acknowledged.
  private func sent() -> ClaudeTurnTracker {
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 2)
    tracker.beginTurn(uuid: "turn-1")
    return tracker
  }

  /// A tracker whose send `turn-1` Claude Code has acknowledged by its replayed frame, as it does first.
  private func tracker() -> ClaudeTurnTracker {
    var tracker = sent()
    _ = run(
      &tracker,
      #"{"type":"user","message":{"role":"user","content":"hi"},"session_id":"s1","uuid":"turn-1","isReplay":true}"#
    )
    return tracker
  }

  @Test func translatesAStreamedTurnInOrder() {
    var t = sent()
    let events = run(&t, streamedTurn)
    #expect(
      events.map(\.kind) == [
        .turnStateChanged, .turnAcknowledged, .messageStarted, .messageDelta, .messageDelta,
        .messageCompleted,
        .turnFinished,
      ])
    #expect(events.allSatisfy { $0.nativeIds["threadId"] == "s1" && $0.adapterGeneration == 2 })
    #expect(events[1].nativeIds["turnId"] == "turn-1")
    #expect(events[1].payload["origin"] == nil)
    #expect(events[2].nativeIds["itemId"] == "msg_1#0")
    #expect(events[3].payload["delta"]?.stringValue == "Hel")
    #expect(events[5].nativeIds["itemId"] == "msg_1#0")
    #expect(events[5].payload["item"]?["text"]?.stringValue == "Hello")
    #expect(events[5].payload["role"]?.stringValue == "assistant")
    #expect(events[6].payload["outcome"]?.stringValue == "completed")
    #expect(events[6].nativeIds["turnId"] == "turn-1")
    #expect(t.activeTurnUuid == nil)
    #expect(t.model == "claude-x")
  }

  /// Claude Code sends each content block in its own `assistant` frame, so a frame's position is not
  /// the block's stream index. Each completion goes to the item the stream started: thinking then text
  /// stay two items, and the text is stored once, never onto the thinking item.
  @Test func completionsGoToTheItemsTheStreamStarted() {
    var t = tracker()
    let events = run(
      &t,
      """
      {"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_2","role":"assistant","content":[]}},"session_id":"s1","user_message_uuid":"turn-1"}
      {"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}},"session_id":"s1"}
      {"type":"assistant","message":{"id":"msg_2","role":"assistant","model":"claude-x","content":[{"type":"thinking","thinking":"Plan."}]},"session_id":"s1","uuid":"a1","user_message_uuid":"turn-1"}
      {"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}},"session_id":"s1"}
      {"type":"stream_event","event":{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Done."}},"session_id":"s1"}
      {"type":"assistant","message":{"id":"msg_2","role":"assistant","model":"claude-x","content":[{"type":"text","text":"Done."}]},"session_id":"s1","uuid":"a2","user_message_uuid":"turn-1"}
      {"type":"stream_event","event":{"type":"message_stop"},"session_id":"s1"}
      {"type":"result","subtype":"success","is_error":false,"duration_ms":5,"num_turns":1,"result":"Done.","session_id":"s1","user_message_uuid":"turn-1"}
      """)
    let started = events.filter { $0.kind == .messageStarted || $0.kind == .toolStarted }
    let completed = events.filter { $0.kind == .messageCompleted || $0.kind == .toolCompleted }
    #expect(started.map { $0.nativeIds["itemId"] } == ["msg_2#0", "msg_2#1"])
    #expect(completed.map { $0.nativeIds["itemId"] } == ["msg_2#0", "msg_2#1"])
    #expect(completed.map { $0.payload["type"]?.stringValue } == ["thinking", "agentMessage"])
    #expect(completed[1].payload["item"]?["text"]?.stringValue == "Done.")
    #expect(events.filter { $0.kind == .messageDelta }.map { $0.nativeIds["itemId"] } == ["msg_2#1"])
  }

  @Test func successSubtypeWithErrorFlagIsAFailedTurn() {
    var t = tracker()
    let events = run(
      &t,
      """
      {"type":"assistant","message":{"id":"m","role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"Failed to authenticate: OAuth session expired"}]},"error":"authentication_failed","is_api_error_message":true,"session_id":"s1","user_message_uuid":"turn-1"}
      {"type":"result","subtype":"success","is_error":true,"terminal_reason":"api_error","result":"Failed to authenticate: OAuth session expired","num_turns":1,"session_id":"s1","user_message_uuid":"turn-1"}
      """)
    #expect(events.map(\.kind) == [.adapterError, .messageCompleted, .turnFinished])
    #expect(events[0].payload["errorCode"]?.stringValue == "auth_required")
    #expect(events[2].payload["outcome"]?.stringValue == "failed")
    #expect(events[2].payload["errorCode"]?.stringValue == "auth_required")
    #expect(events[2].payload["error"]?["message"]?.stringValue?.contains("authenticate") == true)
  }

  @Test func interruptedTurnEndsAsCancelled() {
    var t = tracker()
    t.markInterruptRequested()
    let events = run(
      &t, #"{"type":"result","subtype":"success","is_error":false,"result":"","session_id":"s1"}"#)
    #expect(events[0].payload["outcome"]?.stringValue == "cancelled")
    var u = tracker()
    let reason = run(
      &u,
      #"{"type":"result","subtype":"success","is_error":false,"terminal_reason":"interrupted","session_id":"s1","user_message_uuid":"turn-1"}"#
    )
    #expect(reason[0].payload["outcome"]?.stringValue == "cancelled")
  }

  @Test func pairsToolUseWithItsResult() {
    var t = tracker()
    let events = run(
      &t,
      """
      {"type":"assistant","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"ls -la"}}]},"session_id":"s1"}
      {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":[{"type":"text","text":"total 0"}],"is_error":false}]},"session_id":"s1","uuid":"u2"}
      """)
    #expect(events.map(\.kind) == [.toolStarted, .toolCompleted])
    #expect(events[0].nativeIds["itemId"] == "toolu_1")
    #expect(events[0].payload["item"]?["command"]?.stringValue == "ls -la")
    #expect(events[0].payload["role"]?.stringValue == "tool")
    #expect(events[1].payload["item"]?["name"]?.stringValue == "Bash")
    #expect(events[1].payload["item"]?["status"]?.stringValue == "completed")
    #expect(events[1].payload["item"]?["output"]?.stringValue == "total 0")
    #expect(events[1].payload["type"]?.stringValue == "toolUse")
  }

  @Test func aRefusedToolUseReadsDeclinedAndAnotherErrorStillFails() {
    var t = tracker()
    t.markDeclined(toolUseId: "toolu_1")
    let events = run(
      &t,
      """
      {"type":"assistant","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"rm -rf data"}}]},"session_id":"s1"}
      {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"User declined","is_error":true}]},"session_id":"s1","uuid":"u2"}
      {"type":"assistant","message":{"id":"m3","role":"assistant","content":[{"type":"tool_use","id":"toolu_2","name":"Bash","input":{"command":"false"}}]},"session_id":"s1"}
      {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_2","content":"exit 1","is_error":true}]},"session_id":"s1","uuid":"u3"}
      """)
    #expect(events.map(\.kind) == [.toolStarted, .toolCompleted, .toolStarted, .toolCompleted])
    #expect(events[1].payload["item"]?["status"]?.stringValue == "declined")
    #expect(events[1].payload["item"]?["output"]?.stringValue == "User declined")
    #expect(events[3].payload["item"]?["status"]?.stringValue == "failed")
  }

  @Test func aToolUseClaudeCodeRefusedItselfReadsDeclinedWhicheverFrameComesFirst() {
    var t = tracker()
    // The notice, then the result.
    let before = run(
      &t,
      """
      {"type":"assistant","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"rm -rf data"}}]},"session_id":"s1"}
      {"type":"system","subtype":"permission_denied","tool_name":"Bash","tool_use_id":"toolu_1","message":"Permission to use Bash has been denied.","uuid":"p1","session_id":"s1"}
      {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"Permission to use Bash has been denied.","is_error":true}]},"session_id":"s1","uuid":"u2"}
      """)
    #expect(before.map(\.kind) == [.toolStarted, .toolCompleted])
    #expect(before[1].payload["item"]?["status"]?.stringValue == "declined")
    // The result, then the notice: the step is closed again, with what it was closed with.
    let after = run(
      &t,
      """
      {"type":"assistant","message":{"id":"m3","role":"assistant","content":[{"type":"tool_use","id":"toolu_2","name":"Bash","input":{"command":"curl example.com"}}]},"session_id":"s1"}
      {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_2","content":"Denied by rule","is_error":true}]},"session_id":"s1","uuid":"u3"}
      {"type":"system","subtype":"permission_denied","tool_name":"Bash","tool_use_id":"toolu_2","message":"Denied by rule","uuid":"p2","session_id":"s1"}
      """)
    #expect(after.map(\.kind) == [.toolStarted, .toolCompleted, .toolCompleted])
    #expect(after[1].payload["item"]?["status"]?.stringValue == "failed")
    #expect(after[2].nativeIds["itemId"] == "toolu_2")
    #expect(after[2].payload["item"]?["status"]?.stringValue == "declined")
    #expect(after[2].payload["item"]?["command"]?.stringValue == "curl example.com")
    #expect(after[2].payload["item"]?["output"]?.stringValue == "Denied by rule")
  }

  @Test func theResultsDenialsCloseARefusedToolUseAsDeclinedAndLeaveAFailureAlone() {
    var t = tracker()
    let events = run(
      &t,
      """
      {"type":"assistant","message":{"id":"m2","role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Write","input":{"file_path":"/etc/hosts"}}]},"session_id":"s1"}
      {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"denied","is_error":true}]},"session_id":"s1","uuid":"u2"}
      {"type":"assistant","message":{"id":"m3","role":"assistant","content":[{"type":"tool_use","id":"toolu_2","name":"Bash","input":{"command":"false"}}]},"session_id":"s1"}
      {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_2","content":"exit 1","is_error":true}]},"session_id":"s1","uuid":"u3"}
      {"type":"result","subtype":"success","is_error":false,"session_id":"s1","user_message_uuid":"turn-1","permission_denials":[{"tool_name":"Write","tool_use_id":"toolu_1","tool_input":{}},{"tool_name":"Read","tool_use_id":"toolu_gone","tool_input":{}}]}
      """)
    #expect(
      events.map(\.kind) == [
        .toolStarted, .toolCompleted, .toolStarted, .toolCompleted, .toolCompleted, .turnFinished,
      ])
    #expect(events[4].nativeIds["itemId"] == "toolu_1")
    #expect(events[4].payload["item"]?["status"]?.stringValue == "declined")
    #expect(events[4].payload["item"]?["path"]?.stringValue == "/etc/hosts")
    #expect(events[3].payload["item"]?["status"]?.stringValue == "failed")
    // The failure is not carried into the next turn, where a late notice could reach it.
    let late = run(
      &t,
      """
      {"type":"system","subtype":"permission_denied","tool_name":"Bash","tool_use_id":"toolu_2","message":"x","uuid":"p9","session_id":"s1"}
      """)
    #expect(late.isEmpty)
  }

  @Test func aRefusalThatWasNeverSentLeavesTheResultItsOwn() {
    var t = tracker()
    t.markDeclined(toolUseId: "toolu_1")
    t.unmarkDeclined(toolUseId: "toolu_1")
    let events = run(
      &t,
      """
      {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"boom","is_error":true}]},"session_id":"s1","uuid":"u2"}
      """)
    #expect(events[0].payload["item"]?["status"]?.stringValue == "failed")
  }

  @Test func permissionRequestsOpenRuntimeRequestsWithSafePayloads() {
    var t = tracker()
    let events = run(
      &t,
      """
      {"type":"control_request","request_id":"abc","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"rm -rf build","description":"Clean"},"tool_use_id":"toolu_9","permission_suggestions":[{"type":"addRules"}],"decision_reason":null}}
      {"type":"control_request","request_id":"q","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"Which color?","header":"Color","options":[{"label":"red","description":"warm"}],"multiSelect":false}]},"tool_use_id":"toolu_10"}}
      {"type":"control_request","request_id":"e","request":{"subtype":"elicitation","message":"Enter a token"}}
      {"type":"control_cancel_request","request_id":"q"}
      """)
    #expect(
      events.map(\.kind) == [
        .runtimeRequestOpened, .runtimeRequestOpened, .runtimeRequestOpened, .runtimeRequestResolved,
      ])
    #expect(events[0].payload["kind"]?.stringValue == "tool_permission")
    #expect(events[0].payload["answerable"]?.boolValue == true)
    #expect(events[0].nativeIds["requestId"] == "abc")
    #expect(events[0].payload["request"]?["command"]?.stringValue == "rm -rf build")
    #expect(events[0].payload["request"]?["reason"]?.stringValue == "Clean")
    #expect(events[0].payload["request"]?["permission_suggestions"] == nil)
    #expect(events[1].payload["kind"]?.stringValue == "user_question")
    #expect(events[1].payload["request"]?["questions"]?.arrayValue?.first?["id"]?.stringValue == "q0")
    #expect(events[2].payload["kind"]?.stringValue == "elicitation")
    #expect(events[2].payload["answerable"]?.boolValue == false)
    #expect(events[3].nativeIds["requestId"] == "q")
  }

  /// The suggestions are 2.1.282's, recorded live: an allow rule, a directory and a mode change.
  @Test func aSuggestedAllowRuleOffersTheSession() {
    var t = tracker()
    let events = run(
      &t,
      """
      {"type":"control_request","request_id":"a","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"touch one.txt"},"tool_use_id":"toolu_1","permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"touch one.txt"}],"behavior":"allow","destination":"localSettings"},{"type":"addDirectories","directories":["/tmp/w"],"destination":"session"},{"type":"setMode","mode":"acceptEdits","destination":"session"}]}}
      {"type":"control_request","request_id":"b","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"touch two.txt"},"tool_use_id":"toolu_2","permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"touch two.txt"}],"behavior":"deny","destination":"session"},{"type":"addRules","rules":[],"behavior":"allow","destination":"session"},{"type":"setMode","mode":"acceptEdits","destination":"session"}]}}
      {"type":"control_request","request_id":"c","request":{"subtype":"can_use_tool","tool_name":"WebSearch","input":{},"tool_use_id":"toolu_3","permission_suggestions":[{"type":"addRules","rules":[{"toolName":"WebSearch"}],"behavior":"allow","destination":"localSettings"}]}}
      """)
    #expect(AllowScope(requestPayload: events[0].payload) == .session)
    #expect(events[0].payload["request"]?["allowRule"]?.stringValue == "Bash(touch one.txt)")
    #expect(events[0].payload["request"]?["permission_suggestions"] == nil)
    #expect(AllowScope(requestPayload: events[1].payload) == nil)
    #expect(events[1].payload["request"]?["allowRule"] == nil)
    #expect(events[2].payload["request"]?["allowRule"]?.stringValue == "WebSearch")
  }

  @Test func sessionRulesKeepOnlyAllowRulesAndNameTheSession() {
    let request: JSONValue = [
      "permission_suggestions": [
        [
          "type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "touch one.txt"]],
          "behavior": "allow", "destination": "localSettings",
        ],
        ["type": "setMode", "mode": "acceptEdits", "destination": "session"],
        ["type": "setMode", "mode": "bypassPermissions", "destination": "session"],
        ["type": "addDirectories", "directories": ["/"], "destination": "session"],
      ]
    ]
    #expect(
      ClaudeTurnTracker.sessionRules(request: request) == [
        [
          "type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "touch one.txt"]],
          "behavior": "allow", "destination": "session",
        ]
      ])
    #expect(ClaudeTurnTracker.sessionRules(request: [:]).isEmpty)
  }

  @Test func aSuggestedBypassIsNeverASessionRule() {
    let request: JSONValue = [
      "permission_suggestions": [
        ["type": "setMode", "mode": "bypassPermissions", "destination": "session"],
        ["type": "addDirectories", "directories": ["/"], "destination": "session"],
      ]
    ]
    #expect(ClaudeTurnTracker.sessionRules(request: request).isEmpty)
  }

  @Test func sessionStateAndApiKeyConflictTranslate() {
    var t = tracker()
    let waiting = run(
      &t, #"{"type":"system","subtype":"session_state_changed","state":"requires_action","session_id":"s1"}"#)
    #expect(waiting[0].kind == .turnStateChanged)
    #expect(waiting[0].payload["status"]?.stringValue == "waiting_for_user")
    let conflict = run(
      &t,
      #"{"type":"system","subtype":"init","session_id":"s1","model":"m","apiKeySource":"ANTHROPIC_API_KEY","tools":[],"capabilities":[]}"#
    )
    #expect(conflict.map(\.kind) == [.turnStateChanged, .adapterError])
    #expect(conflict[1].payload["errorCode"]?.stringValue == "auth_mode_conflict")
    #expect(run(&t, #"{"type":"command_lifecycle","state":"queued"}"#).isEmpty)
    #expect(run(&t, #"{"type":"keep_alive"}"#).isEmpty)
  }

  @Test func processExitEndsTheActiveTurnAsFailedAndScopesTheDisconnect() {
    var t = tracker()
    let events = t.processExited(status: "signaled(9)")
    #expect(events.map(\.kind) == [.turnFinished, .connectionChanged])
    #expect(events[0].payload["outcome"]?.stringValue == "failed")
    #expect(events[0].nativeIds["turnId"] == "turn-1")
    #expect(events[1].nativeIds["threadId"] == "s1")
    #expect(events[1].payload["transport"]?.stringValue == "disconnected")
    var idle = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 1)
    #expect(idle.processExited(status: "exited(0)").map(\.kind) == [.connectionChanged])
  }

  /// The process was one thread's, so its end says nothing of the connection: not that it is ready, nor
  /// that nobody knows who is signed in.
  @Test func aProcessExitSaysNothingOfTheConnection() throws {
    var t = tracker()
    let exit = try #require(t.processExited(status: "exited(0)").last)
    #expect(exit.kind == .connectionChanged)
    #expect(exit.payload["status"] == nil)
    #expect(exit.payload["authStatus"] == nil)
    #expect(exit.payload["message"]?.stringValue == "claude exited (exited(0)) for thread s1.")
  }

  @Test func snapshotItemsComeFromTheTranscript() {
    let lines = [
      #"{"type":"user","uuid":"u1","message":{"role":"user","content":"hello"}}"#,
      #"{"type":"assistant","uuid":"a1","message":{"role":"assistant","content":[{"type":"text","text":"hi"},{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"ls"}}]}}"#,
      #"{"type":"user","uuid":"u2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"total 0","is_error":false}]}}"#,
      #"{"type":"summary","summary":"ignored"}"#,
    ]
    let items = ClaudeTurnTracker.snapshotItems(transcriptLines: lines)
    #expect(items.map(\.type) == ["userMessage", "agentMessage", "toolUse"])
    #expect(items.map(\.role) == ["user", "assistant", "tool"])
    #expect(items[2].payload["status"]?.stringValue == "completed")
    #expect(items[2].payload["output"]?.stringValue == "total 0")
  }

  /// A history load replaces a row's payload, so an agent's row keeps its flag and title there too.
  @Test func snapshotAgentItemsCarryTheFlagAndTitle() {
    let items = ClaudeTurnTracker.snapshotItems(transcriptLines: [
      #"{"type":"user","uuid":"u1","message":{"role":"user","content":"go"}}"#,
      #"{"type":"assistant","uuid":"a1","message":{"id":"msg_1","role":"assistant","content":[{"type":"tool_use","id":"toolu_a","name":"Agent","input":{"description":"Count lines","prompt":"Count"}}]}}"#,
      #"{"type":"assistant","uuid":"a2","message":{"id":"msg_2","role":"assistant","content":[{"type":"tool_use","id":"toolu_t","name":"Task","input":{"prompt":"First line\nSecond"}}]}}"#,
      #"{"type":"assistant","uuid":"a3","message":{"id":"msg_3","role":"assistant","content":[{"type":"tool_use","id":"toolu_b","name":"Bash","input":{"command":"ls"}}]}}"#,
    ])
    let tools = items.filter { $0.type == "toolUse" }
    #expect(tools.map(\.nativeItemId) == ["toolu_a", "toolu_t", "toolu_b"])
    #expect(tools[0].payload["agent"]?.boolValue == true)
    #expect(tools[0].payload["title"]?.stringValue == "Count lines")
    #expect(tools[1].payload["agent"]?.boolValue == true)
    #expect(tools[1].payload["title"]?.stringValue == "First line")
    #expect(tools[2].payload["agent"] == nil)
    #expect(tools[2].payload["title"] == nil)
  }

  /// D-238: the transcript writes a message one block a line, and each block gets the id the stream
  /// gave it, so a reconcile finds the live rows. Thinking blocks are items here as they are live.
  @Test func transcriptBlocksAreNamedAsTheStreamNamesThem() {
    var t = tracker()
    let live = run(
      &t,
      """
      {"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_2","role":"assistant","content":[]}},"session_id":"s1","user_message_uuid":"turn-1"}
      {"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}},"session_id":"s1"}
      {"type":"assistant","message":{"id":"msg_2","role":"assistant","model":"claude-x","content":[{"type":"thinking","thinking":"Plan."}]},"session_id":"s1","uuid":"a1","user_message_uuid":"turn-1"}
      {"type":"stream_event","event":{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}},"session_id":"s1"}
      {"type":"assistant","message":{"id":"msg_2","role":"assistant","model":"claude-x","content":[{"type":"text","text":"Looking."}]},"session_id":"s1","uuid":"a2","user_message_uuid":"turn-1"}
      {"type":"stream_event","event":{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_1","name":"Bash","input":{}}},"session_id":"s1"}
      {"type":"assistant","message":{"id":"msg_2","role":"assistant","model":"claude-x","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"ls"}}]},"session_id":"s1","uuid":"a3","user_message_uuid":"turn-1"}
      {"type":"stream_event","event":{"type":"message_stop"},"session_id":"s1"}
      """)
    let liveIds = live.filter { $0.kind == .messageCompleted || $0.kind == .toolCompleted }
      .compactMap { $0.nativeIds["itemId"] }
    #expect(liveIds == ["msg_2#0", "msg_2#1"])

    let items = ClaudeTurnTracker.snapshotItems(transcriptLines: [
      #"{"type":"user","uuid":"u1","message":{"role":"user","content":[{"type":"text","text":"hi"}]}}"#,
      #"{"type":"assistant","uuid":"a1","message":{"id":"msg_2","role":"assistant","content":[{"type":"thinking","thinking":"Plan."}]}}"#,
      #"{"type":"assistant","uuid":"a2","message":{"id":"msg_2","role":"assistant","content":[{"type":"text","text":"Looking."}]}}"#,
      #"{"type":"assistant","uuid":"a3","message":{"id":"msg_2","role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"ls"}}]}}"#,
      #"{"type":"assistant","uuid":"a4","message":{"id":"msg_3","role":"assistant","content":[{"type":"text","text":"Done."}]}}"#,
      #"{"type":"assistant","uuid":"a5","message":{"role":"assistant","content":[{"type":"text","text":"No id."}]}}"#,
    ])
    #expect(items.map(\.nativeItemId) == ["u1#0", "msg_2#0", "msg_2#1", "toolu_1", "msg_3#0", "a5#0"])
    #expect(
      items.map(\.type) == [
        "userMessage", "thinking", "agentMessage", "toolUse", "agentMessage", "agentMessage",
      ])
    #expect(items[1].payload["text"]?.stringValue == "Plan.")
  }
}
