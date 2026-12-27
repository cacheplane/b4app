import Foundation
import WorkspaceProtocol

struct CloudDestination: Sendable {
  let workspaceID: UUID
  let name: String
  let apiKey: String
  var authorize: @Sendable () throws -> Void = {}
  var expectedRevision: UUID? = nil
  var profile: DeploymentProfile = .hello
}

struct CloudBindings: Sendable {
  let modelKey: String
  let owner: String
  let peer: String
}

struct CloudSnapshot: Sendable {
  let id: UUID
  let latest: UUID?
  let active: UUID?
  let failed: Bool
  let endpoint: URL?
}

enum CloudFailure: Error, Equatable { case refused, unavailable, drift, verification }

protocol DeploymentCloud: Sendable {
  func lookup(_ destination: CloudDestination) async throws -> CloudSnapshot?
  func create(_ destination: CloudDestination) async throws -> UUID
  func publish(
    _ destination: CloudDestination, id: UUID, archive: Data, bindings: CloudBindings
  ) async throws -> UUID
  func inspect(_ destination: CloudDestination, id: UUID) async throws -> CloudSnapshot?
  func verify(
    _ destination: CloudDestination, revision: LangSmithDeployment.Revision, bindings: CloudBindings,
    marker: UUID, threadID: UUID, recover: Bool
  ) async throws -> LangSmithDeployment.Smoke
  func remove(_ destination: CloudDestination, id: UUID) async throws
}
