import CryptoKit
import Foundation
import WorkspaceProtocol

/// These records live only in the account database. No endpoint credentials or permission
/// responses belong in an outgoing conversational command.
package struct ProtocolIntent: Sendable {
  package enum Kind: String, Sendable {
    case create = "threads.create"
    case start = "run.start"
    case inject = "input.inject"
    case fork = "state.fork"
    case stop = "runs.cancel"
  }

  let id: String
  let kind: Kind
  let target: String?
  let payload: String
  let normalized: String
  let optimistic: (message: String, text: String)?

  package init(
    id: UUID, kind: Kind, target: UUID?, payload: Data, normalized: Data? = nil,
    optimistic: (UUID, String)? = nil
  ) {
    self.id = id.uuidString.lowercased()
    self.kind = kind
    self.target = target?.uuidString.lowercased()
    self.payload = String(decoding: payload, as: UTF8.self)
    self.normalized = String(decoding: normalized ?? payload, as: UTF8.self)
    self.optimistic = optimistic.map { ($0.0.uuidString.lowercased(), $0.1) }
  }
}

package struct ProtocolOperationState: Sendable {
  package enum Status: String, Sendable {
    case unknown, created, accepted, applied, notApplied, expired, gone, conflict, noMatch
    case lookupRequired, stopping, completed, failed, waiting, stopped, uncertain
  }

  package let status: Status
  package let run: String?
  package let replayPermitted: Bool
  package let inserted: Bool
}

package struct ProtocolResolution: Sendable {
  let status: ProtocolOperationState.Status
  let run: String?
  let root: String?
  let receipt: String?
  /// Why the peer took nothing, kept with a refused message as its `sendFailure`. Only a code this app
  /// knows, never the peer's own words.
  let refusal: String?

  package init(
    _ status: ProtocolOperationState.Status, run: UUID? = nil, root: UUID? = nil, receipt: Data? = nil,
    refusal: String? = nil
  ) {
    self.status = status
    self.refusal = refusal
    self.run = run?.uuidString.lowercased()
    self.root = root?.uuidString.lowercased()
    self.receipt = receipt.map { String(decoding: $0, as: UTF8.self) }
  }
}

extension WorkspaceDatabase {
  /// The client UUID names both the initial creation request and its one native Thread.
  /// A retry can neither attach an existing unrelated row nor edit its environment or metadata.
  package func protocolCreation(
    profile: Connection, thread: ConversationThread, intent: ProtocolIntent,
    admission: ProtocolProjectionAdmission, resolution: ProtocolResolution? = nil
  ) throws -> ProtocolOperationState {
    try ProjectionStore.transaction(self, admission: admission) { c in
      guard intent.kind == .create, intent.id == thread.nativeThreadId else {
        throw ProjectionStore.failure()
      }
      let existing = try c.execute("SELECT id FROM public.threads WHERE id=$1", [thread.id]).rows.first
      if existing == nil {
        guard resolution == nil else { throw ProjectionStore.failure() }
        try insert(c, "threads", thread)
      }
      let owner = try ProjectionStore.owner(self, c, connectionId: profile.id, threadId: thread.id)
      guard ProjectionStore.equal(owner.nativeThreadId, thread.nativeThreadId),
        ProjectionStore.equal(owner.profileCreatedAt, profile.createdAt),
        zip(owner.binding, ProjectionStore.profileBinding(profile)).allSatisfy({
          ProjectionStore.equal($0.0, $0.1)
        })
      else { throw ProjectionStore.failure() }
      guard
        let result = try operation(
          c, owner, nil, intent, insertIfMissing: existing == nil, resolution: resolution)
      else { throw ProjectionStore.failure() }
      return result
    }
  }

  /// Rebuild only the original action, never an executable queue or a raw private payload.
  /// The caller must still revalidate the entire reconstructed intent before any network read.
  package func protocolInquiry(
    _ state: ProtocolProjectionPrecondition, id: UUID, admission: ProtocolProjectionAdmission
  ) throws -> (kind: ProtocolIntent.Kind, target: UUID?, text: String?) {
    try ProjectionStore.transaction(self, admission: admission) { c in
      try ProjectionStore.checkOwner(self, c, state.owner)
      guard
        let row = try c.execute(
          """
          SELECT kind, COALESCE("targetRunId",payload#>>'{params,checkpointId}',
            payload#>>'{params,input,messages,0,id}') AS target,
            COALESCE(payload#>>'{params,input,messages,0,content}',payload#>>'{params,message,content}') AS body
          FROM public."protocolOperations" WHERE "operationId"=$1 AND "threadId"=$2 AND "connectionId"=$3
            AND kind IN ('run.start','input.inject','state.fork','runs.cancel')
          """, [id.uuidString.lowercased(), state.owner.threadId, state.owner.connectionId]
        ).rows.first,
        let raw = row.text("kind"), let kind = ProtocolIntent.Kind(rawValue: raw)
      else { throw ProjectionStore.failure() }
      return (kind, row.text("target").flatMap(UUID.init(uuidString:)), row.text("body"))
    }
  }

