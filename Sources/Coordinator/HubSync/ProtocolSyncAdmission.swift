import Foundation
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

/// The original account, native proof and installed client's credential for one sync operation.
struct ProtocolSyncAdmission: Sendable {
  static let comparisonFailure = WorkspaceError(
    .internalError, "The protocol verification comparison could not be completed.")

  let snapshot: ProtocolVerificationSnapshot
  let origin: HubSync.ConfiguredClientOrigin
  let checkOwner: @Sendable () throws -> Void

  func requireCurrent() throws {
    try checkOwner()
    try origin.database.compareOriginalLinkedSyncCredentialReference(
      expectedSnapshot: snapshot, expectedTokenRef: origin.rawReference)
    try checkOwner()
  }

  static let requiresProtocolTwo = WorkspaceError(
    .clientTooOld, "This workspace requires an active protocol 2 hub before it can sync.")

  static func isUnavailable(_ error: any Error) -> Bool {
    if error is URLError { return true }
    guard let hub = error as? HubError else { return false }
    return hub.kind == "network" || [502, 503, 504].contains(hub.status)
  }

  /// Both responses must describe the same configured account and device. The HTTP client checks
  /// the exact endpoint, and the caller rechecks native and in-memory identity after suspension.
  static func verify(
    api: any HubAPI, userID: String, deviceID: String,
    requireCurrent: @Sendable () throws -> Void = {}
  ) async throws -> (HubReadiness, String) {
    try requireCurrent()
    let readiness = try await api.readiness()
    try requireCurrent()
    guard readiness.reportsActiveProtocolTwo else { throw requiresProtocolTwo }
    let me = try await api.me()
    try requireCurrent()
    guard let user = me.userId, user.utf8.elementsEqual(userID.utf8),
      me.deviceId.utf8.elementsEqual(deviceID.utf8), let org = me.orgId, !org.isEmpty
    else { throw Self.comparisonFailure }
    return (readiness, org)
  }
}
