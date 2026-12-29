import Foundation
import WorkspaceProtocol

/// One database per account. The ledger records what was reviewed and observed.
/// It contains no credential material or instructions to dispatch a transfer.
extension WorkspaceDatabase {
  package func deploymentCredentials(workspaceID: UUID) throws -> UUID? {
    try deploymentStore {
      try read { c in
        try c.execute(
          #"SELECT "credentialVersion" FROM "deploymentProfiles" WHERE "workspaceID" = $1"#,
          [workspaceID.uuidString]
        ).rows.first?.text("credentialVersion").flatMap(UUID.init(uuidString:))
      }
    }
  }

  package func deploymentWorkspaces() throws -> [UUID] {
    try deploymentStore {
      try read { c in
        try c.execute(#"SELECT "workspaceID" FROM "deploymentProfiles" ORDER BY "workspaceID""#)
          .rows.compactMap { $0.text("workspaceID").flatMap(UUID.init(uuidString:)) }
      }
    }
  }

  package func removeDeploymentCredentials(workspaceID: UUID, version: UUID) throws -> Bool {
    try deploymentStore {
      try write { c in
        try c.execute(
          #"DELETE FROM "deploymentProfiles" WHERE "workspaceID" = $1 AND "credentialVersion" = $2"#,
          [workspaceID.uuidString, version.uuidString]
        ).affected == 1
      }
    }
  }

  package func deploymentCredentialVersions() throws -> [UUID] {
    try deploymentStore {
      try read { c in
        try c.execute(#"SELECT "credentialVersion" FROM "deploymentProfiles""#).rows.compactMap {
          $0.text("credentialVersion").flatMap(UUID.init(uuidString:))
        }
      }
    }
  }

  package func setDeploymentCredentials(workspaceID: UUID, version: UUID) throws {
    try deploymentStore {
      try write { c in
        _ = try c.execute(
          """
          INSERT INTO "deploymentProfiles" ("workspaceID", "credentialVersion") VALUES ($1, $2)
          ON CONFLICT ("workspaceID") DO UPDATE SET "credentialVersion" = EXCLUDED."credentialVersion"
          """, [workspaceID.uuidString, version.uuidString])
      }
    }
  }

  private struct StoredDeployment: Decodable {
    let record: DeploymentRecord
  }

  package func deployment(id: UUID) throws -> DeploymentRecord? {
    try deploymentStore {
      try read { try byId($0, StoredDeployment.self, "deployments", id.uuidString)?.record }
    }
  }

  package func deployments() throws -> [DeploymentRecord] {
    try deploymentStore {
      try read {
        try all(
          $0, StoredDeployment.self,
          #"SELECT "record" FROM "deployments" ORDER BY "record" #> '{receipt,updatedAt}' DESC, "id""#
        ).map(\.record)
      }
    }
  }

  /// A caller may dispatch only after it wins the transition from the reviewed version.
  /// The partial unique index reserves the destination in the same transaction. A conflict
  /// rolls back before false is returned, so the caller can safely re-read the winning row.
  package func saveDeployment(_ value: DeploymentRecord, replacing version: Int?) throws -> Bool {
    if let version {
      guard version >= 0, version < Int.max, value.version == version + 1 else { return false }
    } else if value.version != 0 {
      return false
    }
    let receipt = value.receipt
    let id = receipt.id.uuidString
    let reserved = String(receipt.phase.reservesDestination)
    do {
      return try write { c in
        do {
          let encoded = String(decoding: try JSONCoding.encoder.encode(value), as: UTF8.self)
          guard let version else {
            return try c.execute(
              """
              INSERT INTO "deployments" ("record", "reserved") VALUES ($1, $2)
              ON CONFLICT DO NOTHING
              """, [encoded, reserved]
            ).affected == 1
          }
          guard let old = try byId(c, StoredDeployment.self, "deployments", id)?.record,
            old.version == version, old.path == value.path,
            old.credentialVersion == value.credentialVersion, old.marker == value.marker,
            old.threadID == value.threadID, old.receipt.workspaceID == receipt.workspaceID,
            old.witnesses == value.witnesses,
            old.pinnedAssistants == nil || old.pinnedAssistants == value.pinnedAssistants,
            (old.startedRoutes ?? []).isSubset(of: value.startedRoutes ?? []),
            !old.verificationStarted || value.verificationStarted,
            old.receipt.deploymentID == nil || old.receipt.deploymentID == receipt.deploymentID,
            old.receipt.revisionID == nil || old.receipt.revisionID == receipt.revisionID,
            old.receipt.assistantID == nil || old.receipt.assistantID == receipt.assistantID,
            old.receipt.graphs.count == receipt.graphs.count,
            zip(old.receipt.graphs, receipt.graphs).allSatisfy({ previous, next in
              previous.route == next.route && previous.graphID == next.graphID && previous.probe == next.probe
                && (previous.assistantID == nil || previous.assistantID == next.assistantID)
            }),
            old.receipt.name == receipt.name, old.receipt.inspection == receipt.inspection,
            old.receipt.files == receipt.files, old.receipt.configured == receipt.configured
          else { return false }
          return try c.execute(
            """
            UPDATE "deployments" SET "record" = $1, "reserved" = $2
            WHERE "id" = $3 AND "version" = $4
            """, [encoded, reserved, id, String(version)]
          ).affected == 1
        } catch let error as PostgresError where error.sqlState == "23505" {
          throw DestinationTaken()
        }
      }
    } catch is DestinationTaken { return false } catch { throw Self.deploymentFailure }
  }

  private struct DestinationTaken: Error {}

  // PostgreSQL diagnostics and decoding errors can contain private review facts.
  private static let deploymentFailure = WorkspaceError(
    .internalError, "The local deployment records could not be accessed.")

  private func deploymentStore<T>(_ body: () throws -> T) throws -> T {
    do { return try body() } catch { throw Self.deploymentFailure }
  }
}
