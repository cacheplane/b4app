import Foundation
import Testing
import WorkspaceProtocol

@testable import Coordinator
@testable import WorkspaceStorage

/// Uses the account suite's existing linked scope, including its verified hub credential.
enum ProtocolProjectionChecks {
  private static let generation = "7d650ba2-7c87-4d16-93f0-eb690a29a550"

  struct Committed: Sendable {
    let projection: StagedProtocolProjection
    let owner: ProtocolProjectionOwner
    let epoch: ProtocolProjectionEpoch
    let coverage: ProtocolProjectionCoverage
    let next: ProtocolProjectionPosition

    func stored(in database: WorkspaceDatabase) throws -> ProtocolProjectionPrecondition {
      try database.protocolProjectionState(owner: owner, epoch: epoch, coverage: coverage)
    }
  }

  private static func profile(_ id: String, auth: ConnectionAuthMode?) -> Connection {
    Connection(
      id: id, kind: .agentProtocol, label: "Projection", target: "https://example.invalid",
      nativeScope: #"["agent-protocol-v1","b4","https://example.invalid"]"#,
      peerProfile: .b4, agentId: "fixture", authMode: auth)
  }

  private static func coverage() throws -> ProtocolProjectionCoverage {
    ProtocolProjectionCoverage(
      channels: ["messages"], namespaces: [[]],
      descriptor: try ProtocolProjectionJSON(utf8: Data(#"{"mode":"full"}"#.utf8)))
  }

  static func verifyAdmission(in scope: AccountScope) async throws {
    let db = scope.database
    let sessions = scope.sessions
    let owner = scope.account.deviceId
    var imported = profile("imported", auth: .some(.none))
    imported.ownerDeviceId = owner
    _ = try db.insertConnection(imported)
    let thread = try db.insertThread(
      ConversationThread(
        id: "imported-thread", connectionId: imported.id, nativeThreadId: "native",
        nativeScope: try #require(imported.nativeScope)))
    await #expect(throws: WorkspaceError.self) {
      try await sessions.prepareStagedProtocolProjection(
        connectionId: "imported", threadId: thread.id, epoch: .b4(generation), coverage: coverage())
    }
    await #expect(throws: WorkspaceError.self) {
      try await sessions.insertStagedProtocolProfile(profile("absent-auth", auth: nil))
    }
    var malformed = profile("malformed-auth", auth: .some(.none))
    malformed.authReference = "secret:unexpected"
    let inconsistent = malformed
    await #expect(throws: WorkspaceError.self) {
      try await sessions.insertStagedProtocolProfile(inconsistent)
    }
    #expect(try db.connection(id: "absent-auth") == nil)
    #expect(try db.connection(id: "malformed-auth") == nil)
  }

  static func verifyAtomicProjection(in scope: AccountScope, log: EventLog) async throws -> Committed {
    let db = scope.database
    let sessions = scope.sessions
    let connection = try await sessions.insertStagedProtocolProfile(profile("owned", auth: .some(.none)))
    let gated = await #expect(throws: WorkspaceError.self) {
      try await sessions.adapter(for: connection)
    }
    #expect(gated?.code == .unsupportedCapability)
    let thread = try db.insertThread(
      ConversationThread(
        id: "owned-thread", connectionId: connection.id, nativeThreadId: "native",
        nativeScope: try #require(connection.nativeScope)))
    let coverage = try coverage()
    let epoch = ProtocolProjectionEpoch.b4(generation)
    let prepared = try await sessions.prepareStagedProtocolProjection(
      connectionId: connection.id, threadId: thread.id, epoch: epoch, coverage: coverage)
    let position = ProtocolProjectionPosition.b4(eventId: "b4e1.\(generation).1", sequence: 1)
    let segment = ProtocolProjectionSegment(
      namespace: [], nativeRunId: "run", rootRunId: "root",
      facts: try ProtocolProjectionJSON(utf8: Data(#"{"private":"projection-private-sentinel"}"#.utf8)),
      presentation: [
        ProtocolProjectionPresentation(nativeItemId: "message", role: .assistant, content: .text("partial"))
      ])
    let start = await log.sequence
    _ = try db.write { c in
      try c.execute(
        """
        CREATE FUNCTION public.refuse_projection_commit() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
          RAISE EXCEPTION 'projection-private-sentinel' USING ERRCODE='23514';
        END $$;
        CREATE CONSTRAINT TRIGGER projection_commit AFTER UPDATE ON public."protocolSubscriptions"
          DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.refuse_projection_commit();
        """)
    }
    await #expect(throws: WorkspaceError.self) {
      try await sessions.applyStagedProtocolProjection(prepared, position: position, segments: [segment])
    }
    let stored = try await sessions.prepareStagedProtocolProjection(
      connectionId: connection.id, threadId: thread.id, epoch: epoch, coverage: coverage)
    #expect(stored.precondition.revision == prepared.precondition.revision)
    #expect(stored.precondition.appliedSequence == nil)
    #expect(try db.displayItems(threadId: thread.id).isEmpty)
    let before = await log.replay(epoch: log.epoch, afterSequence: start)
    #expect(before?.contains { $0.event.threadId == thread.id } == false)
    _ = try db.write {
      try $0.execute(#"DROP TRIGGER projection_commit ON public."protocolSubscriptions""#)
    }

    let committed = try await sessions.applyStagedProtocolProjection(
      prepared, position: position, segments: [segment])
    let resumed = try await sessions.prepareStagedProtocolProjection(
      connectionId: connection.id, threadId: thread.id, epoch: epoch, coverage: coverage)
    #expect(committed.appliedSequence == 1)
    #expect(resumed.precondition.appliedSequence == 1)
    #expect(resumed.precondition.appliedEventId == "b4e1.\(generation).1")
    #expect(try db.displayItems(threadId: thread.id).map { $0.payload["text"]?.stringValue } == ["partial"])
    let events = try #require(await log.replay(epoch: log.epoch, afterSequence: start))
      .filter { $0.event.threadId == thread.id }
    #expect(events.map(\.event.kind) == [.threadUpdated])
    let data = try JSONEncoder().encode(events)
    #expect(!String(decoding: data, as: UTF8.self).contains("projection-private-sentinel"))

    await #expect(throws: WorkspaceError.self) {
      try await sessions.applyStagedProtocolProjection(prepared, position: position, segments: [segment])
    }
    let replayed = await log.replay(epoch: log.epoch, afterSequence: start)
    #expect(replayed?.filter { $0.event.threadId == thread.id }.count == 1)

    let owner = try db.protocolProjectionOwner(connectionId: connection.id, threadId: thread.id)
    return Committed(
      projection: resumed, owner: owner, epoch: epoch, coverage: coverage,
      next: .b4(eventId: "b4e1.\(generation).2", sequence: 2))
  }
}