  /// An exact duplicate is a local read, even if the original command made the thread busy.
  /// Only a missing operation may proceed to the new-start check.
  package func storedProtocolOperation(
    _ state: ProtocolProjectionPrecondition, intent: ProtocolIntent, admission: ProtocolProjectionAdmission
  ) throws -> ProtocolOperationState? {
    try checkedOperation(state, intent: intent, admission: admission, insertIfMissing: false, resolution: nil)
  }

  package func protocolOperation(
    _ state: ProtocolProjectionPrecondition, intent: ProtocolIntent, admission: ProtocolProjectionAdmission,
    insertIfMissing: Bool = false, resolution: ProtocolResolution? = nil
  ) throws -> ProtocolOperationState {
    guard
      let result = try checkedOperation(
        state, intent: intent, admission: admission, insertIfMissing: insertIfMissing, resolution: resolution)
    else { throw ProjectionStore.failure() }
    return result
  }

  /// Same account fence and subscription as projection. Receipt lookup can race stream progress,
  /// so validate the epoch/coverage here without requiring the cursor to stand still.
  private func checkedOperation(
    _ state: ProtocolProjectionPrecondition, intent: ProtocolIntent, admission: ProtocolProjectionAdmission,
    insertIfMissing: Bool, resolution: ProtocolResolution?
  ) throws -> ProtocolOperationState? {
    try ProjectionStore.transaction(self, admission: admission) { c in
      let owner = state.owner
      try ProjectionStore.checkOwner(self, c, owner)
      let encoded = try ProjectionStore.coverage(
        c, owner: owner, epoch: state.epoch, coverage: state.coverage)
      _ = try ProjectionStore.state(
        c, owner: owner, epoch: state.epoch, coverage: state.coverage, encoded: encoded)
      guard intent.kind != .create,
        try c.execute(
          """
          SELECT 1 FROM public."protocolOperations"
          WHERE "threadId"=$1 AND kind='threads.create' AND status<>'created'
          """, [owner.threadId]
        ).rows.isEmpty
      else { throw ProjectionStore.failure() }
      return try operation(
        c, owner, state.epoch, intent, insertIfMissing: insertIfMissing, resolution: resolution)
    }
  }

