import Foundation
import WorkspaceProtocol

/// Captured before the authorized GET. A stream commit, another hydration, archive replacement
/// or a deleted Thread invalidates the response before it can change the visible projection.
package struct ProtocolRecoveryFence: Sendable {
  package let owner: ProtocolProjectionOwner
  package let localEpoch: String?
  package let revision: String?
  fileprivate let generation: String?
  fileprivate let requests: [String: String]

  /// An uninterrupted set keeps its local reference across restarts. A withdrawn set that
  /// later returns gets a new reference so delayed taps cannot address it.
  package func promptID(for fingerprint: String) -> String {
    requests[fingerprint] ?? "protocol.prompt." + fingerprint + "." + UUID().uuidString.lowercased()
  }
}

package struct ProtocolHistoryPage: Sendable {
  let anchor: String
  let revision: String
  let before: String?
  let next: String?
  let image: String
  let messages: [ProtocolProjectionPresentation]
  let coversMessages: Bool

  package init(
    anchor: String, revision: String, before: String?, next: String?, image: Data,
    messages: [ProtocolProjectionPresentation], coversMessages: Bool = true
  ) {
    self.anchor = anchor
    self.revision = revision
    self.before = before
    self.next = next
    self.image = String(decoding: image, as: UTF8.self)
    self.messages = messages
    self.coversMessages = coversMessages
  }
}

extension WorkspaceDatabase {
  package func protocolRecoveryFence(
    profile: Connection, threadId: String, admission: ProtocolProjectionAdmission,
    expected: ProtocolProjectionPrecondition? = nil
  ) throws -> ProtocolRecoveryFence {
    try ProjectionStore.transaction(self, admission: admission) { c in
      try ProjectionStore.text(threadId)
      let owner = try ProjectionStore.owner(self, c, connectionId: profile.id, threadId: threadId)
      guard ProjectionStore.equal(owner.profileCreatedAt, profile.createdAt),
        zip(owner.binding, ProjectionStore.profileBinding(profile)).allSatisfy({
          ProjectionStore.equal($0.0, $0.1)
        })
      else { throw ProjectionStore.failure() }
      if let expected {
        try ProjectionStore.checkOwner(self, c, expected.owner)
        let encoded = try ProjectionStore.coverage(
          c, owner: owner, epoch: expected.epoch, coverage: expected.coverage)
        _ = try ProjectionStore.state(
          c, owner: owner, epoch: expected.epoch, coverage: expected.coverage, encoded: encoded)
      }
      let row = try ProjectionStore.subscription(c, threadId: threadId)
      if let row {
        guard ProjectionStore.equal(row.text("nativeThreadId"), owner.nativeThreadId),
          ProjectionStore.equal(row.text("connectionId"), owner.connectionId),
          try c.execute(
            """
            SELECT 1 FROM public."protocolSubscriptions"
            WHERE "threadId"=$1 AND coverage->'owner'=$2::jsonb
            """, [threadId, try ProjectionStore.json(owner.binding)]
          ).rows.count == 1
        else { throw ProjectionStore.failure() }
      }
      var requests: [String: String] = [:]
      for row in try c.execute(
        """
        SELECT id FROM public."runtimeRequests" WHERE "threadId"=$1
          AND state IN ('pending','resolved') AND id LIKE 'protocol.prompt.%'
        """, [threadId]
      ).rows {
        guard let id = row.text("id") else { throw ProjectionStore.failure() }
        let parts = id.split(separator: ".")
        if parts.count == 4 { requests[String(parts[2])] = id }
      }
      return ProtocolRecoveryFence(
        owner: owner, localEpoch: row?.text("localObservationEpoch"),
        revision: row?.text("updatedAt"), generation: row?.text("generation"), requests: requests)
    }
  }

