import ClaudeAdapter
import Foundation
import Testing
import WorkspaceProtocol

/// A sub-agent's steps from history. Claude Code 2.1.282 keeps none of them in the session's own
/// transcript: each agent has `<session>/subagents/agent-<id>.jsonl` (lines shaped as the main
/// transcript's, `isSidechain` true, the agent's prompt as the first user line) and
/// `agent-<id>.meta.json`, whose `toolUseId` names the call that started it (2026-11-19 recordings).
@Suite struct ClaudeSubAgentHistoryTests {
  private let main = [
    #"{"type":"user","uuid":"u1","message":{"role":"user","content":"count the files"}}"#,
    #"{"type":"assistant","uuid":"a1","message":{"id":"msg_1","role":"assistant","content":[{"type":"tool_use","id":"toolu_agent","name":"Agent","input":{"description":"Count files","prompt":"Count the files"}}]}}"#,
    #"{"type":"user","uuid":"u2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_agent","content":"There are 3 files."}]}}"#,
    #"{"type":"assistant","uuid":"a2","message":{"id":"msg_2","role":"assistant","content":[{"type":"text","text":"Three files."}]}}"#,
  ]

  private let agent = [
    #"{"type":"user","uuid":"s1","isSidechain":true,"message":{"role":"user","content":"Count the files"}}"#,
    #"{"type":"attachment","uuid":"s2","isSidechain":true}"#,
    #"{"type":"assistant","uuid":"s3","isSidechain":true,"message":{"id":"msg_s1","role":"assistant","content":[{"type":"thinking","thinking":"ls will do"}]}}"#,
    #"{"type":"assistant","uuid":"s4","isSidechain":true,"message":{"id":"msg_s1","role":"assistant","content":[{"type":"tool_use","id":"toolu_ls","name":"Bash","input":{"command":"ls"}}]}}"#,
    #"{"type":"user","uuid":"s5","isSidechain":true,"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_ls","content":"a\nb\nc"}]}}"#,
    #"{"type":"assistant","uuid":"s6","isSidechain":true,"message":{"id":"msg_s1","role":"assistant","content":[{"type":"tool_use","id":"toolu_todo","name":"TodoWrite","input":{"todos":[{"content":"count","status":"completed"}]}}]}}"#,
    #"{"type":"assistant","uuid":"s7","isSidechain":true,"message":{"id":"msg_s2","role":"assistant","content":[{"type":"text","text":"There are 3 files."}]}}"#,
  ]

