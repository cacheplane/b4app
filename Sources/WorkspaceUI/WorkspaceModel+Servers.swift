import WorkspaceClient
import WorkspaceProtocol

/// The managed servers come by `server.list`, by the answers to what the owner asks of one, and by events, and
/// an answer can land after an event that says something newer. Each write of a server moves its `updatedAt`.
extension WorkspaceModel {
  /// Reads the servers again. What was heard of one while the list was out stands, unless the list is newer;
  /// a list that could not be read changes nothing.
  func refreshServers() async {
    guard let client else { return }
    let generation = accountGeneration
    serverListsOut += 1
    defer {
      serverListsOut -= 1
      if serverListsOut == 0 { heardForServerLists = [:] }
    }
    guard var listed = try? await client.request(ServerList.self, EmptyParams()).servers,
      generation == accountGeneration, self.client === client
    else { return }
    for heard in heardForServerLists.values.sorted(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) {
      if let index = listed.firstIndex(where: { $0.id == heard.id }) {
        // At the same `updatedAt` too: if the list's is the later write, its own event is still to come.
        if heard.updatedAt >= listed[index].updatedAt { listed[index] = heard }
      } else {
        listed.append(heard)
      }
    }
    servers = listed.filter { !removedServerIds.contains($0.id) }
  }

  /// Shows a server as an event says it, or as the answer to a command does, which gives way to what is newer.
  /// One that was removed does not come back: an id is never used again.
  func show(_ server: LocalServer, isAnswer: Bool = false) {
    guard !removedServerIds.contains(server.id) else { return }
    let index = servers.firstIndex { $0.id == server.id }
    if isAnswer, let index, servers[index].updatedAt > server.updatedAt { return }
    if serverListsOut > 0 { heardForServerLists[server.id] = server }
    if let index { servers[index] = server } else { servers.append(server) }
  }
}