  package func installProtocolRecovery(
    _ fence: ProtocolRecoveryFence, admission: ProtocolProjectionAdmission, epoch: ProtocolProjectionEpoch,
    coverage: ProtocolProjectionCoverage, through: UInt64, page: ProtocolHistoryPage,
    segments: [ProtocolProjectionSegment], prompts: [ProtocolPrompt], runningRoot: String?,
    effectsUncertain: Bool
  ) throws -> ProtocolProjectionPrecondition {
    try ProjectionStore.transaction(self, admission: admission) { c in
      let owner = fence.owner
      try ProjectionStore.checkOwner(self, c, owner)
      let prior = try ProjectionStore.subscription(c, threadId: owner.threadId)
      guard ProjectionStore.equal(prior?.text("updatedAt"), fence.revision),
        ProjectionStore.equal(prior?.text("generation"), fence.generation),
        ProjectionStore.equal(prior?.text("localObservationEpoch"), fence.localEpoch),
        through <= ProjectionStore.maximumSequence, epoch.kind == "b4" || through == 0, page.before == nil
      else { throw ProjectionStore.failure() }
      let same = ProjectionStore.equal(fence.generation ?? fence.localEpoch, epoch.id)
      if same, let seq = prior?.text("appliedSeq") {
        guard let previous = UInt64(seq), through >= previous else { throw ProjectionStore.failure() }
      }
      let encoded = try ProjectionStore.coverage(c, owner: owner, epoch: epoch, coverage: coverage)
      let stamp = try ProjectionStore.nextStamp(c, after: fence.revision)
      // Only an authorized replacement image defines coverage. A custom notification may
      // already be behind H or unrecognized, so it never authorizes a destructive reset.
      let visible = try recoveryIDs(owner, epoch, page)
      if page.coversMessages || !same {
        // The watermark may advance without changing ancestry. Keep previously loaded pages
        // when the anchor is intact and the new head proves continuity with the old checkpoint.
        let lineage = try c.execute(
          """
          SELECT 1 FROM public."protocolHistoryAnchors" h
          WHERE "threadId"=$1 AND generation=$2 AND anchor=$3
            AND (revision=$4 OR h.coverage #>> '{snapshot,checkpoint,checkpoint_id}' IN
              ($5::jsonb #>> '{checkpoint,checkpoint_id}', $5::jsonb #>> '{checkpoint,parent_checkpoint_id}'))
          """, [owner.threadId, epoch.id, page.anchor, page.revision, page.image])
        let resetPages = page.next == nil || lineage.rows.isEmpty ? "true" : "false"
        try c.execute(
          """
          DELETE FROM public."displayItems" d USING public."protocolHistoryAnchors" h
          WHERE d."threadId"=$1 AND h."threadId"=$1 AND d.id=d."nativeItemId" AND d.id LIKE 'protocol.v1.%'
            AND NOT ($2::jsonb ? d.id)
            AND (h.coverage->'visible' ? d.id OR
              ((h.generation<>$3 OR h.anchor<>$4 OR $5::boolean)
                AND h.coverage->'older' ? d.id))
            AND NOT EXISTS (SELECT 1 FROM public.turns t
              WHERE t.id=d."turnId" AND t.submission<>'acknowledged')
          """, [owner.threadId, visible, epoch.id, page.anchor, resetPages])
        try c.execute(
          """
          DELETE FROM public."protocolHistoryAnchors" WHERE "threadId"=$1
            AND (generation<>$2 OR anchor<>$3 OR $4::boolean)
          """, [owner.threadId, epoch.id, page.anchor, resetPages])
      }
      var linked = Set<Data>()
      for segment in segments {
        try ProjectionStore.validate(c, segment, coverage)
        let local = try ProjectionStore.saveSegment(c, owner, epoch, segment, stamp, indexItems: true)
        for item in segment.presentation {
          let key = ProjectionStore.identity(owner, epoch, segment, item: item.nativeItemId)
          guard linked.insert(key).inserted else { throw ProjectionStore.failure() }
          _ = try ProjectionStore.savePresentation(c, owner, epoch, segment, item, local, stamp)
        }
      }
      try saveRecoveryMessages(c, owner, epoch, page, stamp, excluding: linked)
      if epoch.kind == "b4" {
        try saveEffectsWarning(c, owner.threadId, effectsUncertain, stamp)
      }
      try saveProtocolPrompts(c, owner, prompts, stamp)
      if let runningRoot {
        try resumeProtocolTurn(c, owner, epoch, runningRoot, stamp)
      }
      try refuseGrantEchoes(c, owner, page, prompts)
      try ProjectionStore.text(page.anchor)
      try ProjectionStore.text(page.revision)
      if let next = page.next { try ProjectionStore.text(next) }
      try c.execute(
        """
        INSERT INTO public."protocolHistoryAnchors" AS h
          ("threadId",generation,anchor,"connectionId",coverage,revision,"nextBefore","updatedAt")
        VALUES ($1,$2,$3,$4,jsonb_build_object('snapshot',$5::jsonb,'pages','[]'::jsonb,
          'visible',$9::jsonb,'older','[]'::jsonb),$6,$7,$8)
        ON CONFLICT ("threadId",generation,anchor) DO UPDATE SET
          coverage=h.coverage || jsonb_build_object('snapshot',$5::jsonb,
            'visible',CASE WHEN $10::boolean THEN $9::jsonb ELSE h.coverage->'visible' END,
            'pages',CASE WHEN h.revision=$6 THEN h.coverage->'pages' ELSE '[]'::jsonb END),
          "nextBefore"=CASE WHEN h.revision=$6 THEN h."nextBefore" ELSE $7 END,
          revision=$6,"updatedAt"=$8
        """,
        [
          owner.threadId, epoch.id, page.anchor, owner.connectionId, page.image, page.revision, page.next,
          stamp, visible, page.coversMessages ? "true" : "false",
        ])
      // H=0 is an empty journal. The subscription has no fabricated event identity for it.
      let event = through == 0 ? nil : "b4e1.\(epoch.id).\(through)"
      try c.execute(
        """
        INSERT INTO public."protocolSubscriptions"
          ("threadId","connectionId","nativeThreadId",generation,"localObservationEpoch",channels,
           namespaces,coverage,"appliedEventId","appliedSeq","updatedAt")
        VALUES ($1,$2,$3,$4,$5,$6::jsonb,$7::jsonb,$8::jsonb,$9,$10::bigint,$11)
        ON CONFLICT ("threadId") DO UPDATE SET generation=$4,"localObservationEpoch"=$5,
          channels=$6::jsonb,namespaces=$7::jsonb,coverage=$8::jsonb,
          "appliedEventId"=$9,"appliedSeq"=$10::bigint,"updatedAt"=$11
        """,
        [
          owner.threadId, owner.connectionId, owner.nativeThreadId, epoch.kind == "b4" ? epoch.id : nil,
          epoch.kind == "local" ? epoch.id : nil, encoded.channels, encoded.namespaces, encoded.binding,
          event, through == 0 ? nil : String(through), stamp,
        ])
      return try ProjectionStore.state(c, owner: owner, epoch: epoch, coverage: coverage, encoded: encoded)
    }
  }

