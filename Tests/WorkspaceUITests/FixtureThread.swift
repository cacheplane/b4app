import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

// Test setup for model behaviors that need an existing thread. The app creates threads through
// startThread; this fixture uses the coordinator's real thread.create command and reloads the model.
@MainActor extension WorkspaceModel {
  func createThread(connectionId: String, directory: String?, title: String?) async {
    guard let client else {
      Issue.record("fixture thread needs a connected model")
      return
    }
    do {
      let thread = try await client.request(
        ThreadCreate.self,
        ThreadCreate.Params(connectionId: connectionId, workingDirectory: directory, title: title),
        options: Self.mutation(timeout: .seconds(60))
      ).thread
      try await refreshSnapshot()
      await openThread(id: thread.id)
    } catch {
      Issue.record("fixture thread creation failed: \(error)")
    }
  }
}
