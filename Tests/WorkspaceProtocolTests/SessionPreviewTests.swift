import Foundation
import Testing

@testable import WorkspaceProtocol

struct SessionPreviewTests {
  @Test func replayRequiresTheSameFolderBytes() {
    let original = ThreadImport.Params(
      connectionId: "c", nativeSessionId: "n", workingDirectory: "/Work/caf\u{e9}")
    var other = original
    other.workingDirectory = "/Work/cafe\u{301}"
    #expect(other != original)
  }

  @Test func wire() throws {
    #expect(!Method.threadPreview.isMutation)
    let result = ThreadPreview.Result.available(
      user: .init(text: "question", truncated: false), assistant: nil)
    let bytes = try JSONCoding.encoder.encode(result)
    #expect(try JSONCoding.decoder.decode(ThreadPreview.Result.self, from: bytes) == result)
    for json in [
      #"{"status":"available"}"#, #"{"status":"unavailable","assistant":"secret"}"#,
      #"{"status":"available","user":{"text":"","truncated":false}}"#,
    ] {
      #expect(throws: (any Error).self) {
        try JSONCoding.decoder.decode(ThreadPreview.Result.self, from: Data(json.utf8))
      }
    }
    #expect(!String(describing: result).contains("question"))
  }
  @Test func excerpts() throws {
    let clipped = PreviewText.pair(String(repeating: "x", count: 239) + " words", nil)
    #expect(
      try JSONCoding.decoder.decode(ThreadPreview.Result.self, from: JSONCoding.encoder.encode(clipped))
        == clipped)
    let family = "👩‍👩‍👦"
    let pair = PreviewText.pair(" hello \n world ", String(repeating: family, count: 240))
    guard case .available(let user, let reply) = pair else { Issue.record("Expected excerpts"); return }
    #expect(user.text == "hello world")
    let answer = try #require(reply)
    #expect(
      answer.truncated && answer.text.utf8.count <= 1024 && answer.text.allSatisfy { $0 == Character(family) }
    )
    for value in [
      "  ", "run --password fictional", #"{"type":"tool"}"#, "Bearer fake-token-secret", "API_KEY=fictional",
      "-----BEGIN PRIVATE KEY-----", "\u{200D} {\"tool\":\"data\"}", "\u{200D}[1,2]", "\u{200D}",
      "sk-proj-" + String(repeating: "a", count: 50),
    ] {
      #expect(PreviewText.pair("test", value) == .unavailable)
      #expect(PreviewText.safeTitle(value) == nil)
    }
    #expect(PreviewText.pair("test", String(repeating: "a", count: 500) + " password: mock") == .unavailable)
  }
}
