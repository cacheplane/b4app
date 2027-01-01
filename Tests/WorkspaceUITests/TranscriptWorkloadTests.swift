import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

extension ThreadDetail {
  /// The open thread as a read of it gives it.
  init(_ read: ThreadRead.Result) {
    self.init(
      thread: read.thread, turns: read.turns, items: read.items, requests: read.requests,
      backgroundTasks: read.backgroundTasks, history: read.history)
  }
}

/// The seeded thread the counting and timing tests share: the same one each time, and holding what each mix
/// says it does.
@Suite struct TranscriptWorkloadTests {
  private func made(
    _ mix: TranscriptWorkload.Mix, seed: UInt64 = 7, thread: String = "same"
  ) -> TranscriptWorkload {
    TranscriptWorkload(seed: seed, turns: 4, toolsPerTurn: 3, textLength: 200, mix: mix, thread: thread)
  }

  @Test func theGeneratorIsSplitMix64() {
    var generator = SplitMix64(seed: 0)
    #expect(generator.next() == 0xE220_A839_7B1D_CDAF)
    #expect(generator.next() == 0x6E78_9E6A_A1B9_65F4)
    #expect(generator.next() == 0x06C4_5D18_8009_454F)
  }

  @Test(arguments: TranscriptWorkload.Mix.allCases)
  func oneSeedGivesEqualContentTwice(_ mix: TranscriptWorkload.Mix) {
    let (first, second) = (made(mix), made(mix))
    #expect(
      first.detail == second.detail && first.opened == second.opened && first.events == second.events)
    #expect(made(mix, seed: 8).detail != first.detail)
  }

  @Test func eachWorkloadHasAThreadOfItsOwn() {
    func id() -> String {
      TranscriptWorkload(seed: 1, turns: 4, toolsPerTurn: 3, textLength: 20, mix: .prose).detail.thread.id
    }
    #expect(id() != id())
  }

  @Test func theSizesAreExact() {
    for (turns, items) in [(4, 20), (30, 150), (80, 400), (200, 1_000)] {
      let made = TranscriptWorkload(seed: 1, turns: turns, toolsPerTurn: 3, textLength: 20, mix: .tools)
      #expect(made.detail.items.count == items)
    }
    let texts = made(.tools).detail.items.filter { $0.role == .assistant }.dropLast()
    #expect(texts.count == 3)
    #expect(texts.allSatisfy { $0.payload["text"]?.stringValue?.count == 200 })
  }

  /// The last reply streams in parts, a new command runs to its end, and the reply and its turn end.
  @Test func theEventsFollowTheirContract() throws {
    let workload = made(.tools)
    let kinds =
      Array(repeating: EventKind.messageDelta, count: 24) + Array(repeating: .toolStarted, count: 4)
      + [.toolCompleted, .messageCompleted, .turnFinished]
    #expect(workload.events.map(\.kind) == kinds)

    func row(_ kind: EventKind) throws -> DisplayItem {
      let event = try #require(workload.events.first { $0.kind == kind })
      return try #require(event.payload["displayItem"]).decode(DisplayItem.self)
    }
    let deltas = workload.events.filter { $0.kind == .messageDelta }
      .compactMap { $0.payload["delta"]?.stringValue }
    #expect(deltas.count == 24)
    #expect(try row(.messageCompleted).payload["text"]?.stringValue == deltas.joined())

    let turn = try #require(workload.detail.turns.last)
    let highest = try #require(
      workload.detail.items.filter { $0.turnId == turn.id }.map(\.sequence).max())
    #expect(try row(.toolStarted).sequence == highest + 1)
  }

  @Test(arguments: TranscriptWorkload.Mix.allCases)
  func everyMixDrawsWhatItPromises(_ mix: TranscriptWorkload.Mix) throws {
    let workload = made(mix)
    let detail = ThreadDetail(workload.detail)
    let entries = DenseTranscript.entries(items: detail.items, turns: detail.turns, open: workload.opened)
    let rows = entries.compactMap { entry -> DenseTranscript.StepRow? in
      if case .step(let row) = entry { return row }
      return nil
    }
    #expect(rows.contains { $0.mark == .failed })
    #expect(rows.contains { $0.mark == .unfinished })

    let replies = detail.items.filter { $0.role == .assistant }.compactMap { $0.payload["text"]?.stringValue }
    switch mix {
    case .prose:
      #expect(replies.contains { $0.count == 200 })
    case .markdown:
      #expect(replies.dropLast().contains { $0.contains(TranscriptWorkload.everyKind) })
    case .tools:
      #expect(rows.contains { $0.item.payload["input"]?.objectValue != nil })
    case .plan:
      let card = DenseTranscript.entries(
        items: detail.items, turns: detail.turns, open: workload.opened, form: .card)
      #expect(
        card.contains { entry in
          if case .planStep = entry { return true }
          return false
        })
      #expect(detail.items.contains { $0.planStep != nil })
    case .agents:
      func isAgent(_ row: DenseTranscript.StepRow) -> Bool {
        if case .agent = row.kind { return true }
        return false
      }
      #expect(rows.contains { isAgent($0) && $0.depth == 1 })
      #expect(rows.contains { isAgent($0) && $0.depth == 2 })
      #expect(rows.contains { $0.kind == .step && $0.depth == 3 })
    case .noisyCommand:
      #expect(detail.items.contains { $0.payload["aggregatedOutput"]?.stringValue?.count == 20 * 200 })
    case .fileApproval:
      #expect(detail.requests.count == 1)
      let request = try #require(detail.requests.first)
      #expect(request.state == .pending)
      let native = try #require(CardRequest.nativeItemId(of: request))
      let item = try #require(detail.items.first { $0.nativeItemId == native })
      guard case .files(let files) = CardRequest.of(request, item: item, asking: .init()).ask else {
        Issue.record("the request does not ask for files")
        return
      }
      #expect(files.count == 1)
    }
  }

  /// It holds protocol types only, so a target without `WorkspaceUI` can take the file as it is.
  @Test func theFileNeedsNothingOfTheApp() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("TranscriptWorkload.swift")
    let imports = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
      .filter { $0.hasPrefix("import") }
    #expect(imports == ["import Foundation", "import WorkspaceProtocol"])
  }
}
