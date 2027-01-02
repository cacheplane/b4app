import StreamingMarkdown
import Testing

@Suite struct ProjectionTests {
  private func open(_ text: String) -> String {
    var parser = MarkdownParser()
    parser.push(text)
    return outline(parser.document)
  }

  @Test func aHeadingAppearsAtItsMarker() {
    #expect(open("#") == "h1 \"\"")
    #expect(open("## Ti") == "h2 \"Ti\"")
  }
  @Test func aBareMarkerIsHeldAndAMarkerWithASpaceIsAnItem() {
    #expect(open("-") == "")
    #expect(open("1.") == "")
    #expect(open("- ") == "list ul\n  item")
    #expect(open("a\n\n1") == "p \"a\"")
    #expect(open("- [x] d") == "list ul\n  item [x]\n    p \"d\"")
    #expect(open("a\n\n--") == "p \"a\"")
    #expect(open("a\n\n---") == "p \"a\"\nhr")
  }
  @Test func aQuoteAppearsAtItsMarker() {
    #expect(open("> q") == "quote\n  p \"q\"")
    #expect(open("> -") == "quote")
  }
  @Test func anOpenFenceIsCodeAndItsClosingRunNeverFlashes() {
    #expect(open("```sw") == "code - open \"\"")  // language is taken when the line completes
    #expect(open("```swift\nlet a") == "code swift open \"let a\"")
    #expect(open("```swift\nlet a\n``") == "code swift open \"let a\"")
    #expect(open("```swift\nlet a\n```") == "code swift closed \"let a\"")
  }
  @Test func aTableAppearsAtItsFirstClosedHeaderCell() {
    #expect(open("| Na") == "p \"| Na\"")
    #expect(open("| Name |") == "table -\n  head \"Name\"")
    #expect(open("| Name | Ag") == "table - -\n  head \"Name\" | \"Ag\"")
    #expect(open("| a | b |\n|--") == "table - -\n  head \"a\" | \"b\"")
    #expect(open("| a | b |\n|---|---|\n") == "table - -\n  head \"a\" | \"b\"")
    #expect(open("| a | b |\nplain\n\n") == "p \"| a | b |\\nplain\"")
  }
  @Test func aHalfTypedBodyRowIsARowPaddedToTheHeader() {
    #expect(open("| a | b |\n|---|---|\n| 1") == "table - -\n  head \"a\" | \"b\"\n  row \"1\" | \"\"")
  }
  @Test func unfinishedInlineMarkupIsClosedInTheOpenLeafOnly() {
    #expect(open("done **b\n\nnow **bo") == "p \"done **b\"\np \"now **bo**\"")
  }
  @Test func finishRemovesEveryGuess() {
    var parser = MarkdownParser()
    parser.push("**bold")
    parser.finish()
    #expect(outline(parser.document) == "p \"**bold\"")
    parser = MarkdownParser()
    parser.push("-")
    parser.finish()
    // A lone `-` is an empty item once the text is finished, as in CommonMark (a ruling on the plan).
    #expect(outline(parser.document) == "list ul\n  item")
  }
  @Test func piecesWithoutANewlineGrowTheUnfinishedLine() {
    var pieces = MarkdownParser()
    for piece in ["one t", "wo **th", "ree", "** four\nfi", "ve"] { pieces.push(piece) }
    var whole = MarkdownParser()
    whole.push("one two **three** four\nfive")
    #expect(pieces.document == whole.document)
    #expect(outline(pieces.document) == "p \"one two **three** four\\nfive\"")
    pieces.finish()
    whole.finish()
    #expect(pieces.document == whole.document)
  }
  @Test func aLongFencePushedInPiecesWithoutReadsKeepsEveryLine() {
    // Many pushes per line, so most leave an unfinished line in the fence.
    let token = String(repeating: "x", count: 400)
    let parser = streamedAndFinished("```\n", pieces: 160, reading: false) {
      $0 % 8 == 7 ? "\(token)\n" : "\(token) "
    }
    guard case .code(_, let text, _) = parser.document.blocks[0].kind else {
      Issue.record("not code")
      return
    }
    #expect(text.split(separator: "\n").count == 20)
  }
  @Test func oneLongLineStreamedWithReadsIsOneParagraph() {
    let plain = String(repeating: "abcd efg", count: 8)
    let markup =
      "see **bold** and `code` [l](u) _it_ ~~x~~ a * b * c " + String(repeating: "z", count: 11) + " "
    for piece in [plain, markup] {
      let parser = streamedAndFinished("", pieces: 48) { _ in piece }
      #expect(parser.document.blocks.count == 1, "for \(piece.debugDescription)")
    }
  }
  @Test func readingTheDocumentDoesNotChangeTheParser() {
    var a = MarkdownParser()
    var b = MarkdownParser()
    a.push("| a |")
    _ = a.document
    a.push("\nplain\n")
    a.finish()
    b.push("| a |\nplain\n")
    b.finish()
    #expect(a.document == b.document)
  }
}
