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

  /// While the fence is open its last line is still arriving: it is drawn plain and not tokenized, so a
  /// line growing a few characters a tick costs nothing until its newline comes.
  @Test func anOpenFencesLastLineIsPlainUntilItEnds() {
    let colouring = CodeColouring(language: .swift)
    var code = "let a = 1\nlet b"
    #expect(shown(code, colouring.lines(of: code, open: true)) == [["let:keyword", "1:number"], []])
    let before = colouring.tokenizedLines
    for piece in [" = ", "2", " + 3"] {
      code += piece
      #expect(colouring.lines(of: code, open: true).last == [])
    }
    #expect(colouring.tokenizedLines == before)
    // Its newline ends it: coloured once, and the new open line is plain.
    code += "\nlet"
    let lines = colouring.lines(of: code, open: true)
    #expect(colouring.tokenizedLines == before + 1)
    #expect(
      shown(code, lines) == [["let:keyword", "1:number"], ["let:keyword", "2:number", "3:number"], []])
  }

  /// When the fence closes, its last line is coloured, as a fresh colouring of the whole block colours it.
  @Test func closingTheFenceColoursItsLastLine() {
    let colouring = CodeColouring(language: .swift)
    let code = "let a = 1\nlet b = 2"
    _ = colouring.lines(of: code, open: true)
    let before = colouring.tokenizedLines
    let lines = colouring.lines(of: code)
    #expect(colouring.tokenizedLines == before + 1)
    #expect(lines == CodeColouring(language: .swift).lines(of: code))
    #expect(shown(code, lines)[1] == ["let:keyword", "2:number"])
  }

  /// An open fence whose earlier text changes still colours from the change, as a closed one does.
  @Test func anOpenFenceRecoloursFromAnEarlierChange() {
    let colouring = CodeColouring(language: .swift)
    _ = colouring.lines(of: "x /* a\nb */ let y\nlet z", open: true)
    let code = "x // a\nb */ let y\nlet z"
    let lines = colouring.lines(of: code, open: true)
    #expect(shown(code, lines) == [["// a:comment"], ["let:keyword"], []])
  }

  /// A line longer than `CodeColouring.lineLimit` bytes is drawn plain, and the line after it starts from
  /// the state before it, so a comment it sits inside still runs on.
  @Test func aLineOverTheLimitIsPlainAndPassesItsStateOn() {
    let long = "let " + String(repeating: "x", count: CodeColouring.lineLimit)
    let code = "/* open\n\(long)\nstill */ let z"
    let lines = CodeColouring(language: .swift).lines(of: code)
    #expect(lines[1] == [])
    #expect(shown(code, lines)[2] == ["still */:comment", "let:keyword"])
    // At the limit it is still coloured.
    let fits = "let " + String(repeating: "x", count: CodeColouring.lineLimit - 4)
    #expect(shown(fits, CodeColouring(language: .swift).lines(of: fits)) == [["let:keyword"]])
  }
}
