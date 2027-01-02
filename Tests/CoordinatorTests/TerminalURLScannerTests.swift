import Testing

@testable import Coordinator

// `TerminalURLScanner` finds a background terminal's first local URL in streamed output.

@Suite struct TerminalURLScannerTests {
  @Test func findsTheFirstLocalAddress() {
    var scanner = TerminalURLScanner()
    let found = scanner.feed(
      "  ➜  Local:   http://localhost:5173/\n  ➜  Network: http://127.0.0.1:5173/\n")
    #expect(found == "http://localhost:5173/")
    #expect(scanner.isDone)
  }

  @Test func takesEachLocalHost() {
    for (text, want) in [
      ("Listening on http://0.0.0.0:8000 \n", "http://localhost:8000"),
      ("Serving HTTP on :: port 8765 (http://[::]:8765/) ...\n", "http://localhost:8765/"),
      ("serving http://127.0.0.1:3000\n", "http://127.0.0.1:3000"),
      ("at http://[::1]:8080/app\n", "http://[::1]:8080/app"),
      ("at https://localhost\n", "https://localhost"),
    ] {
      var scanner = TerminalURLScanner()
      #expect(scanner.feed(text) == want)
    }
  }

  @Test func theIPv6AnyAddressCutByAChunkIsNotTakenShort() {
    for cut in ["http://[", "http://[::", "http://[::]", "http://[::]:87"] {
      var scanner = TerminalURLScanner()
      let whole = "(http://[::]:8765/) ...\n"
      #expect(scanner.feed("Serving " + cut) == nil)
      #expect(scanner.feed(String(whole.dropFirst(1 + cut.count))) == "http://localhost:8765/")
    }
  }

  @Test func ignoresOtherHosts() {
    var scanner = TerminalURLScanner()
    #expect(scanner.feed("https://example.com/ http://192.168.1.4:3000/\n") == nil)
    #expect(!scanner.isDone)
  }

  @Test func stripsAnsiEscapesFirst() {
    var scanner = TerminalURLScanner()
    let text = "\u{1B}[32mhttp://local\u{1B}[1mhost\u{1B}[0m:5173/\u{1B}[0m\n"
    #expect(scanner.feed(text) == "http://localhost:5173/")
  }

  @Test func dropsTrailingPunctuation() {
    var scanner = TerminalURLScanner()
    #expect(scanner.feed("ready at http://localhost:4000.\n") == "http://localhost:4000")
    var other = TerminalURLScanner()
    #expect(other.feed("see http://localhost:4000.,\n") == "http://localhost:4000")
  }

  @Test func aUrlCutByAChunkIsNotTakenShort() {
    for (start, end) in [("http://localhost:51", "73/\n"), ("http://localhost:", "5173/\n")] {
      var scanner = TerminalURLScanner()
      #expect(scanner.feed(start) == nil)
      #expect(scanner.feed(end) == "http://localhost:5173/")
    }
  }

  @Test func anEscapeCutByAChunkIsStillStripped() {
    var scanner = TerminalURLScanner()
    #expect(scanner.feed("http://localhost\u{1B}[") == nil)
    #expect(scanner.feed("0m:3000\n") == "http://localhost:3000")
  }

  @Test func finishTakesAMatchAtTheEnd() {
    for (text, expected) in [
      ("http://localhost:9000", "http://localhost:9000"), ("http://localhost:", "http://localhost"),
    ] {
      var scanner = TerminalURLScanner()
      #expect(scanner.feed(text) == nil)
      #expect(scanner.finish() == expected)
      #expect(scanner.isDone)
    }
  }

  @Test func stopsAfterTheFirstMatch() {
    var scanner = TerminalURLScanner()
    #expect(scanner.feed("http://localhost:2/\n") == "http://localhost:2/")
    #expect(scanner.isDone)
    #expect(scanner.feed("http://localhost:1/\n") == nil)
    #expect(scanner.finish() == nil)
  }

  @Test func stopsAtTheCap() {
    var scanner = TerminalURLScanner()
    let filler = String(repeating: "x\n", count: TerminalURLScanner.limit / 2)
    #expect(scanner.feed(filler) == nil)
    #expect(scanner.feed("http://localhost:1/\n") == nil)
    #expect(scanner.isDone)
  }

  @Test func aUrlOnACrlfLineIsFound() {
    var scanner = TerminalURLScanner()
    #expect(scanner.feed("Local: http://localhost:5173/\r\n") == "http://localhost:5173/")
  }

  @Test func crlfLinesKeepTheCarryShort() {
    var scanner = TerminalURLScanner()
    for _ in 0..<1000 { #expect(scanner.feed("no address here\r\n") == nil) }
    #expect(scanner.carry.isEmpty)
    #expect(scanner.feed("http://localhost:3000") == nil)
    #expect(scanner.feed("/x\r\n") == "http://localhost:3000/x")
  }

  @Test func aHostMustEndAtTheAddress() {
    var scanner = TerminalURLScanner()
    #expect(scanner.feed("http://localhost.example.com/ http://127.0.0.100:3000\n") == nil)
    #expect(!scanner.isDone)
    #expect(scanner.feed("http://localhost:3000/\n") == "http://localhost:3000/")
    var bare = TerminalURLScanner()
    #expect(bare.feed("http://localhost/\n") == "http://localhost/")
  }

  @Test func aHostCutAtADotIsNotTakenShort() {
    var scanner = TerminalURLScanner()
    #expect(scanner.feed("http://localhost.") == nil)
    #expect(scanner.feed("example.com/\n") == nil)
    #expect(!scanner.isDone)
  }
}
