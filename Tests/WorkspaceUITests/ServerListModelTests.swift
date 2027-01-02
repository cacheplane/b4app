import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The managed servers come by `server.list`, by the answers to what the owner asks of one, and by events.
/// An answer can land after something newer was heard.
@MainActor @Suite struct ServerListModelTests {
  private static func server(
    _ id: String = "s1", _ health: LocalServerHealth = .stopped, at second: Int = 1
  ) -> LocalServer {
    LocalServer(
      id: id, name: id, projectPath: "/p/\(id)", nodePath: "/n", cliPath: "/c", launchMode: .source,
      health: health, createdAt: "2027-01-01T10:00:00.000Z", updatedAt: "2027-01-01T10:00:0\(second).000Z")
  }

  private static func list(_ servers: [LocalServer]) throws -> ScriptedTransport.Reply {
    .result(try JSONValue(encoding: ServerList.Result(servers: servers)))
  }

  /// A connected model that shows `s1` stopped, with a `server.list` asked for since and still out.
  private static func withHeldList(
    _ transport: ScriptedTransport
  ) async throws -> (model: WorkspaceModel, refresh: Task<Void, any Error>) {
    transport.script(.serverList, [try list([server()])])
    let model = WorkspaceModel(transportProvider: { transport }, accountSource: .coordinator)
    model.connect()
    let link = await model.settledLink()
    try #require(link == .ready, "the model did not connect: \(model.linkMessage ?? "no message")")
    try #require(model.servers == [server()])
    transport.script(.serverList, [.hold])
    let refresh = Task { try await model.refreshSnapshot() }
    try await waitUntil("the list is out") { transport.heldCount(.serverList) == 1 }
    return (model, refresh)
  }

  @Test func aLateListDoesNotStopAServerThatStarted() async throws {
    let transport = ScriptedTransport()
    let (model, refresh) = try await Self.withHeldList(transport)
    transport.emit(try .serverChanged(Self.server("s1", .ready, at: 2)))
    try await waitUntil("the start is heard") { model.servers.first?.health == .ready }
    #expect(transport.release(.serverList, with: try Self.list([Self.server()])))
    try await refresh.value
    #expect(model.servers == [Self.server("s1", .ready, at: 2)])
    await model.disconnect()
  }

  @Test func aLateListKeepsAProjectAddedMeanwhile() async throws {
    let transport = ScriptedTransport()
    let (model, refresh) = try await Self.withHeldList(transport)
    transport.emit(try .serverChanged(Self.server("s2", at: 2)))
    try await waitUntil("the project is heard") { model.servers.count == 2 }
    #expect(transport.release(.serverList, with: try Self.list([Self.server()])))
    try await refresh.value
    #expect(model.servers.map(\.id) == ["s1", "s2"])
    await model.disconnect()
  }

  @Test func aLateListDoesNotBringBackARemovedProject() async throws {
    let transport = ScriptedTransport()
    let (model, refresh) = try await Self.withHeldList(transport)
    // The snapshot that the removal asks for reads the list again: that one is left out.
    transport.script(.serverList, [.hold])
    transport.emit(.serverRemoved(serverId: "s1"))
    try await waitUntil("the removal is heard") { transport.heldCount(.serverList) == 2 }
    #expect(model.servers.isEmpty)
    #expect(transport.release(.serverList, with: try Self.list([Self.server()])))
    try await refresh.value
    #expect(model.servers.isEmpty)
    transport.release(.serverList, with: try Self.list([]))
    await model.disconnect()
  }

  /// Also one that this window has not shown yet.
  @Test func aProjectRemovedBeforeItWasShownDoesNotAppear() async throws {
    let transport = ScriptedTransport()
    let (model, refresh) = try await Self.withHeldList(transport)
    transport.emit(.serverRemoved(serverId: "s2"))
    transport.emit(try .serverChanged(Self.server("s1", .ready, at: 2)))
    try await waitUntil("both are heard") { model.servers.first?.health == .ready }
    #expect(transport.release(.serverList, with: try Self.list([Self.server(), Self.server("s2")])))
    try await refresh.value
    #expect(model.servers.map(\.id) == ["s1"])
    await model.disconnect()
  }

  /// A list read after what was heard is the newer one.
  @Test func aListReadLaterStands() async throws {
    let transport = ScriptedTransport()
    let (model, refresh) = try await Self.withHeldList(transport)
    transport.emit(try .serverChanged(Self.server("s1", .starting, at: 2)))
    try await waitUntil("the start is heard") { model.servers.first?.health == .starting }
    #expect(transport.release(.serverList, with: try Self.list([Self.server("s1", .ready, at: 3)])))
    try await refresh.value
    #expect(model.servers == [Self.server("s1", .ready, at: 3)])
    await model.disconnect()
  }

  /// A list that could not be read says nothing of the projects.
  @Test func aFailedListKeepsTheProjects() async throws {
    let transport = ScriptedTransport()
    let (model, refresh) = try await Self.withHeldList(transport)
    #expect(transport.release(.serverList, with: .failure(WorkspaceError(.internalError, "busy"))))
    try await refresh.value
    #expect(model.servers == [Self.server()])
    await model.disconnect()
  }

  /// The answer to a start can land after the event that says the server stopped again.
  @Test func aLateStartDoesNotHideAServerThatStopped() async throws {
    let transport = ScriptedTransport()
    let (model, refresh) = try await Self.withHeldList(transport)
    #expect(transport.release(.serverList, with: try Self.list([Self.server()])))
    try await refresh.value
    transport.script(.serverStart, [.hold])
    let start = Task { await model.startServer(id: "s1") }
    try await waitUntil("the start is out") { transport.heldCount(.serverStart) == 1 }
    let stopped = Self.server("s1", .stopped, at: 3)
    transport.emit(try .serverChanged(stopped))
    try await waitUntil("the stop is heard") { model.servers == [stopped] }
    let answer = ServerAdd.Result(server: Self.server("s1", .ready, at: 2))
    #expect(transport.release(.serverStart, with: .result(try JSONValue(encoding: answer))))
    await start.value
    #expect(model.servers == [stopped])
    await model.disconnect()
  }
}
