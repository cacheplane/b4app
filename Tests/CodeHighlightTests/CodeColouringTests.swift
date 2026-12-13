import CodeHighlight
import Testing

struct CodeColouringTests {
  /// Each line's spans as "text:role", for comparing a streamed colouring with a fresh one.
  private func shown(_ code: String, _ lines: [[CodeSpan]]) -> [[String]] {
    zip(code.split(separator: "\n", omittingEmptySubsequences: false), lines).map {
      apply($1, to: String($0))
    }
  }

  @Test func aGrowingBlockTokenizesOnlyItsNewLines() {
    let colouring = CodeColouring(language: .swift)
    _ = colouring.lines(of: "let a = 1\nlet b")
    let before = colouring.tokenizedLines
    let code = "let a = 1\nlet b = 2\nlet c"
    let lines = colouring.lines(of: code)
    #expect(colouring.tokenizedLines - before == 2)
    #expect(lines == CodeColouring(language: .swift).lines(of: code))
    #expect(
      shown(code, lines) == [["let:keyword", "1:number"], ["let:keyword", "2:number"], ["let:keyword"]])
  }

  @Test func growingTheLastLineRetokenizesOnlyIt() {
    let colouring = CodeColouring(language: .swift)
    _ = colouring.lines(of: "let a")
    for code in ["let ab", "let abc"] {
      let before = colouring.tokenizedLines
      _ = colouring.lines(of: code)
      #expect(colouring.tokenizedLines - before == 1)
    }
  }

  /// A change to an earlier line recolours from there: the comment it opened no longer runs on.
  @Test func anEarlierChangeRecoloursFromThere() {
    let colouring = CodeColouring(language: .swift)
    let first = "x /* a\nb */ let y\nlet z"
    #expect(shown(first, colouring.lines(of: first))[1] == ["b */:comment", "let:keyword"])
    let second = "x // a\nb */ let y\nlet z"
    let lines = colouring.lines(of: second)
    #expect(shown(second, lines)[1] == ["let:keyword"])
    #expect(lines == CodeColouring(language: .swift).lines(of: second))
  }

  @Test func aTrailingNewlineEndsTheLastLine() {
    let lines = CodeColouring(language: .swift).lines(of: "let a\n")
    #expect(lines.count == 2)
    #expect(lines[1] == [])
  }
}
