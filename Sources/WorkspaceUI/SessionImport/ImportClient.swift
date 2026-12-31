#if os(macOS)
  import Foundation
  import WorkspaceClient
  import WorkspaceProtocol

  /// A limit that starts when it is made, on any clock.
  private struct ImportLimit {
    let isOver: @Sendable () -> Bool
    let end: @Sendable () async throws -> Void

    init(_ limit: Duration, on clock: some Clock<Duration>) {
      let deadline = clock.now.advanced(by: limit)
      isOver = { clock.now >= deadline }
      end = { try await clock.sleep(until: deadline, tolerance: nil) }
    }
  }

  extension ImportBrowser {
    /// A socket serves one command at a time. Each action has its own short-lived
    /// client and negotiates its own capabilities. Cancellation closes a pending
    /// continuation too, including a hello that never arrived.
    func withClient<T: Sendable>(
      _ source: Connection, preview: Bool = false,
      perform: (WorkspaceClient, HelloEnvelope) async throws -> T
    ) async throws -> T {
      guard let workspace, let main = workspace.client, let provider = workspace.sideTransportProvider else {
        throw CancellationError()
      }
      func validate() throws {
        try Task.checkCancellation()
        guard active, workspace.client === main,
          source.matchesImportSource(workspace.connection(id: source.id))
        else {
          throw SessionPreviewBudget.changed
        }
      }
      try validate()
      let epoch = try await main.ready().epoch
      try validate()
      let limit = ImportLimit(
        preview ? SessionPreviewBudget.clientTimeout(for: source.kind) : .seconds(5), on: limitClock)
      let client = WorkspaceClient(transport: try await provider())
      let timer = Task {
        try await limit.end()
        await client.close()
      }
      defer { timer.cancel() }
      do {
        let value = try await withTaskCancellationHandler {
          try validate()
          let hello = try await client.ready()
          if !preview { timer.cancel() }
          guard hello.epoch == epoch else { throw SessionPreviewBudget.changed }
          try validate()
          try await verifyAccount(client)
          try validate()
          let list = try await client.request(ConnectionList.self, .init())
          guard source.matchesImportSource(list.connections.first { $0.id == source.id }) else {
            throw SessionPreviewBudget.changed
          }
          try validate()
          return try await perform(client, hello)
        } onCancel: {
          Task { await client.close() }
        }
        await client.close()
        try validate()
        return value
      } catch {
        await client.close()
        throw error
      }
    }

    func verifyAccount(_ client: WorkspaceClient) async throws {
      let status = try await client.request(AccountStatus.self, EmptyParams())
      guard status.state == .signedIn, status.account?.id == accountID, active else {
        throw SessionPreviewBudget.changed
      }
    }

    func readPage(_ client: WorkspaceClient, source: Connection) async throws -> ThreadDiscover.Result {
      let page = try await retryCapacity(for: SessionDiscoveryBudget.timeout) {
        try await client.request(ThreadDiscover.self, .init(connectionId: source.id))
      }
      guard page.connectionId == source.id, page.profileRevision == source.profileRevision else {
        throw SessionPreviewBudget.changed
      }
      try await verifyAccount(client)
      return page
    }

    /// Asks a busy coordinator again until `limit` is over. It stops a preview that was left as soon as it is
    /// asked for the next one, and any other read ends within a limit of its own.
    func retryCapacity<T>(for limit: Duration, _ read: () async throws -> T) async throws -> T {
      let limit = ImportLimit(limit, on: limitClock)
      while true {
        do { return try await read() } catch let error as WorkspaceError
          where ["discovery_busy", "preview_busy", "read_busy"].contains(
            error.details?["reason"]?.stringValue) && !limit.isOver()
        {
          try await Task.sleep(for: .milliseconds(300))
        }
      }
    }
  }
#endif