  func requireRecovery(
    _ c: PostgresConnection, _ state: ProtocolProjectionPrecondition
  ) throws {
    try ProjectionStore.checkOwner(self, c, state.owner)
    let encoded = try ProjectionStore.coverage(
      c, owner: state.owner, epoch: state.epoch, coverage: state.coverage)
    let now = try ProjectionStore.state(
      c, owner: state.owner, epoch: state.epoch, coverage: state.coverage, encoded: encoded)
    guard now.revision == state.revision else { throw ProjectionStore.failure() }
  }

  package func requireRecovery(
    _ state: ProtocolProjectionPrecondition, admission: ProtocolProjectionAdmission
  ) throws {
    try ProjectionStore.transaction(self, admission: admission) { try requireRecovery($0, state) }
  }

  package func protocolHistoryCursor(
    _ state: ProtocolProjectionPrecondition, admission: ProtocolProjectionAdmission, anchor: String
  ) throws -> String? {
    try ProjectionStore.transaction(self, admission: admission) { c in
      try requireRecovery(c, state)
      guard
        let row = try c.execute(
          """
          SELECT "nextBefore" FROM public."protocolHistoryAnchors"
          WHERE "threadId"=$1 AND generation=$2 AND anchor=$3
          """, [state.owner.threadId, state.epoch.id, anchor]
        ).rows.first
      else { throw ProjectionStore.failure() }
      return row.text("nextBefore")
    }
  }

  package func appendProtocolHistory(
    _ state: ProtocolProjectionPrecondition, admission: ProtocolProjectionAdmission, page: ProtocolHistoryPage
  ) throws {
    try ProjectionStore.transaction(self, admission: admission) { c in
      try requireRecovery(c, state)
      guard let before = page.before, !ProjectionStore.equal(before, page.next) else {
        throw ProjectionStore.failure()
      }
      let stamp = try ProjectionStore.nextStamp(c, after: state.revision)
      let written = try c.execute(
        """
        UPDATE public."protocolHistoryAnchors"
        SET coverage=coverage || jsonb_build_object(
          'pages',(coverage->'pages') || jsonb_build_array($6::jsonb),
          'older',(coverage->'older') || $9::jsonb),
          "nextBefore"=$7,"updatedAt"=$8
        WHERE "threadId"=$1 AND generation=$2 AND anchor=$3 AND revision=$4 AND "nextBefore"=$5
        """,
        [
          state.owner.threadId, state.epoch.id, page.anchor, page.revision, before, page.image, page.next,
          stamp, try recoveryIDs(state.owner, state.epoch, page),
        ])
      guard written.affected == 1 else { throw ProjectionStore.failure() }
      try refuseGrantEchoes(c, state.owner, page, [])
      try saveRecoveryMessages(c, state.owner, state.epoch, page, stamp, excluding: [])
    }
  }

