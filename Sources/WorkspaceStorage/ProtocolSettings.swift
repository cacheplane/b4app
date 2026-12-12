import Foundation
import WorkspaceProtocol

extension WorkspaceDatabase {
  package func checkProtocolSettings(_ admission: ProtocolProjectionAdmission) throws {
    try ProjectionStore.transaction(self, admission: admission) { _ in () }
  }

  /// Only owner settings can rotate credentials. The immutable deployment, agent and project
  /// are never taken from the update payload. Reject stale edits, including a concurrent restore.
  package func changeProtocolSettings(
    from old: Connection, to next: Connection, rotate: Bool, admission: ProtocolProjectionAdmission
  ) throws -> (threads: [String], expired: [RuntimeRequest]) {
    try ProjectionStore.transaction(self, admission: admission) { c in
      guard old.kind == .agentProtocol, old.enabled,
        let stored = try one(
          c, Connection.self, "SELECT * FROM public.connections WHERE id=$1 FOR UPDATE", [old.id]),
        stored == old, ProjectionStore.equal(stored.createdAt, old.createdAt),
        zip(ProjectionStore.profileBinding(stored), ProjectionStore.profileBinding(old)).allSatisfy({
          ProjectionStore.equal($0.0, $0.1)
        })
      else { throw ProjectionStore.failure() }
      let changed = try c.execute(
        """
        UPDATE public.connections SET label=$2,"profileRevision"=$3::integer,"authMode"=$4,
          "authHeaderName"=$5,"authReference"=$6,"updatedAt"=$7,status=$8,"authStatus"=$9,
          capabilities=$10::jsonb
        WHERE id=$1
        """,
        [
          old.id, next.label, String(next.profileRevision), next.authMode?.rawValue, next.authHeaderName,
          next.authReference, next.updatedAt, next.status.rawValue, next.authStatus.rawValue,
          try ProjectionStore.json(next.capabilities),
        ])
      guard changed.affected == 1 else { throw ProjectionStore.failure() }
      guard rotate else { return ([], []) }
      // An old cursor and unsubmitted choices cannot authorize actions under a new credential.
      // Retain cached messages, user drafts, pending operations and receipts for reconciliation.
      let rows = try c.execute(
        #"DELETE FROM public."protocolSubscriptions" WHERE "connectionId"=$1 RETURNING "threadId""#, [old.id])
      try c.execute(
        #"DELETE FROM public."protocolPromptAnswers" WHERE "connectionId"=$1 AND status='draft'"#, [old.id])
      try c.execute(
        """
        UPDATE public."protocolGrants" SET disposition='superseded',"updatedAt"=$2
        WHERE "connectionId"=$1 AND disposition='pending'
        """, [old.id, next.updatedAt])
      let expired = try all(
        c, RuntimeRequest.self,
        """
        UPDATE public."runtimeRequests" SET state='expired',"updatedAt"=$2
        WHERE "threadId" IN (SELECT id FROM public.threads WHERE "connectionId"=$1)
          AND state='pending' AND id LIKE 'protocol.prompt.%' RETURNING *
        """, [old.id, next.updatedAt])
      return (rows.rows.compactMap { $0.text("threadId") }, expired)
    }
  }
}