  @Test func anAgentsStepsStandUnderItsCallInOrder() {
    let items = ClaudeTurnTracker.snapshotItems(
      transcriptLines: main, agents: [ClaudeAgentTranscript(toolUseId: "toolu_agent", lines: agent)])
    #expect(
      items.map(\.nativeItemId) == ["u1", "toolu_agent", "msg_s1#0", "toolu_ls", "msg_s2#0", "msg_2#0"])
    let children = items.filter { $0.payload["parentNativeItemId"]?.stringValue == "toolu_agent" }
    #expect(children.map(\.type) == ["thinking", "toolUse", "agentMessage"])
    #expect(children[1].payload["status"]?.stringValue == "completed")
    #expect(children[1].payload["output"]?.stringValue == "a\nb\nc")
    // The call and the main reply name no parent.
    #expect(items[1].payload["parentNativeItemId"] == nil)
    #expect(items[5].payload["parentNativeItemId"] == nil)
  }

  /// The prompt is the call's input, not a message of the owner's; an agent's task tools are its own
  /// and never become the thread's list (the live tracker drops them too).
  @Test func anAgentsPromptAndTaskToolsMakeNoRow() {
    let items = ClaudeTurnTracker.snapshotItems(
      transcriptLines: main, agents: [ClaudeAgentTranscript(toolUseId: "toolu_agent", lines: agent)])
    #expect(items.filter { $0.type == "userMessage" }.map(\.nativeItemId) == ["u1"])
    #expect(!items.contains { $0.type == "taskList" || $0.nativeItemId == "toolu_todo" })
  }

  /// An agent started by an agent: its call is in the first agent's file, and its steps name that call.
  @Test func aNestedAgentsStepsStandUnderItsOwnCall() {
    let outer = [
      #"{"type":"user","uuid":"o1","isSidechain":true,"message":{"role":"user","content":"Look around"}}"#,
      #"{"type":"assistant","uuid":"o2","isSidechain":true,"message":{"id":"msg_o","role":"assistant","content":[{"type":"tool_use","id":"toolu_inner","name":"Agent","input":{"description":"Look deeper","prompt":"Deeper"}}]}}"#,
    ]
    let inner = [
      #"{"type":"user","uuid":"i1","isSidechain":true,"message":{"role":"user","content":"Deeper"}}"#,
      #"{"type":"assistant","uuid":"i2","isSidechain":true,"message":{"id":"msg_i","role":"assistant","content":[{"type":"text","text":"Found it."}]}}"#,
    ]
    // The order the files are read in does not matter.
    let items = ClaudeTurnTracker.snapshotItems(
      transcriptLines: main,
      agents: [
        ClaudeAgentTranscript(toolUseId: "toolu_inner", lines: inner),
        ClaudeAgentTranscript(toolUseId: "toolu_agent", lines: outer),
      ])
    #expect(items.map(\.nativeItemId) == ["u1", "toolu_agent", "toolu_inner", "msg_i#0", "msg_2#0"])
    #expect(items[2].payload["parentNativeItemId"]?.stringValue == "toolu_agent")
    #expect(items[2].payload["agent"]?.boolValue == true)
    #expect(items[3].payload["parentNativeItemId"]?.stringValue == "toolu_inner")
  }

  /// An agent whose call is not in the history (a cut transcript, a stray file) adds nothing.
  @Test func anAgentWithNoCallInTheHistoryAddsNothing() {
    let items = ClaudeTurnTracker.snapshotItems(
      transcriptLines: main, agents: [ClaudeAgentTranscript(toolUseId: "toolu_gone", lines: agent)])
    #expect(items.map(\.nativeItemId) == ["u1", "toolu_agent", "msg_2#0"])
  }

  @Test func historyAcrossChunksValidatesThroughTheLastRecord() async throws {
    let rig = try Rig()
    let session = "33333333-3333-4333-8333-333333333333"
    let project = rig.projects + "/-scratch-project"
    try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
    let file = URL(fileURLWithPath: project + "/\(session).jsonl")
    let cwd = URL(fileURLWithPath: rig.workDir).standardizedFileURL.resolvingSymlinksInPath().path
    let ref = NativeSessionRef(
      nativeSessionId: session, nativeScope: "owner@example.com", importDirectory: cwd)
    let ordinary = NativeSessionRef(nativeSessionId: session, nativeScope: "owner@example.com")
    let bound = main.map { #"{"cwd":"\#(cwd)","sessionId":"\#(session)","# + $0.dropFirst() }
    let prefix = #"{"type":"attachment","data":""#
    let padding = String(repeating: "x", count: 65535 - prefix.utf8.count)
    let metadata = prefix + padding + "🦋\"}\r\n"
    let text = metadata + bound.joined(separator: "\r\n")
    let expected = ClaudeTurnTracker.snapshotItems(transcriptLines: bound)
    try Data(text.utf8).write(to: file)
    #expect(try await rig.adapter.loadSession(ordinary).items == expected)
    #expect(try await rig.adapter.loadSession(ref).items == expected)
    for tail in ["{broken", bound[0]] {
      try Data((text + "\n" + tail).utf8).write(to: file)
      let error = await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.loadSession(ref) }
      #expect(error?.code == .protocolInvalid)
      if tail == "{broken" { #expect(try await rig.adapter.loadSession(ordinary).items == expected) }
    }
    try (Data((text + "\n").utf8) + Data([0xff])).write(to: file)
    let unreadable = await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.loadSession(ref) }
    #expect(unreadable?.code == .endpointUnavailable)
    await rig.adapter.dispose()
  }

  /// `loadSession` reads `<session>/subagents/` beside the transcript: each `.meta.json` names its
  /// call; a transcript with no meta file, or a meta file with no `toolUseId`, is left out.
  @Test func loadSessionReadsTheSubagentFolder() async throws {
    let rig = try Rig()
    let session = "33333333-3333-4333-8333-333333333333"
    let project = rig.projects + "/-scratch-project"
    let subagents = project + "/\(session)/subagents"
    try FileManager.default.createDirectory(atPath: subagents, withIntermediateDirectories: true)
    try (main.joined(separator: "\n") + "\n").write(
      toFile: project + "/\(session).jsonl", atomically: true, encoding: .utf8)
    try agent.joined(separator: "\n").write(
      toFile: subagents + "/agent-a1.jsonl", atomically: true, encoding: .utf8)
    try #"{"agentType":"general-purpose","toolUseId":"toolu_agent","spawnDepth":1}"#.write(
      toFile: subagents + "/agent-a1.meta.json", atomically: true, encoding: .utf8)
    // No meta: an older Claude Code's file, which names no call.
    try agent.joined(separator: "\n").write(
      toFile: subagents + "/agent-a2.jsonl", atomically: true, encoding: .utf8)
    // A meta with no call.
    try agent.joined(separator: "\n").write(
      toFile: subagents + "/agent-a3.jsonl", atomically: true, encoding: .utf8)
    try #"{"agentType":"general-purpose"}"#.write(
      toFile: subagents + "/agent-a3.meta.json", atomically: true, encoding: .utf8)

    let snapshot = try await rig.adapter.loadSession(
      NativeSessionRef(nativeSessionId: session, nativeScope: "owner@example.com"))
    #expect(
      snapshot.items.map(\.nativeItemId)
        == ["u1", "toolu_agent", "msg_s1#0", "toolu_ls", "msg_s2#0", "msg_2#0"])
    // The imported version validates the main transcript and every linked agent. Standalone
    // files from older Claude versions remain unrelated, and so contribute no steps.
    let cwd = URL(fileURLWithPath: rig.workDir).standardizedFileURL.resolvingSymlinksInPath().path
    let ref = NativeSessionRef(
      nativeSessionId: session, nativeScope: "owner@example.com", importDirectory: cwd)
    let bound = main.map { #"{"cwd":"\#(cwd)","sessionId":"\#(session)","# + $0.dropFirst() }
    let transcript = bound.joined(separator: "\n")
    try transcript.write(
      toFile: project + "/\(session).jsonl", atomically: true, encoding: .utf8)
    let imported = try await rig.adapter.loadSession(ref)
    #expect(imported.items == snapshot.items)
    for malformed in ["42", #"[{"type":"text","text":42}]"#] {
      let broken = transcript.replacingOccurrences(of: #""There are 3 files.""#, with: malformed)
      try broken.write(toFile: project + "/\(session).jsonl", atomically: true, encoding: .utf8)
      await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.loadSession(ref) }
    }
    try transcript.write(toFile: project + "/\(session).jsonl", atomically: true, encoding: .utf8)
    // A second file for the same call must be checked even though only the first contributes.
    try #"{"toolUseId":"toolu_agent"}"#.write(
      toFile: subagents + "/agent-a4.meta.json", atomically: true, encoding: .utf8)
    try "{broken".write(toFile: subagents + "/agent-a4.jsonl", atomically: true, encoding: .utf8)
    let duplicate = await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.loadSession(ref) }
    #expect(duplicate?.code == .protocolInvalid)
    try FileManager.default.removeItem(atPath: subagents + "/agent-a4.meta.json")
    try "{broken".write(toFile: subagents + "/agent-a1.jsonl", atomically: true, encoding: .utf8)
    await #expect(throws: WorkspaceError.self) { _ = try await rig.adapter.loadSession(ref) }
    await rig.adapter.dispose()
  }
}
