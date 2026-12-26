import Foundation
import WorkspacePlatform
import WorkspaceProtocol

/// Owner-only input. Only the restricted presentation is written to runtimeRequests.
package struct ProtocolPrompt: Sendable, CustomReflectable {
  package let id: String
  let pause: String
  let namespace: [String]
  let interrupt: String
  let proposal: String
  let run: String
  let root: String
  let choices: [String]
  let label: String
  let detail: String
  let grant: String?
  let expired: Bool
  let expiresAt: String?
  package var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }

  package init(
    id: String, pause: String, namespace: [String], interrupt: String, proposal: String,
    run: String, root: String, choices: [String], label: String, detail: String, grant: String?,
    expired: Bool = false, expiresAt: String? = nil
  ) {
    self.id = id
    self.pause = pause
    self.namespace = namespace
    self.interrupt = interrupt
    self.proposal = proposal
    self.run = run
    self.root = root
    self.choices = choices
    self.label = label
    self.detail = detail
    self.grant = grant
    self.expired = expired
    self.expiresAt = expiresAt
  }

  func key(_ thread: String) throws -> [String] {
    [thread, pause, try ProjectionStore.json(namespace), interrupt, proposal]
  }
}

extension WorkspaceDatabase {
  private static let promptKey = """
    "threadId"=$1 AND "pausedGeneration"=$2 AND namespace=$3::jsonb AND "interruptId"=$4 AND "proposalHash"=$5
    """

  func saveProtocolPrompts(
    _ c: PostgresConnection, _ owner: ProtocolProjectionOwner, _ prompts: [ProtocolPrompt], _ stamp: String
  ) throws {
    let thread = owner.threadId
    let ids = prompts.map(\.id)
    guard Set(ids).count == ids.count else { throw ProjectionStore.failure() }
    if owner.peerProfile == "agentProtocol" {
      for item in prompts {
        try c.execute(
          """
          INSERT INTO public."runtimeRequests"
            (id,"nativeRequestId","threadId","adapterGeneration",kind,state,payload,"createdAt","updatedAt")
          VALUES ($1,$1,$2,0,'unknown','pending','{"kind":"Unsupported request","allowedDecisions":[]}',$3,$3)
          ON CONFLICT DO NOTHING
          """, [item.id, thread, stamp])
      }
      return
    }
    let active = try ProjectionStore.json(ids)
    try c.execute(
      """
      UPDATE public."runtimeRequests" SET state='expired',"updatedAt"=$3
      WHERE "threadId"=$1 AND state='pending' AND id LIKE 'protocol.prompt.%'
        AND NOT ($2::jsonb ? id)
      """, [thread, active, stamp])
    try c.execute(
      """
      DELETE FROM public."protocolPromptAnswers" WHERE "threadId"=$1 AND status='draft'
        AND NOT ($2::jsonb ? (answer->>'id'))
      """, [thread, active])
    try c.execute(
      """
      UPDATE public."protocolGrants" SET disposition='superseded',"updatedAt"=$2
      WHERE "threadId"=$1 AND disposition='pending'
      """, [thread, stamp])
    let binding = ProtocolGrantSecretStore.Owner(connectionId: owner.connectionId, threadId: thread)
    try ProtocolGrantSecretStore.borrow(c, owner: binding) { secrets in
      for item in prompts {
        for value in [item.pause, item.interrupt, item.proposal] { try ProjectionStore.text(value) }
        let key = try item.key(thread)
        var reference: String?
        if let grant = item.grant {
          let old = try c.execute(
            #"SELECT "grantReference" FROM public."protocolGrants" WHERE "# + Self.promptKey, key
          ).rows.first?.text("grantReference")
          if let old, let ref = SecretRef(rawValue: old),
            ProjectionStore.equal(try secrets.read(ref), grant)
          {
            reference = old
          } else {
            let ref = SecretRef.make()
            try secrets.put(grant, reference: ref)
            reference = ref.rawValue
          }
        }
        try c.execute(
          """
          INSERT INTO public."protocolGrants"
            ("threadId","pausedGeneration",namespace,"interruptId","proposalHash","connectionId",
             "grantReference",disposition,"updatedAt")
          VALUES ($1,$2,$3::jsonb,$4,$5,$6,$7,'pending',$8)
          ON CONFLICT ("threadId","pausedGeneration",namespace,"interruptId","proposalHash")
          DO UPDATE SET "grantReference"=$7,disposition='pending',"updatedAt"=$8
          """, key + [owner.connectionId, reference, stamp])
        var payload: [String: JSONValue] = [
          "kind": .string(item.label), "detail": .string(item.detail),
          "allowedDecisions": .array(item.choices.map(JSONValue.string)),
          "allowAlways": .bool(item.choices.contains("always")),
          "expired": .bool(item.expired), "expiresAt": item.expiresAt.map(JSONValue.string) ?? .null,
        ]
        // An answer under this key, a draft or one already sent, refuses every other (`claimProtocolAnswer`).
        let answered = try c.execute(
          #"SELECT 1 FROM public."protocolPromptAnswers" WHERE "# + Self.promptKey, key
        ).rows
        if !answered.isEmpty { payload[RuntimeRequest.answerKeptKey] = true }
        let kind: RuntimeRequestKind = item.choices.isEmpty ? .unknown : .toolPermission
        try c.execute(
          """
          INSERT INTO public."runtimeRequests" AS r
            (id,"nativeRequestId","threadId","adapterGeneration",kind,state,payload,"createdAt","updatedAt")
          VALUES ($1,$1,$2,0,$3,'pending',$4::jsonb,$5,$5)
          ON CONFLICT (id) DO UPDATE SET payload=EXCLUDED.payload,kind=$3,"updatedAt"=$5
            WHERE r."threadId"=$2 AND r.state='pending' AND r.payload IS DISTINCT FROM EXCLUDED.payload
          """, [item.id, thread, kind.rawValue, try ProjectionStore.json(JSONValue.object(payload)), stamp])
      }
    }
  }

