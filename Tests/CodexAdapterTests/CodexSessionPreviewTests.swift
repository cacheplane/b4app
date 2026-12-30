import Foundation
import Testing
import WorkspaceProtocol

@testable import CodexAdapter

struct CodexSessionPreviewTests {
  @Test func theLimitIsThreeSecondsUnlessTheEnvironmentSetsOne() {
    #expect(CodexAdapter.previewTimeout(in: [:]) == .seconds(3))
    #expect(CodexAdapter.previewTimeout(in: ["B4APP_CODEX_PREVIEW_TIMEOUT": "20"]) == .seconds(20))
    #expect(CodexAdapter.previewTimeout(in: ["B4APP_CODEX_PREVIEW_TIMEOUT": "0"]) == .seconds(3))
  }
  @Test func noResume() async throws {
    let log = NSTemporaryDirectory() + UUID().uuidString
    defer { try? FileManager.default.removeItem(atPath: log) }
    var env = ProcessInfo.processInfo.environment
    env["FAKE_CODEX_PARAMS"] = log
    let reader = CodexAdapter(
      connectionId: "c", executablePath: fakeCodexPath(), environment: env, clientVersion: "test")
    let ref = NativeSessionRef(
      nativeSessionId: "external_1", nativeScope: "owner@example.com",
      importDirectory: URL(fileURLWithPath: "/tmp").standardizedFileURL.resolvingSymlinksInPath().path)
    let preview = try await reader.previewSession(ref)
    await reader.dispose()
    #expect(preview == PreviewText.pair("earlier question", "earlier answer"))
    let requests = try String(contentsOfFile: log, encoding: .utf8)
    #expect(!requests.contains("thread/resume") && !requests.contains("turn/start"))
  }
  @Test func rejectBadTrailer() async throws {
    var env = ProcessInfo.processInfo.environment
    env["FAKE_CODEX_BAD_TRAILER"] = "1"
    let reader = CodexAdapter(
      connectionId: "c", executablePath: fakeCodexPath(), environment: env, clientVersion: "test")
    let ref = NativeSessionRef(
      nativeSessionId: "external_1", nativeScope: "owner@example.com",
      importDirectory: URL(fileURLWithPath: "/tmp").standardizedFileURL.resolvingSymlinksInPath().path)
    await #expect(throws: WorkspaceError.self) { try await reader.previewSession(ref) }
    await reader.dispose()
  }
  @Test func lastOnly() {
    let prompt: JSONValue = [
      "id": "u", "type": "userMessage", "content": [["type": "text", "text": "hello"]],
    ]
    let final: JSONValue = ["id": "a", "type": "agentMessage", "phase": "final_answer", "text": "world"]
    let commentary: JSONValue = ["id": "c", "type": "agentMessage", "phase": "commentary", "text": "private"]
    func result(_ items: [JSONValue]) -> ThreadPreview.Result {
      CodexSessionPreview.extract(["data": [["id": "t", "status": "completed", "items": .array(items)]]])
    }
    #expect(result([prompt, commentary, final]) == PreviewText.pair("hello", "world"))
    #expect(result([prompt, commentary]) == PreviewText.pair("hello", nil))
    #expect(result([final]) == .unavailable)
    #expect(result([prompt, final, prompt]) == .unavailable)
  }
}
