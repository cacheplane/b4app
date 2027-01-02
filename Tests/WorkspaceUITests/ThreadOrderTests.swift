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
}