  /// The same native transaction wins the last choice and claims the complete set. A competing
  /// phone or Mac can neither replace a choice nor issue another command after an uncertain reply.
  package func claimProtocolAnswer<Command>(
    _ state: ProtocolProjectionPrecondition, admission: ProtocolProjectionAdmission,
    prompts: [ProtocolPrompt], request: String, decision: String, operation: UUID,
    build: ([String]) throws -> Command
  ) throws -> Command? {
    try ProjectionStore.transaction(self, admission: admission) { c in
      try requireRecovery(c, state)
      let owner = state.owner
      let thread = owner.threadId
      guard case .b4(let generation) = state.epoch, let first = prompts.first,
        let selected = prompts.first(where: { $0.id == request }), selected.choices.contains(decision)
      else { throw ProjectionStore.failure() }
      let stamp = try ProjectionStore.nextStamp(c, after: state.revision)
      let choice = try ProjectionStore.json(["id": request, "decision": decision])
      let inserted = try c.execute(
        """
        INSERT INTO public."protocolPromptAnswers"
          ("threadId","pausedGeneration",namespace,"interruptId","proposalHash","connectionId",answer,status,"updatedAt")
        VALUES ($1,$2,$3::jsonb,$4,$5,$6,$7::jsonb,'draft',$8) ON CONFLICT DO NOTHING
        """, try selected.key(thread) + [owner.connectionId, choice, stamp])
      guard inserted.affected == 1 else { throw ProjectionStore.failure() }
      // The row says so in the same transaction, so every surface learns that the prompt takes no other
      // answer: the Mac's brief and, since the payload syncs, the phone's.
      let marked = try c.execute(
        """
        UPDATE public."runtimeRequests" SET payload=payload || $3::jsonb,"updatedAt"=$4
        WHERE id=$1 AND "threadId"=$2 AND state='pending'
        """, [request, thread, try ProjectionStore.json([RuntimeRequest.answerKeptKey: true]), stamp])
      guard marked.affected == 1 else { throw ProjectionStore.failure() }
      var answers: [String] = []
      var references: [String] = []
      for prompt in prompts {
        let key = try prompt.key(thread)
        guard prompt.pause == first.pause, prompt.run == first.run, prompt.root == first.root,
          let proof = try c.execute(
            """
            SELECT "grantReference" FROM public."protocolGrants"
            WHERE \(Self.promptKey) AND disposition='pending'
              AND EXISTS (SELECT 1 FROM public."runtimeRequests" WHERE id=$6 AND "threadId"=$1 AND state='pending')
            """, key + [prompt.id]
          ).rows.first
        else { throw ProjectionStore.failure() }
        if let reference = proof.text("grantReference") { references.append(reference) }
        let answer = try c.execute(
          """
          SELECT answer->>'decision' AS choice FROM public."protocolPromptAnswers"
          WHERE \(Self.promptKey) AND status='draft' AND answer->>'id'=$6
          """, key + [prompt.id]
        ).rows.first?.text("choice")
        if let answer {
          guard prompt.choices.contains(answer) else { throw ProjectionStore.failure() }
          answers.append(answer)
        }
      }
      guard answers.count == prompts.count else { return nil }
      // Reject an expired or otherwise invalid batch before any claim can commit.
      let command = try build(answers)
      let id = operation.uuidString.lowercased()
      let pairs = Dictionary(uniqueKeysWithValues: zip(prompts.map(\.id), answers))
      let payload = try ProjectionStore.json(pairs)
      let expected = try ProjectionStore.json([
        "generation": generation, "pausedGeneration": first.pause, "turn": first.root,
      ])
      let claimed = try c.execute(
        """
        UPDATE public."protocolPromptAnswers" SET status=$2,"updatedAt"=$3
        WHERE "threadId"=$1 AND status='draft' AND $4::jsonb ? (answer->>'id')
        """, [thread, id, stamp, payload])
      guard claimed.affected == answers.count else { throw ProjectionStore.failure() }
      try c.execute(
        """
        INSERT INTO public."protocolOperations"
          ("operationId","connectionId","threadId",kind,"operationThreadId","targetRunId",
           payload,expectations,fingerprint,"grantReferences",status,"createdAt","updatedAt")
        VALUES ($1,$2,$3,'input.respond',$4,$5,$6::jsonb,$7::jsonb,encode(sha256(convert_to(
          jsonb_build_array($4::text,$5::text,$6::jsonb,$7::jsonb)::text,'UTF8')),'hex'),
          $8::jsonb,'unknown',$9,$9)
        """,
        [
          id, owner.connectionId, thread, owner.nativeThreadId, first.run, payload, expected,
          try ProjectionStore.json(references), stamp,
        ])
      return command
    }
  }

