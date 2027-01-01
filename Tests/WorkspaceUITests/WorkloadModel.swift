import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

/// The Mac's model with a workload's thread open, over a coordinator the test scripts. Its replies are
/// paced, and nothing is revealed until the test fires `ticker`.
@MainActor struct WorkloadModel {
  let workload: TranscriptWorkload
  let transport: ScriptedTransport
  let ticker: ManualTicker
  let model: WorkspaceModel

  init(_ workload: TranscriptWorkload) async throws {
    self.workload = workload
    let transport = ScriptedTransport()
    let ticker = ManualTicker()
    (self.transport, self.ticker) = (transport, ticker)
    let connections = Phone.macConnections.map { connection in
      var connection = connection
      connection.authStatus = .authenticated
      return connection
    }
    model = try await Phone.macModel(
      transport, threads: [workload.detail.thread], connections: connections,
      streams: MessageStreamStore(pacing: .paced, makeTicker: { ticker }))
    // No draft is written while a test counts.
    model.draftSaveDelay = .seconds(3600)
    transport.setRead(workload.detail)
    await model.openThread(id: workload.detail.thread.id)
  }

  /// No read of the thread is out or owed.
  var isAtRest: Bool { !model.detailLoading && model.refetchTasks.isEmpty }
}
