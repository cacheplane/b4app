// The actual iOS account and mirror, driven without the UI in a disposable Simulator.
// The runner passes a private temporary directory containing a one-use pairing code.
import Foundation
import WorkspaceMirror
import WorkspaceProtocol
import WorkspaceSecrets

@main @MainActor
struct ImportPhone {
  enum Failure: Error {
    case timedOut, pairing, initialSync, order, unexpectedAttention, oversizedPayload, archive, deletion,
      recovery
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
    let path = root.appendingPathComponent("mirror.sqlite").path
    let secrets = MemorySecretStore()
    func makeAccount(_ store: MirrorStore) -> MirrorAccount {
      MirrorAccount(
        store: store, secrets: secrets, configuration: .init(hubURL: hub, deviceName: "Import phone"),
        memory: .init(url: nil))
    }
    var store = try MirrorStore(path: path)
    var account = makeAccount(store)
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
    // Keep the archive write out of the draft round trip so it cannot wake a stalled push.
    try await wait { try store.draft(threadId: id)?.text == "from Mac" }
    _ = try store.saveDraft(threadId: id, text: "from phone")
    await account.sync?.nudge()
    try await wait { try store.draft(threadId: id)?.text == "" }

    // The Mac writes while the phone is offline. The phone edits the same draft later,
    // without seeing that write, and changes an independent column on the thread.
    await account.stopSync()
    guard let device = account.link?.deviceId else { throw Failure.recovery }
    try Data().write(to: root.appendingPathComponent("offline"), options: .atomic)
    try await wait { FileManager.default.fileExists(atPath: root.path + "/mac-edited") }
    guard try store.draft(threadId: id)?.text == "" else { throw Failure.recovery }
    _ = try store.saveDraft(threadId: id, text: "offline edit")
    _ = try store.updateThread(id: id, title: nil, pinned: true, archived: nil)
    let queued = try store.outbox(limit: 100)
    guard !queued.isEmpty else { throw Failure.recovery }

    // Recreate the account and SQLite connection. Only the credential store survives in memory.
    store = try MirrorStore(path: path)
    account = makeAccount(store)
    guard account.link?.deviceId == device, try store.outbox(limit: 100) == queued,
      try store.draft(threadId: id)?.text == "offline edit"
    else { throw Failure.recovery }
    _ = try store.saveDraft(threadId: id, text: "after reopen")
    account.startSync()
    try await wait { try store.outboxCount == 0 && store.thread(id: id)?.title == "Edited on Mac" }
    guard try store.draft(threadId: id)?.text == "after reopen",
      try store.thread(id: id)?.pinned == true, try store.refusedUploads == 0
    else { throw Failure.recovery }
    try Data().write(to: root.appendingPathComponent("recovered"), options: .atomic)
    try await wait { try store.draft(threadId: id)?.text == "" }
    print("iOS recovered the offline draft and pin, kept the Mac title and observed the final clear")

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
    try await checkLifecycle(
      root: root, hub: hub, account: account, store: store, threadId: id, items: updated.map(\.id))
    guard try store.deleteThread(id: id, at: Timestamp.now()) != nil else { throw Failure.deletion }
    await account.sync?.nudge()
    try await wait { try store.outbox(limit: 1).isEmpty }
    await account.stopSync()
    print(
      "iOS verified ordered history, truncation, activity, badge, draft round trip, archive, appended rows and deletion"
    )
  }

  static func checkLifecycle(
    root: URL, hub: URL, account: MirrorAccount, store: MirrorStore, threadId: String, items: [String]
  ) async throws {
    func waitFor(_ name: String) async throws {
      try await wait { FileManager.default.fileExists(atPath: root.path + "/" + name) }
    }
    func readPair(_ file: String) async throws -> PairLink {
      try await waitFor(file)
      let path = root.appendingPathComponent(file)
      let value = try String(contentsOf: path, encoding: .utf8)
      try FileManager.default.removeItem(at: path)
      return .init(hub: hub, code: value)
    }
    func signal(_ name: String) throws {
      try Data().write(to: root.appendingPathComponent(name), options: .atomic)
    }
    func restore(_ link: PairLink) async throws {
      guard case .signedIn = try await account.pair(link, deviceName: "Import phone") else {
        throw Failure.pairing
      }
      try await wait { try store.items(threadId: threadId).count == items.count }
      guard try store.items(threadId: threadId).map(\.id) == items else { throw Failure.order }
    }
    guard let initial = account.link?.deviceId else { throw Failure.pairing }
    let returning = try await readPair("returning")
    guard case .alreadyPaired = await account.offer(for: returning) else { throw Failure.pairing }
    try signal("previewed")
    try await waitFor("redeem")
    _ = await account.logOut()
    try await restore(returning)
    guard account.link?.deviceId == initial else { throw Failure.pairing }
    try signal("restored")
    let replacement = try await readPair("replacement")
    _ = try? await account.accountDevices()
    try await wait { account.link == nil }
    guard try store.items(threadId: threadId).isEmpty else { throw Failure.deletion }
    try await restore(replacement)
    guard let current = account.link?.deviceId, current != initial else { throw Failure.pairing }
    let other = MirrorAccount(
      store: try MirrorStore.inMemory(), secrets: MemorySecretStore(),
      configuration: .init(hubURL: hub, deviceName: "Import phone"), memory: .init(url: nil))
    let link = try await readPair("second")
    guard case .signedIn = try await other.pair(link, deviceName: "Import phone") else {
      throw Failure.pairing
    }
    try await waitFor("second-ready")
    let devices = try await account.accountDevices()
    guard let target = devices.first(where: { $0.id == other.link?.deviceId }), target.isCurrent == false,
      let revision = target.revision, devices.first(where: { $0.isCurrent == true })?.id == current
    else { throw Failure.pairing }
    try await account.revokeDevice(.init(deviceId: target.id, revision: revision))
    _ = try? await other.accountDevices()
    try await wait { other.link == nil }
    try signal("retired")
    print("iOS verified re-pair, history recovery, replacement and removal of a same-name registration")
  }
}