  /// Reopening a thread recovers outstanding receipt selectors without replaying commands.
  package func unresolvedProtocolAnswers(
    _ state: ProtocolProjectionPrecondition, admission: ProtocolProjectionAdmission
  ) throws -> [UUID] {
    try ProjectionStore.transaction(self, admission: admission) { c in
      try requireRecovery(c, state)
      return try c.execute(
        """
        SELECT "operationId" FROM public."protocolOperations"
        WHERE "connectionId"=$1 AND "threadId"=$2 AND "operationThreadId"=$3
          AND kind='input.respond' AND status='unknown' AND expectations->>'generation'=$4
        ORDER BY "createdAt"
        """, [state.owner.connectionId, state.owner.threadId, state.owner.nativeThreadId, state.epoch.id]
      ).rows.compactMap { $0.text("operationId").flatMap(UUID.init(uuidString:)) }
    }
  }

  package func protocolAnswerTarget(
    _ state: ProtocolProjectionPrecondition, admission: ProtocolProjectionAdmission, operation: UUID
  ) throws -> (run: UUID, root: UUID) {
    try ProjectionStore.transaction(self, admission: admission) { c in
      try requireRecovery(c, state)
      guard
        let row = try c.execute(
          """
          SELECT "targetRunId",expectations->>'turn' AS root FROM public."protocolOperations"
          WHERE "operationId"=$1 AND "connectionId"=$2 AND "threadId"=$3 AND "operationThreadId"=$4
            AND kind='input.respond' AND status='unknown' AND expectations->>'generation'=$5
          """,
          [
            operation.uuidString.lowercased(), state.owner.connectionId, state.owner.threadId,
            state.owner.nativeThreadId, state.epoch.id,
          ]
        ).rows.first,
        let run = row.text("targetRunId").flatMap(UUID.init(uuidString:)),
        let root = row.text("root").flatMap(UUID.init(uuidString:))
      else { throw ProjectionStore.failure() }
      return (run, root)
    }
  }

