import Testing
import WorkspaceProtocol

@Suite struct LiveReplyTests {
  private func item(_ id: String, _ payload: JSONValue) -> DisplayItem {
    DisplayItem(
      id: id, threadId: "thread", role: .assistant, type: "agentMessage", payload: payload, sequence: 1,
      provenance: .live)
  }

  @Test func onlyAProtocolItemThatSaysSoIsLive() {
    #expect(DisplayItem.liveKey == "live")
    #expect(item("protocol.v1.a", ["text": "a", "partial": true, "live": true]).isLiveReply)
    #expect(!item("protocol.v1.a", ["text": "a", "partial": true]).isLiveReply)
    #expect(!item("protocol.v1.a", ["text": "a", "live": false]).isLiveReply)
    // Another runtime's raw payload may use the word for something else.
    #expect(!item("item-1", ["text": "a", "live": true]).isLiveReply)
  }
}
