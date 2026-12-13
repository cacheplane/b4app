import CodeHighlight
import Testing

struct CodeLanguageTests {
  @Test func theFenceWordPicksTheLanguage() {
    #expect(CodeLanguage(fenceInfo: "bash") == .shell)
    #expect(CodeLanguage(fenceInfo: "ZSH") == .shell)
    #expect(CodeLanguage(fenceInfo: "console") == .shell)
    #expect(CodeLanguage(fenceInfo: "tsx") == .typescript)
    #expect(CodeLanguage(fenceInfo: "mjs") == .typescript)
    #expect(CodeLanguage(fenceInfo: "yml") == .yaml)
    #expect(CodeLanguage(fenceInfo: "rs") == .rust)
    #expect(CodeLanguage(fenceInfo: "jsonc") == .json)
    #expect(CodeLanguage(fenceInfo: "py") == .python)
    #expect(CodeLanguage(fenceInfo: "swift title=Package.swift") == .swift)
  }

  @Test func anUnknownOrMissingWordIsPlain() {
    #expect(CodeLanguage(fenceInfo: "haskell") == nil)
    #expect(CodeLanguage(fenceInfo: "") == nil)
    #expect(CodeLanguage(fenceInfo: nil) == nil)
    #expect(CodeLanguage(fenceInfo: "  ") == nil)
  }

  /// Offsets count Unicode scalars from the line's start, so text before a span never shifts it.
  @Test func spanOffsetsCountScalars() {
    #expect(apply([CodeSpan(role: .string, range: 3..<6)], to: "é🙂 \"a\"") == ["\"a\":string"])
  }
}
