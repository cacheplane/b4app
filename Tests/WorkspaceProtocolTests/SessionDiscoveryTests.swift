import Testing
import WorkspaceProtocol

struct SessionDiscoveryTests {
  @Test func discoveryIsARead() throws {
    let params = ThreadDiscover.Params(connectionId: "c1")
    #expect(ThreadDiscover.method.rawValue == "thread.discover")
    #expect(!ThreadDiscover.method.isMutation)
    #expect(try JSONValue(encoding: params) == ["connectionId": "c1"])
  }

  @Test func onlyPublicMetadataCrossesTheWire() throws {
    let items = SessionCandidate.State.allCases.map { state in
      SessionCandidate(
        nativeSessionId: "s", workingDirectory: nil, name: nil, updatedAt: nil,
        state: state, ownerThreadId: nil)
    }
    let result = ThreadDiscover.Result(
      connectionId: "c", profileRevision: 2, items: items,
      limited: true, skipped: 3)
    let wire = try JSONValue(encoding: result)
    #expect(try wire.decode(ThreadDiscover.Result.self) == result)
    #expect(wire["items"]?.arrayValue?.first == ["nativeSessionId": "s", "state": "candidate"])
  }

  @Test func existingImportShapeStillWorks() throws {
    let wire: JSONValue = ["connectionId": "c", "nativeSessionId": "s", "workingDirectory": "/folder"]
    let params = try wire.decode(ThreadImport.Params.self)
    #expect(try JSONValue(encoding: params) == wire)
  }
}
