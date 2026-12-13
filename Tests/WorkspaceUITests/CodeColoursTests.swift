import CodeHighlight
import SwiftUI
import Testing

@testable import WorkspaceUI

/// A fence's code as coloured text: the characters are the code's, and each colour lands on its own
/// characters whatever comes before them.
@MainActor struct CodeColoursTests {
  private let code = "é🙂 let x = \"a\"\r\nlet y"

  private func coloured() -> AttributedString {
    CodeColours.attributed(code, lines: CodeColouring(language: .swift).lines(of: code))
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
}
