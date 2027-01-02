#if DEBUG
  import StreamingMarkdown
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  #if os(macOS)
    import AppKit
  #endif

  /// What the counter counts, and for which thread. Each workload is a thread of its own, so its counts begin
  /// at nothing.
  @Suite @MainActor struct RenderWorkTests {
    private func made(_ mix: TranscriptWorkload.Mix) -> TranscriptWorkload {
      TranscriptWorkload(seed: 3, turns: 4, toolsPerTurn: 3, textLength: 40, mix: mix)
    }

    @Test func aProjectionCountsItsTurnsAndReadsNoEvidence() {
      let work = made(.tools)
      let (detail, thread) = (work.detail, work.detail.thread.id)
      #expect(RenderWork.counts(of: thread) == [:])
      _ = DenseTranscript.entries(items: detail.items, turns: detail.turns, open: work.opened)
      #expect(RenderWork.counts(of: thread) == [.projections: 1, .turnsLaidOut: 4, .orders: 1])
      // Three turns whose items are not here are laid out too.
      _ = DenseTranscript.entries(
        items: detail.items.filter { $0.turnId == "t1" }, turns: detail.turns, open: [])
      #expect(RenderWork.counts(of: thread) == [.projections: 2, .turnsLaidOut: 8, .orders: 2])
    }

    @Test func aCardCountsItselfAndReadsNoEvidence() {
      let work = made(.tools)
      let card = WorkCard.of(ThreadDetail(work.detail), open: [WorkCard.soleId])
      #expect(card != nil)
      #expect(RenderWork.counts(of: work.detail.thread.id) == [.cards: 1, .orders: 1])
    }

    /// Between commands the card shows the last one's time.
    @Test func theCardsLastCommandReadsNoEvidence() {
      let thread = "last-\(UUID().uuidString)"
      var detail = CardFixture.detail(
        [CardFixture.turn()], [CardFixture.user(), CardFixture.runs("c1", took: 31)])
      for index in detail.items.indices { detail.items[index].threadId = thread }
      guard case .doing(let doing)? = WorkCard.of(detail)?.rows.last else {
        Issue.record("no command")
        return
      }
      #expect(doing.seconds == 31)
      #expect(RenderWork.counts(of: thread)[.evidence] == nil)
    }

    @Test func aChangeToApproveCountsASplitForEachFile() throws {
      let work = made(.fileApproval)
      let thread = work.detail.thread.id
      let request = try #require(work.detail.requests.first)
      _ = CardRequest.of(request, item: nil, asking: WorkCard.Asking())
      #expect(RenderWork.counts(of: thread)[.diffSplits] == 1)

      var codex = request
      codex.kind = .fileChangeApproval
      codex.payload = ["answerable": true, "request": ["itemId": "n-s4.1"]]
      var item = try #require(work.detail.items.first { $0.id == "s4.1" })
      item.payload = ["changes": [["path": "a", "diff": "+a"], ["path": "b", "diff": "+b"]]]
      _ = CardRequest.of(codex, item: item, asking: WorkCard.Asking())
      #expect(RenderWork.counts(of: thread)[.diffSplits] == 3)
    }

    @Test func aSettledTextCountsOneParse() {
      let work = made(.markdown)
      let store = MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() })
      let item = work.detail.items.first { $0.id == "a1" }!
      _ = store.document(for: item)
      _ = store.document(for: item)
      #expect(RenderWork.counts(of: work.detail.thread.id) == [.parses: 1])
    }

    @Test func workWithNoThreadIsNotCounted() {
      RenderWork.note(.cards, in: nil)
      RenderWork.note(.cards, in: "")
      #expect(RenderWork.counts(of: "") == [:])
      // Turns and no items: no first item names a thread, as before.
      let work = made(.tools)
      _ = DenseTranscript.entries(items: [], turns: work.detail.turns, open: [])
      #expect(RenderWork.counts(of: work.detail.thread.id) == [:])
    }

    #if os(macOS)
      @Test func aTranscriptCountsTheRowsItDraws() {
        let work = made(.tools)
        let streams = MessageStreamStore(pacing: .immediate, makeTicker: { ManualTicker() })
        let host = NSHostingView(
          rootView: TranscriptContent(
            detail: ThreadDetail(work.detail), streams: streams, folds: TranscriptFolds()
          ).frame(width: 720))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height > 0)
        let counts = RenderWork.counts(of: work.detail.thread.id)
        let projections = counts[.projections] ?? 0
        #expect(projections > 0)
        // Four turns of a message, a line and a reply.
        #expect(counts[.rowsDrawn] == 12 * projections)
      }

      @Test func everyNestedBlockCountsItsBody() {
        func bodies(_ text: String, thread: String) -> Int {
          let host = NSHostingView(
            rootView: MarkdownText(document: MarkdownParser.parse(text), thread: thread).frame(width: 420))
          host.layoutSubtreeIfNeeded()
          return RenderWork.counts(of: thread)[.blockBodies] ?? 0
        }
        let id = UUID().uuidString
        let plain = bodies("One.", thread: "plain-\(id)")
        #expect(plain > 0)
        // A quote and its paragraph; a list, its paragraph, the list in it and that one's paragraph.
        #expect(bodies("> One.", thread: "quote-\(id)") >= 2 * plain)
        #expect(bodies("- One\n  - Two", thread: "list-\(id)") >= 4 * plain)
        _ = bodies("One.", thread: "")
        #expect(RenderWork.counts(of: "") == [:])
      }
    #endif
  }
#endif