  private func operation(
    _ c: PostgresConnection, _ owner: ProtocolProjectionOwner, _ epoch: ProtocolProjectionEpoch?,
    _ intent: ProtocolIntent, insertIfMissing: Bool, resolution: ProtocolResolution?
  ) throws -> ProtocolOperationState? {
    let expectations = try ProjectionStore.json([
      "epochKind": epoch?.kind, "epoch": epoch?.id, "created": owner.profileCreatedAt,
      "owner": try ProjectionStore.json(owner.binding),
    ])
    let bytes = ProjectionStore.framed([
      owner.connectionId, owner.threadId, owner.nativeThreadId, intent.kind.rawValue, intent.target ?? "",
      epoch?.kind ?? "", epoch?.id ?? "", try ProjectionStore.json(owner.binding), intent.normalized,
    ])
    let fingerprint = Data(SHA256.hash(data: bytes)).base64EncodedString()
    let fields: [String?] = [
      intent.id, owner.connectionId, owner.threadId, intent.kind.rawValue, owner.nativeThreadId,
      intent.target, intent.payload, expectations, fingerprint,
    ]
    let row = try c.execute(
      """
      SELECT status,"acceptedRunId","updatedAt",
        ("connectionId"=$2 AND "threadId"=$3 AND kind=$4 AND "operationThreadId"=$5
          AND "targetRunId" IS NOT DISTINCT FROM $6 AND payload=$7::jsonb
          AND expectations=$8::jsonb AND fingerprint=$9 AND "grantReferences"='[]'::jsonb) AS exact,
        ("createdAt"::timestamptz <= clock_timestamp()
          AND clock_timestamp() < "createdAt"::timestamptz + interval '604800 seconds'
          AND (kind<>'run.start' OR EXISTS (
            SELECT 1 FROM public.turns t WHERE t."threadId"=$3 AND t."operationId"=$1
              AND t.status='reconciling' AND t.submission='unknown' AND t."nativeTurnId" IS NULL
              AND NOT EXISTS (SELECT 1 FROM public."displayItems" d
                WHERE d."turnId"=t.id AND d.type='turnAbandoned')))) AS recent
      FROM public."protocolOperations" WHERE "operationId"=$1 FOR UPDATE
      """, fields
    ).rows.first
    guard let row else {
      guard resolution == nil else { throw ProjectionStore.failure() }
      guard insertIfMissing else { return nil }
      let stamp = try ProjectionStore.nextStamp(c, after: nil)
      // A crash anywhere after this commit is indistinguishable from a lost response.
      // Only the inserting call gets an initial dispatch. Nothing drains these rows on startup.
      try c.execute(
        """
        INSERT INTO public."protocolOperations"
          ("operationId","connectionId","threadId",kind,"operationThreadId","targetRunId",
           payload,expectations,fingerprint,"grantReferences",status,"createdAt","updatedAt")
        VALUES ($1,$2,$3,$4,$5,$6,$7::jsonb,$8::jsonb,$9,'[]','unknown',$10,$10)
        """, fields + [stamp])
      if intent.kind == .start {
        guard let epoch, let item = intent.optimistic,
          try c.execute(
            #"SELECT 1 FROM public.turns WHERE "threadId"=$1 AND status<>'terminal'"#, [owner.threadId]
          ).rows.isEmpty
        else { throw ProjectionStore.failure() }
        let turn = Turn(
          id: UUID().uuidString.lowercased(), threadId: owner.threadId, operationId: intent.id,
          status: .reconciling, submission: .unknown)
        try insert(c, "turns", turn)
        // Use the same canonical public message identity as a future stream echo.
        let segment = ProtocolProjectionSegment(
          namespace: [], nativeRunId: intent.id, facts: try ProtocolProjectionJSON(utf8: Data("{}".utf8)))
        let presentation = ProtocolProjectionPresentation(
          nativeItemId: item.message, role: .user, content: .text(item.text))
        _ = try ProjectionStore.savePresentation(
          c, owner, epoch, segment, presentation, turn.id, stamp, inserting: true)
      }
      return ProtocolOperationState(status: .unknown, run: nil, replayPermitted: false, inserted: true)
    }
    guard row.text("exact") == "t", let raw = row.text("status"),
      let status = ProtocolOperationState.Status(rawValue: raw)
    else { throw ProjectionStore.failure() }
    let prior = row.text("acceptedRunId")
    let current = ProtocolOperationState(
      status: status, run: prior, replayPermitted: row.text("recent") == "t", inserted: false)
    guard let resolution else { return current }
    if let prior, resolution.run != prior { throw ProjectionStore.failure() }
    switch status {
    case .unknown, .noMatch, .lookupRequired, .stopping, .uncertain, .waiting: break
    case .accepted where intent.kind == .inject || intent.kind == .start: break
    default: return current
    }
    let stamp = try ProjectionStore.nextStamp(c, after: row.text("updatedAt"))
    if intent.kind == .start, resolution.status == .notApplied {
      // A refused first dispatch is a failed, unsent message. Preserve its text and any newer draft.
      guard status == .unknown, prior == nil, resolution.run == nil else { throw ProjectionStore.failure() }
      let refused = try c.execute(
        """
        UPDATE public.turns SET status='terminal',outcome='failed',submission='prepared',"updatedAt"=$3
        WHERE "threadId"=$1 AND "operationId"=$2 AND status='reconciling'
          AND submission='unknown' AND "nativeTurnId" IS NULL
        """, [owner.threadId, intent.id, stamp])
      guard refused.affected == 1 else { throw ProjectionStore.failure() }
      if let refusal = resolution.refusal {
        try c.execute(
          """
          UPDATE public."displayItems" SET payload=payload || jsonb_build_object('sendFailure',$3::text)
          WHERE role='user' AND "threadId"=$1 AND "turnId"=(
            SELECT id FROM public.turns WHERE "threadId"=$1 AND "operationId"=$2)
          """, [owner.threadId, intent.id, refusal])
      }
    }
    if intent.kind == .start, prior == nil, let epoch, let run = resolution.run {
      try linkSubmission(c, owner, epoch, intent, run, resolution.root, stamp)
    }
    if (intent.kind == .stop || (intent.kind == .start && prior != nil)), let root = resolution.root,
      let epoch
    {
      try updateOperationTurn(c, owner, epoch, root, resolution.status, stamp)
    }
    try c.execute(
      """
      UPDATE public."protocolOperations" SET status=$2,"acceptedRunId"=$3,
        receipt=COALESCE($4::jsonb,receipt),"updatedAt"=$5 WHERE "operationId"=$1
      """, [intent.id, resolution.status.rawValue, resolution.run, resolution.receipt, stamp])
    return ProtocolOperationState(
      status: resolution.status, run: resolution.run,
      replayPermitted: current.replayPermitted && resolution.status != .notApplied, inserted: false)
  }

