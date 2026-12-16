import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

struct ClaudeSessionPreviewTests {
  @Test func duplicateDuringVerification() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let projects = root.appendingPathComponent("projects")
    let original = projects.appendingPathComponent("one")
    let duplicate = projects.appendingPathComponent("two")
    try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: duplicate, withIntermediateDirectories: true)
    let ref = NativeSessionRef(
      nativeSessionId: "chat", nativeScope: "a",
      importDirectory: URL(fileURLWithPath: "/tmp").standardizedFileURL.resolvingSymlinksInPath().path)
    let bytes = Data(
      (#"{"type":"user","sessionId":"chat","cwd":"/tmp","uuid":"1","message":{"role":"user","content":"request"}}"#
        + "\n").utf8)
    try bytes.write(to: original.appendingPathComponent("chat.jsonl"))
    #expect(throws: WorkspaceError.self) {
      try ClaudeSessionDiscovery.workingDirectory(bytes, id: "another", verifyingSelection: true)
    }
    await #expect(throws: WorkspaceError.self) {
      try await ClaudeSessionDiscovery.previewFile(
        projects: projects.path, ref: ref, deadline: .now + .seconds(3)
      ) {
        try bytes.write(to: duplicate.appendingPathComponent("chat.jsonl"))
      }
    }
  }
  @Test func ancestry() throws {
    let ref = NativeSessionRef(
      nativeSessionId: "chat", nativeScope: "a",
      importDirectory: URL(fileURLWithPath: "/tmp").standardizedFileURL.resolvingSymlinksInPath().path)
    let user =
      #"{"type":"user","sessionId":"chat","cwd":"/tmp","uuid":"1","message":{"role":"user","content":"request"}}"#
    let hidden = #"{"type":"attachment","uuid":"2","parentUuid":"1","attachment":{"text":"secret"}}"#
    let answer =
      #"{"type":"assistant","uuid":"3","parentUuid":"2","sessionId":"chat","cwd":"/tmp","message":{"role":"assistant","content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"answer"}]}}"#
    let tool =
      #"{"type":"user","uuid":"4","parentUuid":"3","sessionId":"chat","cwd":"/tmp","message":{"role":"user","content":[{"type":"tool_result","content":"secret"}]}}"#
    func read(_ lines: [String]) throws -> ThreadPreview.Result {
      try ClaudeSessionPreview.extract(Data((lines.joined(separator: "\n") + "\n").utf8), ref: ref)
    }
    #expect(try read([user, hidden, answer]) == PreviewText.pair("request", "answer"))
    #expect(try read([user, hidden, answer, tool]) == PreviewText.pair("request", nil))
    for extra in [
      #""isApiErrorMessage":true"#, #""is_api_error_message":true"#,
      #""origin":{"kind":"task-notification"}"#,
    ] {
      let synthetic = answer.replacingOccurrences(of: #""uuid":"3""#, with: extra + #","uuid":"3""#)
      #expect(try read([user, hidden, synthetic]) == .unavailable)
    }
    let local = answer.replacingOccurrences(
      of: #""role":"assistant""#, with: #""role":"assistant","model":"<synthetic>""#)
    #expect(try read([user, hidden, local]) == .unavailable)
    let mixed = answer.replacingOccurrences(of: #""type":"thinking""#, with: #""type":"tool_use""#)
    #expect(try read([user, hidden, mixed]) == PreviewText.pair("request", nil))
    let sibling = answer.replacingOccurrences(of: #""uuid":"3""#, with: #""uuid":"5""#)
    #expect(try read([user, hidden, answer, sibling]) == .unavailable)
    for extra in [#""isSidechain":"true""#, #""isMeta":1"#, #""origin":{"kind":"automatic"}"#] {
      let automated = user.replacingOccurrences(of: #""uuid":"1""#, with: extra + #","uuid":"1""#)
      #expect(try read([automated]) == .unavailable)
    }
    let wrongRole = user.replacingOccurrences(of: #""role":"user""#, with: #""role":"assistant""#)
    #expect(try read([wrongRole]) == .unavailable)
    #expect(try read([user, answer]) == .unavailable)
    #expect(try read([user, hidden, answer, answer]) == .unavailable)
    #expect(try read([user, "invalid", answer]) == .unavailable)
    #expect(try read([user]) == PreviewText.pair("request", nil))
    #expect(throws: WorkspaceError.self) { try read([user.replacingOccurrences(of: "chat", with: "other")]) }
  }
}