  /// Takes the live flag (`DisplayItem.liveKey`) back from the B4 replies that hold it, in one thread or in
  /// all, and answers how many rows changed. Nothing else of a reply changes, `partial` included.
  package func clearLiveReplies(threadId: String? = nil) throws -> Int {
    try write { c in
      try c.execute(
        """
        UPDATE public."displayItems" SET payload=payload-$1::text
        WHERE id LIKE 'protocol.v1.%' AND payload ? $1::text AND ($2::text IS NULL OR "threadId"=$2::text)
        """, [DisplayItem.liveKey, threadId]
      ).affected
    }
  }

  private func refuseGrantEchoes(
    _ c: PostgresConnection, _ owner: ProtocolProjectionOwner, _ page: ProtocolHistoryPage,
    _ prompts: [ProtocolPrompt]
  ) throws {
    guard owner.peerProfile == "b4" else { return }
    var fields = prompts.flatMap { [$0.label, $0.detail] }
    for message in page.messages {
      fields.append(message.nativeItemId)
      switch message.content {
      case .text(let body), .tool(let body, _): fields.append(body)
      case .unknown: break
      }
    }
    let binding = ProtocolGrantSecretStore.Owner(connectionId: owner.connectionId, threadId: owner.threadId)
    try ProtocolGrantSecretStore.borrow(c, owner: binding) { try $0.refuseEchoes(in: fields) }
  }

  /// A worker can report uncertain effects without producing a message. Keep one local
  /// warning per thread, independent of upstream message IDs, until a fresh image clears it.
  private func saveEffectsWarning(
    _ c: PostgresConnection, _ thread: String, _ uncertain: Bool, _ stamp: String
  ) throws {
    let id = "protocol.effects." + Data(thread.utf8).base64EncodedString()
    if uncertain {
      try c.execute(
        """
        INSERT INTO public."displayItems" (id,"threadId",role,type,payload,sequence,provenance,"createdAt")
        SELECT $1,$2,'system','protocolEffects',
          '{"text":"External effects are uncertain. Check what happened before trying again."}'::jsonb,
          COALESCE(MAX(sequence),-1)+1,'snapshot',$3
        FROM public."displayItems" WHERE "threadId"=$2
        ON CONFLICT (id) DO NOTHING
        """, [id, thread, stamp])
    } else {
      try c.execute(
        """
        DELETE FROM public."displayItems" WHERE id=$1 AND "threadId"=$2
          AND role='system' AND type='protocolEffects' AND "nativeItemId" IS NULL
        """, [id, thread])
    }
  }

  private func recoveryIDs(
    _ owner: ProtocolProjectionOwner, _ epoch: ProtocolProjectionEpoch, _ page: ProtocolHistoryPage
  ) throws -> String {
    let container = ProtocolProjectionSegment(
      namespace: [], nativeRunId: "", facts: try ProtocolProjectionJSON(utf8: Data("{}".utf8)))
    return try ProjectionStore.json(
      page.messages.map { item in
        let key = ProjectionStore.identity(owner, epoch, container, item: item.nativeItemId)
        return "protocol.v1." + key.base64EncodedString()
      })
  }

  private func saveRecoveryMessages(
    _ c: PostgresConnection, _ owner: ProtocolProjectionOwner, _ epoch: ProtocolProjectionEpoch,
    _ page: ProtocolHistoryPage, _ stamp: String, excluding: Set<Data>
  ) throws {
    // Message identity is independent of Run. A standard message without a Run link is never
    // attached to whichever turn happens to be active.
    let container = ProtocolProjectionSegment(
      namespace: [], nativeRunId: "", facts: try ProtocolProjectionJSON(utf8: Data("{}".utf8)))
    var seen = Set<Data>()
    var inserted: [String] = []
    for item in page.messages {
      try ProjectionStore.text(item.nativeItemId)
      let key = ProjectionStore.identity(owner, epoch, container, item: item.nativeItemId)
      guard !excluding.contains(key), seen.insert(key).inserted else { continue }
      if page.before != nil {
        let id = "protocol.v1." + key.base64EncodedString()
        if try c.execute(#"SELECT 1 FROM public."displayItems" WHERE id=$1"#, [id]).rows.first != nil {
          continue
        }
      }
      let saved = try ProjectionStore.savePresentation(c, owner, epoch, container, item, nil, stamp)
      inserted.append(saved)
    }
    guard page.before != nil, !inserted.isEmpty else { return }
    try c.execute(
      """
      WITH page AS (SELECT value,ordinality FROM jsonb_array_elements_text($2::jsonb) WITH ORDINALITY),
        base AS (SELECT MIN(sequence) AS first FROM public."displayItems" WHERE "threadId"=$1)
      UPDATE public."displayItems" d SET sequence=base.first-$3::integer+page.ordinality-1,provenance='snapshot'
      FROM page,base WHERE d.id=page.value AND d."threadId"=$1
      """, [owner.threadId, try ProjectionStore.json(inserted), String(inserted.count)])
  }
}
