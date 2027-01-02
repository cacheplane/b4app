import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The one order the transcript and the Mac's card read.
@Suite struct ThreadOrderTests {
  typealias F = CardFixture

  @Test func itemsWithOneSequenceKeepTheirPlace() {
    var items = F.numbered([F.user(), F.runs("c1"), F.runs("c2", parent: "c1"), F.runs("c3")])
    for index in items.indices { items[index].sequence = [2, 1, 1, 1][index] }
    let order = ThreadOrder(items: items, turns: [F.turn()])
    #expect(order.ordered.map(\.id) == ["c1", "c2", "c3", "u"])
    #expect(order.topLevel.map(\.id) == ["c1", "c3", "u"])
    #expect(order.groupKeys == ["t1", "t1", "t1"])
  }

  @Test func onlyAnEarlierSendThatNeverLeftGoes() {
    func unsent(_ id: String) -> Turn { F.ended(.failed, id, submission: .prepared) }
    #expect(ThreadOrder.superseded(in: [unsent("t1")]) == [])
    #expect(ThreadOrder.superseded(in: [unsent("t1"), F.ended(.failed, "t2"), unsent("t3")]) == ["t1"])
  }

  #if DEBUG
    private func made(_ ids: [String], thread: String) -> [DisplayItem] {
      F.numbered(ids.map { F.runs($0) }).map { item in
        var item = item
        item.threadId = thread
        return item
      }
    }

    @Test func theMemoBuildsForNewItemsAndForASupersededSendAlone() {
      let thread = "memo-\(UUID().uuidString)"
      func built() -> Int { RenderWork.counts(of: thread)[.orders] ?? 0 }
      let memo = ThreadOrderMemo()
      var items = made(["c1", "c2"], thread: thread)
      let unsent = F.ended(.failed, "t1", submission: .prepared)
      #expect(memo.order(items: items, turns: [F.turn()]).ordered.count == 2)
      // The turn's end moves nothing.
      #expect(memo.order(items: items, turns: [F.ended()]).ordered.count == 2)
      #expect(memo.order(items: items, turns: [unsent]).ordered.count == 2)
      #expect(built() == 1)
      // A later turn, and the same items: the send that never left goes.
      #expect(memo.order(items: items, turns: [unsent, F.turn("t2")]).ordered.isEmpty)
      #expect(built() == 2)
      // Nothing is superseded any more: another order of the same items.
      #expect(memo.order(items: items, turns: [F.turn()]).ordered.count == 2)
      #expect(built() == 3)
      // One rewritten in place: as many items and the same turns, another content.
      items[1].payload = ["command": "changed"]
      #expect(memo.order(items: items, turns: [F.turn()]).ordered[1].payload["command"] == "changed")
      #expect(built() == 4)
      // One more at the end.
      items += made(["c3"], thread: thread)
      #expect(memo.order(items: items, turns: [F.turn()]).ordered.count == 3)
      #expect(built() == 5)
    }

    /// The Mac's view and its memo stay when another thread is selected.
    @Test func anotherThreadOfTheSameShapeHasItsOwnOrder() {
      let memo = ThreadOrderMemo()
      let threads = ["one", "other"].map { ($0, made(["c1", "c2"], thread: $0)) }
      for (thread, items) in threads + threads {
        let order = memo.order(items: items, turns: [F.turn()])
        #expect(order.ordered.map(\.threadId) == [thread, thread])
      }
    }

    /// A jump asks for the order several times over, in the transcript and in the card.
    @Test func aJumpMakesNoOrderOfWhatIsDrawn() {
      let thread = "jump-\(UUID().uuidString)"
      var detail = F.detail(
        [F.ended(openWork: 1)], [F.user(), F.runs("c1"), F.agent("a1"), F.says("reply")])
      for index in detail.items.indices { detail.items[index].threadId = thread }
      let memo = ThreadOrderMemo()
      func reveal(_ form: DenseTranscript.Form) -> DenseTranscript.Destination {
        DenseTranscript.reveal(
          itemId: "c1", items: detail.items, turns: detail.turns, form: form, orders: memo)
      }
      #expect(WorkCard.of(detail, orders: memo) != nil)
      #expect(reveal(.card) == .card)
      #expect(reveal(.line).row?.rowId == "c1")
      #expect(WorkCard.holders(of: "c1", in: detail, orders: memo) != nil)
      #expect(RenderWork.counts(of: thread)[.orders] == 1)
    }

    /// The memo keeps the array it read, so no later one can stand at its address.
    @Test func anArrayThatHasGoneIsNeverTakenForAnother() {
      let memo = ThreadOrderMemo()
      for index in 0..<200 {
        let one = made(["c\(index)"], thread: "gone")
        #expect(memo.order(items: one, turns: [F.turn()]).ordered.first?.id == "c\(index)")
      }
    }
  #endif
}
