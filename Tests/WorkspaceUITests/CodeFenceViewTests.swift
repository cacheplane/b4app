#if os(macOS)
  import AppKit
  import StreamingMarkdown
  import SwiftUI
  import Testing

  @testable import WorkspaceUI

  /// A reply with fenced code, measured on a hosted view at a narrow column (F02, F15).
  @Suite(.serialized) @MainActor struct CodeFenceViewTests {
    private func size<V: View>(_ view: V, width: CGFloat) -> CGSize {
      let host = NSHostingView(rootView: view.frame(width: width))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize
    }

    /// A line wider than the column scrolls inside its block; the reply keeps the column's width.
    @Test func aWideLineOfCodeDoesNotWidenTheReply() {
      let wide = String(repeating: "swift test --filter Sync ", count: 40)
      let reply = MarkdownText(text: "Run:\n\n```bash\n\(wide)\n```\n\nDone.")
      let measured = size(reply, width: 420)
      #expect(measured.width <= 420.5, "the reply is \(measured.width) pt wide")
      // One line of code, not wrapped into many: the block is as tall as a short one.
      let short = size(MarkdownText(text: "Run:\n\n```bash\nls\n```\n\nDone."), width: 420)
      #expect(abs(measured.height - short.height) <= 0.5)
    }

    /// A reply with no fence holds no code block: its paragraphs, inline code and all, are prose.
    @Test func aReplyWithNoFenceIsDrawnAsProse() {
      let text = "A plain reply with `inline code`.\n\nAnd a second paragraph."
      let document = MarkdownParser.parse(text)
      #expect(
        document.blocks.map(\.kind) == [
          .paragraph("A plain reply with `inline code`."), .paragraph("And a second paragraph."),
        ])
      #expect(
        size(MarkdownText(text: text), width: 420) == size(MarkdownText(document: document), width: 420))
    }

    /// A block that is still open draws without Copy while the reply streams, and with it once the
    /// reply has ended unclosed.
    @Test func anOpenBlockOffersCopyOnlyOnceTheReplyHasEnded() {
      #expect(
        MarkdownParser.parse("```swift\nlet a").blocks.map(\.kind) == [
          .code(language: "swift", text: "let a", closed: false)
        ])
      #expect(!CodeFence(language: "swift", code: "let a", copyable: false).copyable)
      let streaming = size(MarkdownText(text: "```swift\nlet a", streaming: true), width: 420)
      let ended = size(MarkdownText(text: "```swift\nlet a", streaming: false), width: 420)
      #expect(streaming.height == ended.height, "Copy arriving must not move the code")
    }

    /// A long block drawn while it streams measures what it measures once closed, so the close does not
    /// move it, whether its last line is still arriving or has just ended.
    @Test func aStreamingBlockMeasuresAsItWillOnceClosed() {
      let lines = (0..<100).map { "let value\($0) = items.map { $0.name }.count + \($0) // keep" }
      for code in [lines.joined(separator: "\n"), lines.joined(separator: "\n") + "\n"] {
        let open = size(CodeFence(language: "swift", code: code, copyable: false), width: 420)
        let closed = size(CodeFence(language: "swift", code: code, copyable: true), width: 420)
        #expect(abs(open.height - closed.height) <= 0.5, "open \(open), closed \(closed)")
      }
    }

    /// An open fence colours its ended lines into chunks made once: a block streamed line by line makes
    /// each chunk once, the chunks and the tail are the code, and a change to an earlier line makes them
    /// again from its chunk.
    @Test func aStreamingFenceMakesEachChunkOnce() throws {
      let colours = CodeFence.Colours(chunkLines: 32)
      var code = ""
      for number in 0..<100 {
        code += "let a\(number) = \(number)\n"
        _ = colours.drawn(of: code, language: "swift", open: true)
      }
      // The tail keeps at least the last ended line: 96 lines in three chunks, four in the tail.
      #expect(colours.madeChunks == 3)
      func parts() throws -> (chunks: [AttributedString], tail: AttributedString) {
        guard
          case .streaming(let chunks, _, let tail) = colours.drawn(of: code, language: "swift", open: true)
        else { throw CancellationError() }
        return (chunks, tail)
      }
      let (chunks, tail) = try parts()
      #expect(chunks.count == 3)
      let joined = (chunks + [tail]).map { String($0.characters) }.joined(separator: "\n")
      #expect(joined == code)
      #expect(colours.madeChunks == 3)
      // Line 40 changes: the second and third chunks are made again, the first is kept.
      code = code.replacingOccurrences(of: "let a40 = 40", with: "var a40 = 40")
      let changed = try parts()
      #expect(colours.madeChunks == 5)
      #expect(String(changed.chunks[1].characters).contains("var a40"))
      // Closed, it is one text again.
      guard case .whole(let whole) = colours.drawn(of: code, language: "swift", open: false) else {
        Issue.record("a closed fence is one text")
        return
      }
      #expect(String(whole.characters) == code)
    }

    /// A fence in a language that is drawn plain streams in chunks too, so a tick lays out only its tail,
    /// and is one plain text once closed.
    @Test func aPlainFenceStreamsInChunks() throws {
      let colours = CodeFence.Colours(chunkLines: 8)
      var code = ""
      for number in 0..<40 {
        code += "line \(number) of the log\n"
        _ = colours.drawn(of: code, language: "text", open: true)
      }
      guard case .streaming(let chunks, _, let tail)? = colours.drawn(of: code, language: "text", open: true)
      else {
        Issue.record("an open plain fence is drawn streaming")
        return
      }
      #expect(chunks.count == 4)
      #expect(colours.madeChunks == 4)
      #expect((chunks + [tail]).map { String($0.characters) }.joined(separator: "\n") == code)
      let runs = (chunks + [tail]).flatMap { $0.runs.map(\.foregroundColor) }
      #expect(runs.allSatisfy { $0 == LLA.Color.codeFg })
      guard case .whole(let whole)? = colours.drawn(of: code, language: nil, open: false) else {
        Issue.record("a closed plain fence is one text")
        return
      }
      #expect(String(whole.characters) == code)
    }

    /// Colour changes no glyph: a coloured fence measures the same as the same fence drawn plain.
    @Test func colourDoesNotChangeTheBlocksSize() {
      let code = "let package = Package(\n  name: \"b4app\" // the name\n)"
      let coloured = size(CodeFence(language: "swift", code: code, copyable: true), width: 420)
      let plain = size(CodeFence(language: "text", code: code, copyable: true), width: 420)
      #expect(coloured == plain)
    }
  }
#endif
