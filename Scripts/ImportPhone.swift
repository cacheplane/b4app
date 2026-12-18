// The actual iOS account and mirror, driven without the UI in a disposable Simulator.
// The runner passes a private temporary directory containing a one-use pairing code.
import Foundation
import WorkspaceMirror
import WorkspaceProtocol
import WorkspaceSecrets

@main @MainActor
struct ImportPhone {
  enum Failure: Error {
    case timedOut, pairing, initialSync, order, unexpectedAttention, oversizedPayload, archive, deletion
  }

  static func wait(_ condition: () throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(120)
    while try !condition() {
      guard ContinuousClock.now < deadline else { throw Failure.timedOut }
      try await Task.sleep(for: .milliseconds(200))
    }
  }

  static func main() async throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let file = root.appendingPathComponent("pair")
    try await wait { FileManager.default.fileExists(atPath: file.path) }
    let code = try String(contentsOf: file, encoding: .utf8)
    try FileManager.default.removeItem(at: file)
    let hub = try HubURL.validate(CommandLine.arguments[2])
    let store = try MirrorStore(path: root.appendingPathComponent("mirror.sqlite").path)
    let account = MirrorAccount(
      store: store, secrets: MemorySecretStore(),
      configuration: .init(hubURL: hub, deviceName: "Import phone"), memory: .init(url: nil))
    guard case .signedIn = try await account.pair(.init(hub: hub, code: code), deviceName: "Import phone")
    else { throw Failure.pairing }
    guard await account.sync?.refresh(waitingAtMost: .seconds(30)) == true else { throw Failure.initialSync }
    try Data().write(to: root.appendingPathComponent("ready"), options: .atomic)
    try await wait { FileManager.default.fileExists(atPath: root.path + "/preview-checked") }
    guard await account.sync?.refresh(waitingAtMost: .seconds(30)) == true,
      try store.threads(includeArchived: true, connectionId: nil, query: nil).isEmpty
    else { throw Failure.initialSync }
    try Data().write(to: root.appendingPathComponent("before-import"), options: .atomic)
    try await wait { try !store.threads(includeArchived: true, connectionId: nil, query: nil).isEmpty }
    let threads = try store.threads(includeArchived: true, connectionId: nil, query: nil)
    guard threads.count == 1, let thread = threads.first else { throw Failure.order }
    let id = thread.id
    try await wait { try store.items(threadId: id).count >= 1202 }
    let items = try store.items(threadId: id)
    guard items.count == 1202, Set(items.map(\.id)).count == items.count,
      try store.undecodableRowCount() == 0
    else { throw Failure.order }
    for (index, item) in items.enumerated() {
      guard item.sequence == index, item.role == (index.isMultiple(of: 2) ? .user : .assistant)
      else { throw Failure.order }
      if index == 1001 {
        guard item.payload["truncated"]?.boolValue == true else { throw Failure.oversizedPayload }
      } else {
        guard item.payload["text"]?.stringValue == "row-\(index)" else { throw Failure.order }
      }
    }
    func checkHistoryActivity() throws {
      guard let current = try store.thread(id: id),
        current.activity?.hasMessagesWithoutTurn == true, current.activity?.latestTurnId == nil,
        Attention.state(of: current) == .quiet
      else { throw Failure.unexpectedAttention }
    }
    try checkHistoryActivity()
    guard try store.needsYouCount() == 0, try store.turns(threadId: id).isEmpty,
      try store.requests(threadId: id).isEmpty
    else { throw Failure.unexpectedAttention }
    guard try store.updateThread(id: id, title: "Verified on iOS", pinned: nil, archived: true) != nil
    else { throw Failure.archive }
    await account.sync?.nudge()
    try await wait {
      let current = try store.items(threadId: id)
      guard current.prefix(items.count).map(\.id) == items.map(\.id),
        current.enumerated().allSatisfy({ $0.offset == $0.element.sequence })
      else { throw Failure.order }
      return current.count >= 1204
    }
    let updated = try store.items(threadId: id)
    guard updated.count == 1204, updated.prefix(items.count).map(\.id) == items.map(\.id),
      updated[1202].payload["text"]?.stringValue == "row-1202",
      updated.last?.payload["text"]?.stringValue == "row-1203",
      try store.needsYouCount() == 0
    else { throw Failure.order }
    try checkHistoryActivity()
    try await wait { FileManager.default.fileExists(atPath: root.path + "/append-checked") }
    guard try store.deleteThread(id: id, at: Timestamp.now()) != nil else { throw Failure.deletion }
    await account.sync?.nudge()
    try await wait { try store.outbox(limit: 1).isEmpty }
    await account.stopSync()
    print("iOS verified ordered history, truncation, activity, badge, archive, appended rows and deletion")
  }
}
