import CodeHighlight
import StreamingMarkdown
import SwiftUI
import Testing

@testable import WorkspaceUI

/// A fence's code as coloured text: the characters are the code's, and each colour lands on its own
/// characters whatever comes before them.
@MainActor struct CodeColoursTests {
  private let code = "é🙂 let x = \"a\"\r\nlet y"

  private func coloured() -> AttributedString {
    CodeColours.attributed(Substring(code), lines: CodeColouring(language: .swift).lines(of: code)[...])
  }

  /// The runs drawn in `colour`, as text.
  private func runs(in text: AttributedString, coloured colour: Color) -> [String] {
    text.runs.filter { $0.foregroundColor == colour }.map { String(text[$0.range].characters) }
  }

  @Test func theTextIsExactlyTheCode() {
    #expect(String(coloured().characters) == code)
  }

  @Test func aSpanAfterNonASCIIColoursItsOwnCharacters() {
    let text = coloured()
    #expect(runs(in: text, coloured: LLA.Color.codeString) == ["\"a\""])
    #expect(runs(in: text, coloured: LLA.Color.codeKeyword) == ["let", "let"])
  }

  @Test func theRolesUseThePalette() {
    #expect(CodeColours.colour(.keyword) == LLA.Color.codeKeyword)
    #expect(CodeColours.colour(.type) == LLA.Color.codeType)
    #expect(CodeColours.colour(.string) == LLA.Color.codeString)
    #expect(CodeColours.colour(.number) == LLA.Color.codeNumber)
    #expect(CodeColours.colour(.comment) == LLA.Color.codeComment)
  }

  /// A fence streamed as "```" then "swift": the parser draws it with no language first, and the same
  /// fence's colouring follows once the language arrives.
  @Test func aFenceWhoseLanguageArrivesLateIsColoured() {
    var parser = MarkdownParser()
    parser.push("```")
    #expect(parser.document.blocks.map(\.kind) == [.code(language: nil, text: "", closed: false)])
    let colours = CodeFence.Colours()
    #expect(colours.drawn(of: "", language: nil, open: true) == nil)
    // Its first line has ended, so it is coloured while the fence is still open.
    guard case .streaming(_, _, let tail)? = colours.drawn(of: "let a\n", language: "swift", open: true)
    else {
      Issue.record("an open fence in a known language is drawn streaming")
      return
    }
    #expect(runs(in: tail, coloured: LLA.Color.codeKeyword) == ["let"])
  }
}