  private func linkSubmission(
    _ c: PostgresConnection, _ owner: ProtocolProjectionOwner, _ epoch: ProtocolProjectionEpoch,
    _ intent: ProtocolIntent, _ run: String, _ root: String?, _ stamp: String
  ) throws {
    let turn = try c.execute(
      """
      UPDATE public.turns SET submission='acknowledged',status='running',"nativeTurnId"=$3,"updatedAt"=$4
      WHERE "threadId"=$1 AND "operationId"=$2 AND submission='unknown' AND "nativeTurnId" IS NULL
        AND status='reconciling' RETURNING id
      """, [owner.threadId, intent.id, root ?? run, stamp])
    guard let local = turn.rows.first?.text("id") else { throw ProjectionStore.failure() }
    let linked = try c.execute(
      """
      INSERT INTO public."protocolRunSegments" AS s
        ("connectionId","threadId","identityEpochKind","identityEpochId",namespace,"nativeRunId",
         "rootRunId","localTurnId","submissionId",facts,"updatedAt")
      VALUES ($1,$2,$3,$4,'[]',$5,$6,$7,$8,'{}',$9)
      ON CONFLICT ("connectionId","threadId","identityEpochKind","identityEpochId",namespace,"nativeRunId")
      DO UPDATE SET "localTurnId"=$7,"submissionId"=$8,"rootRunId"=COALESCE(s."rootRunId",$6),"updatedAt"=$9
      WHERE (s."localTurnId" IS NULL OR s."localTurnId"=$7)
        AND (s."submissionId" IS NULL OR s."submissionId"=$8)
        AND (s."rootRunId" IS NULL OR s."rootRunId"=$6) AND s."predecessorRunId" IS NULL
      """, [owner.connectionId, owner.threadId, epoch.kind, epoch.id, run, root, local, intent.id, stamp])
    guard linked.affected == 1 else { throw ProjectionStore.failure() }
    // The stream can beat its receipt. Only attach items indexed by this exact root segment.
    try c.execute(
      """
      UPDATE public."displayItems" d SET "turnId"=$5
      WHERE d."threadId"=$1 AND d."turnId" IS NULL AND d.id=d."nativeItemId" AND d.id IN (
        SELECT jsonb_array_elements_text(facts->'projectedItems') FROM public."protocolRunSegments"
        WHERE "threadId"=$1 AND "identityEpochKind"=$2 AND "identityEpochId"=$3 AND namespace='[]'
          AND "nativeRunId"=$4 AND "localTurnId"=$5 AND facts->>'format'='projection-v1')
      """, [owner.threadId, epoch.kind, epoch.id, run, local])
  }

  private func updateOperationTurn(
    _ c: PostgresConnection, _ owner: ProtocolProjectionOwner, _ epoch: ProtocolProjectionEpoch,
    _ root: String,
    _ status: ProtocolOperationState.Status, _ stamp: String
  ) throws {
    let state: TurnStatus
    var outcome: TurnOutcome?
    switch status {
    case .completed: state = .terminal; outcome = .completed
    case .failed: state = .terminal; outcome = .failed
    case .stopped: state = .terminal; outcome = .cancelled
    case .waiting: state = .waitingForUser
    case .stopping: state = .stopping
    default: state = .reconciling
    }
    // A permission lookup can finish after the answer committed or the observer
    // advanced. Only an outstanding prompt can put this turn back into waiting.
    try c.execute(
      """
      UPDATE public.turns SET status=$3,outcome=$4,"updatedAt"=$5
      WHERE "threadId"=$1 AND "nativeTurnId"=$2 AND status<>'terminal'
        AND ($3<>'waiting_for_user' OR (status<>'stopping' AND EXISTS (
          SELECT 1 FROM public."runtimeRequests" WHERE "threadId"=$1 AND state='pending')))
        AND id IN (SELECT "localTurnId" FROM public."protocolRunSegments"
          WHERE "threadId"=$1 AND "identityEpochKind"=$6 AND "identityEpochId"=$7
            AND namespace='[]' AND "nativeRunId"=$2)
      """, [owner.threadId, root, state.rawValue, outcome?.rawValue, stamp, epoch.kind, epoch.id])
  }
}
