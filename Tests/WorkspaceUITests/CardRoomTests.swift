import Foundation
import Testing

@testable import WorkspaceUI

@Suite @MainActor struct CardRoomTests {
  @Test func theCapsFollowTheColumnAndTheField() {
    let room = CardRoom()
    room.measured(column: 600)
    #expect(room.working == nil && room.asking == nil)
    room.measured(field: 72)
    // What is left over the field and the gap to it: 520.
    #expect(room.working == 260 && room.asking == 400)
    // A longer draft takes from both.
    room.measured(field: 172)
    #expect(room.working == 210 && room.asking == 300)
    // However little there is, two rows are whole.
    room.measured(column: 200)
    let least = 2 * CardMetrics.vertical + 2 * CardMetrics.row
    #expect(room.working == least && room.asking == least)
  }
}