  package func commitProtocolAnswer(
    _ state: ProtocolProjectionPrecondition, admission: ProtocolProjectionAdmission, operation: UUID,
    run: UUID, root: UUID, receipt: Data
  ) throws {
    try ProjectionStore.transaction(self, admission: admission) { c in
      try requireRecovery(c, state)
      let id = operation.uuidString.lowercased()
      let stamp = try ProjectionStore.nextStamp(c, after: state.revision)
      let result = try c.execute(
        """
        UPDATE public."protocolOperations" SET status='accepted',"acceptedRunId"=$4,receipt=$5::jsonb,"updatedAt"=$6
        WHERE "operationId"=$1 AND "threadId"=$2 AND expectations->>'generation'=$3
          AND expectations->>'turn'=$7 AND kind='input.respond' AND status='unknown'
        RETURNING payload
        """,
        [
          id, state.owner.threadId, state.epoch.id, run.uuidString.lowercased(),
          String(decoding: receipt, as: UTF8.self), stamp, root.uuidString.lowercased(),
        ])
      guard let payload = result.rows.first?.text("payload") else { throw ProjectionStore.failure() }
      try c.execute(
        """
        UPDATE public."protocolGrants" g SET disposition='resolved',"updatedAt"=$3
        FROM public."protocolPromptAnswers" a WHERE a."threadId"=$1 AND a.status=$2
          AND (g."threadId",g."pausedGeneration",g.namespace,g."interruptId",g."proposalHash")
            = (a."threadId",a."pausedGeneration",a.namespace,a."interruptId",a."proposalHash")
        """, [state.owner.threadId, id, stamp])
      let resolved = try c.execute(
        """
        UPDATE public."runtimeRequests" SET state='resolved',"updatedAt"=$3
          WHERE "threadId"=$1 AND state='pending' AND $2::jsonb ? id
        """, [state.owner.threadId, payload, stamp])
      if resolved.affected > 0 {
        try resumeProtocolTurn(c, state.owner, state.epoch, root.uuidString.lowercased(), stamp)
      }
    }
  }

  /// A confirmed answer and an observed continuation can arrive in either order.
  /// Neither may acknowledge a start, undo Stop or hide a newer permission batch.
  func resumeProtocolTurn(
    _ c: PostgresConnection, _ owner: ProtocolProjectionOwner, _ epoch: ProtocolProjectionEpoch,
    _ root: String, _ stamp: String
  ) throws {
    guard case .b4(let generation) = epoch else { return }
    try c.execute(
      """
      UPDATE public.turns SET status='running',"updatedAt"=$4
      WHERE "threadId"=$1 AND "nativeTurnId"=$2 AND status='waiting_for_user' AND submission='acknowledged'
        AND id IN (SELECT "localTurnId" FROM public."protocolRunSegments"
          WHERE "threadId"=$1 AND "identityEpochKind"='b4' AND "identityEpochId"=$3
            AND namespace='[]' AND "nativeRunId"=$2)
        AND NOT EXISTS (SELECT 1 FROM public."runtimeRequests" WHERE "threadId"=$1 AND state='pending')
      """, [owner.threadId, root, generation, stamp])
  }
}
