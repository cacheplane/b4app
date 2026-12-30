#if os(macOS)
  import Foundation
  import Testing
  import WorkspaceProtocol
  @testable import WorkspaceUI

  @MainActor @Suite struct ProjectSyncViewTests {
    private let folder = URL(filePath: "/work/agent")
    private let id = UUID()

    private func connected(_ transport: ScriptedTransport) async throws -> WorkspaceModel {
      let model = WorkspaceModel(transportProvider: { transport }, accountSource: .coordinator)
      model.connect()
      let link = await model.settledLink()
      try #require(link == .ready)
      return model
    }

    private func receipt(_ phase: ProjectSyncPhase, preview: Bool = false) -> ProjectSyncReceipt {
      .init(
        id: id, project: folder.path, preview: preview, phase: phase, generation: 3,
        treeSha256: nil, previewState: preview ? "failed" : nil, message: "Fixture")
    }

    @Test func hostedPhoneCodeNeedsASavedProjectAndTheSameSignedInAccount() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let origin = try #require(HubURL.hostedOrigin("https://preview.test.b4.run"))
      let account = AccountStatus.Account(
        id: "one", displayName: "Tester", orgName: "Test", hubURL: origin.absoluteString)
      model.applyAccountStatus(.init(state: .signedIn, account: account))
      let session = ProjectSyncSession(model: model)
      let saved = ProjectSyncReceipt(
        id: id, project: folder.path, preview: true, phase: .saved, generation: 2,
        treeSha256: String(repeating: "a", count: 64), previewState: "ready", message: "")
      transport.script(
        .projectSyncStatus, [.result(try JSONValue(encoding: ProjectSyncListing(projects: [saved])))])
      await session.refresh()
      let expected = id
      let text = "b4s_" + String(repeating: "X", count: 43)
      model.hostedPhoneCode = { project, accountID in
        guard project == expected, accountID == "one" else {
          throw WorkspaceError(.authRequired, "Wrong account.")
        }
        let expiry = Int(Date().timeIntervalSince1970) + 850
        return try JSONDecoder().decode(
          HostedPhoneCode.self, from: Data(#"{"code":"\#(text)","expiresAt":\#(expiry)}"#.utf8))
      }
      #expect(!session.canShowPhoneCode(saved))
      model.signInConfiguration = .init(
        siteDomain: "hosted.invalid", appleSignIn: false, badge: nil, enrollmentOnly: true,
        hostedOrigin: origin)
      #expect(!session.canShowPhoneCode(receipt(.watching)))
      let initial = try #require(await session.issuePhoneCode(saved))
      #expect(initial.read() == text)
      #expect(QRCode.image(for: text) != nil && transport.recorded(.hubPair).isEmpty)
      // A failed replacement must not leave the prior capability available, even to retained views.
      let issue = model.hostedPhoneCode
      model.hostedPhoneCode = { _, _ in throw CancellationError() }
      #expect(await session.issuePhoneCode(saved) == nil)
      #expect(initial.read() == nil)
      model.hostedPhoneCode = issue
      let active = try #require(await session.issuePhoneCode(saved))
      model.applyAccountStatus(.init(state: .signedOut))
      #expect(active.read() == nil)
      #expect(await session.issuePhoneCode(saved) == nil)
      session.close()
      #expect(!session.canShowPhoneCode(saved))
      await model.disconnect()
    }

    @Test func hostedCodeReferencesAreOpaqueExpiringAndIsolatedByPresentation() {
      let expiry = Date().addingTimeInterval(600)
      let owner = NSObject()
      let other = NSObject()
      let entered = "BCDF2345"
      let invite = HostedCodeReference(entered, expiresAt: expiry, owner: owner)
      let dismissed = HostedCodeReference(entered, expiresAt: expiry, owner: owner)
      let active = HostedCodeReference(entered, expiresAt: expiry, owner: other)
      #expect(invite.id != dismissed.id)
      #expect(!String(reflecting: invite).contains(entered))
      #expect(Set(Mirror(reflecting: invite).children.compactMap(\.label)) == ["id", "expiresAt"])
      dismissed.erase()
      #expect(dismissed.read() == nil)
      #expect(invite.consume() == entered)
      #expect(invite.consume() == nil)
      let replacement = HostedCodeReference(entered, expiresAt: expiry, owner: owner)
      HostedCodeReference.eraseAll(for: owner)
      #expect(replacement.read() == nil && active.read() == entered)
      #expect(active.read(at: expiry) == nil)
      // Even a subsequent clock correction cannot revive a discarded code.
      #expect(active.read(at: expiry.addingTimeInterval(-1)) == nil)
    }

    @Test func transferBindsOnlyTheDisplayedBackupAndDoesNotStartSync() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      let digest = String(repeating: "a", count: 64)
      let source = ProjectRevisionSummary(
        generation: 4, treeSha256: digest, createdAt: "2026-12-01T00:00:00Z", fileCount: 11, byteCount: 88,
        previewState: "removed")
      let released = ProjectWriter(
        state: .released, generation: 6, savedGeneration: 4, treeSha256: digest, writerGeneration: 0)
      let claimed = ProjectWriter(
        state: .current, generation: 7, savedGeneration: 4, treeSha256: digest, writerGeneration: 7)
      transport.script(
        .projectSyncHistory,
        [.result(try JSONValue(encoding: ProjectHistoryPage(revisions: [source], nextBefore: nil)))])
      transport.script(.projectSyncWriter, [.result(try JSONValue(encoding: released))])
      transport.script(.projectSyncHandoff, [.result(try JSONValue(encoding: claimed))])
      await session.showHistory(id)
      await session.checkWriter()
      await session.handoff(.claim, expected: claimed, folder: folder)
      #expect(transport.recorded(.projectSyncHandoff).isEmpty)
      await session.handoff(.claim, expected: released, folder: folder)
      #expect(transport.recorded(.projectSyncHandoff).count == 1)
      #expect(session.writer == claimed && session.writerNote != nil)
      #expect(transport.recorded(.projectSyncStart).isEmpty)
      session.close()
      #expect(session.writer == nil && session.writerNote == nil)
    }

    @Test func previewChoiceIsScopedToTheSelectedFolder() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      await session.start()
      #expect(transport.recorded(.projectSyncStart).isEmpty)
      session.choose(URL(filePath: "/work/another"))
      session.preview = true
      session.choose(folder)
      #expect(!session.preview)
      let first = receipt(.watching)
      transport.script(.projectSyncStart, [.result(try JSONValue(encoding: first))])
      await session.start()
      let command = try #require(transport.recorded(.projectSyncStart).first)
      #expect(command.params["project"]?.stringValue == folder.path)
      #expect(command.params["preview"] == false && command.operationId != nil)
      #expect(session.folder == nil && session.projects == [first])
      #expect(ProjectSyncSummary.state(first).contains("Backup only"))
      await model.disconnect()
    }

    @Test func savedSourceAndFailedPreviewAreDistinctAndPauseUsesTheExactID() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      session.choose(folder)
      session.preview = true
      let first = receipt(.watching, preview: true)
      transport.script(.projectSyncStart, [.result(try JSONValue(encoding: first))])
      await session.start()
      #expect(transport.recorded(.projectSyncStart).first?.params["preview"] == true)
      let saved = receipt(.saved, preview: true)
      let history = ProjectSyncListing(projects: [saved])
      transport.script(.projectSyncStatus, [.result(try JSONValue(encoding: history))])
      await session.refresh()
      #expect(transport.recorded(.projectSyncStatus).first?.operationId == nil)
      #expect(session.projects == [saved])
      let summary = ProjectSyncSummary.state(saved)
      #expect(summary.contains("Saved") && summary.contains("Generation 3") && summary.contains("failed"))
      let waiting = receipt(.stopping, preview: true)
      transport.script(.projectSyncStop, [.result(try JSONValue(encoding: waiting))])
      await session.stop(saved)
      await session.stop(waiting)
      let calls = transport.recorded(.projectSyncStop)
      #expect(calls.count == 1 && calls.first?.operationId != nil)
      #expect(calls.first?.params["id"]?.stringValue.flatMap(UUID.init(uuidString:)) == id)
      #expect(session.projects == [waiting])
      #expect(ProjectSyncSummary.state(waiting).contains("Waiting for Hub"))
      await model.disconnect()
    }

    @Test func failuresHideDetailsAndDoNotAcceptAnUnexpectedPreviewGrant() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      session.choose(folder)
      transport.script(
        .projectSyncStart,
        [
          .failure(WorkspaceError(.authRequired, "sensitive context")),
          .result(try JSONValue(encoding: receipt(.watching, preview: true))),
        ])
      await session.start()
      #expect(session.failure?.contains("sensitive") == false)
      #expect(session.projects.isEmpty && model.lastError == nil)
      await session.start()
      #expect(session.failure != nil && session.projects.isEmpty)
      await model.disconnect()
    }

    @Test func accountSwitchDropsThePreviousFolderAndAnyLateRead() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      let listing = ProjectSyncListing(projects: [receipt(.saved)])
      let value = try JSONValue(encoding: listing)
      transport.script(.projectSyncStatus, [.result(value), .hold])
      await session.refresh()
      #expect(session.projects.count == 1)
      let task = Task { await session.refresh() }
      try await waitUntil("project sync read") { transport.heldCount(.projectSyncStatus) == 1 }
      model.forgetWorkspace()
      transport.release(.projectSyncStatus, with: .result(value))
      await task.value
      session.choose(folder)
      #expect(session.projects.isEmpty && session.folder == nil && !session.canStart)
      await model.disconnect()
    }

    @Test func aClosedSheetDiscardsAnInFlightReceiptAndWillNotResubmit() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      session.choose(folder)
      transport.script(.projectSyncStart, [.hold])
      let task = Task { await session.start() }
      try await waitUntil("sync approval") { transport.heldCount(.projectSyncStart) == 1 }
      await session.start()
      session.close()
      transport.release(.projectSyncStart, with: .result(try JSONValue(encoding: receipt(.watching))))
      await task.value
      #expect(session.projects.isEmpty && session.folder == nil && !session.canStart)
      #expect(transport.recorded(.projectSyncStart).count == 1)
      await model.disconnect()
    }

    private func revision(_ generation: Int) -> ProjectRevisionSummary {
      .init(
        generation: generation, treeSha256: String(repeating: generation == 2 ? "a" : "b", count: 64),
        createdAt: "2026-12-01T00:00:00Z", fileCount: 5, byteCount: 1024, previewState: "failed")
    }

    private func page(_ generations: [Int], next: Int? = nil) throws -> ScriptedTransport.Reply {
      let page = ProjectHistoryPage(revisions: generations.map { revision($0) }, nextBefore: next)
      return .result(try JSONValue(encoding: page))
    }

    private func copy(destination: String = "/work/b4-restore-2") -> ProjectRestoreReceipt {
      .init(
        id: id, generation: 2, treeSha256: revision(2).treeSha256, destination: destination,
        fileCount: 5, byteCount: 1024)
    }

    @Test func browsePagesAndReturnsFromHistoryWithoutALocalJournal() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      let start = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
      let first = ProjectBackupSummary(id: start, latest: revision(6))
      let last = ProjectBackupSummary(id: id, latest: revision(2))
      let one = ProjectBackupPage(backups: [first], nextAfter: start)
      let two = ProjectBackupPage(backups: [last], nextAfter: nil)
      transport.script(
        .projectSyncBackups,
        [
          .result(try JSONValue(encoding: one)), .result(try JSONValue(encoding: one)),
          .result(try JSONValue(encoding: two)),
        ])
      await session.browse()
      #expect(session.backups == one && session.projects.isEmpty)
      await session.browse(more: true)
      #expect(session.backups == one && session.failure != nil)
      await session.browse(more: true)
      await session.browse(more: true)
      let reads = transport.recorded(.projectSyncBackups)
      #expect(reads.count == 3 && reads.allSatisfy { $0.operationId == nil })
      #expect(try reads.last?.params.decode(ProjectSyncBackups.Params.self).after == start)
      #expect(session.backups?.backups == [first, last] && session.failure == nil)
      transport.script(.projectSyncHistory, [try page([2])])
      await session.showHistory(last.id)
      #expect(session.history?.id == last.id)
      session.back()
      #expect(session.history == nil && session.backups?.backups == [first, last])
      session.back()
      #expect(session.backups == nil)
      await model.disconnect()
    }

    @Test func secondMacPagesByIDAndRestoresAnOlderSnapshotEvenAfterPreviewFailure() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      transport.script(.projectSyncHistory, [try page([6, 4], next: 4), try page([2])])
      await session.showHistory(id)
      await session.showHistory(UUID(), older: true)
      await session.showHistory(id, older: true)
      await session.showHistory(id, older: true)
      let reads = transport.recorded(.projectSyncHistory)
      #expect(reads.count == 2 && reads.allSatisfy { $0.operationId == nil })
      let params = try reads.map { try $0.params.decode(ProjectSyncHistory.Params.self) }
      #expect(params == [.init(id: id), .init(id: id, before: 4)])
      #expect(session.history?.revisions == [revision(6), revision(4), revision(2)])
      #expect(session.history?.nextBefore == nil)
      session.review(revision(5))
      #expect(session.selection == nil)
      session.review(revision(2))
      #expect(session.selection?.previewState == "failed")
      #expect(!session.canRestore)
      session.restoreParent = URL(filePath: "/work")
      #expect(session.canRestore)
      transport.script(.projectSyncRestore, [.result(try JSONValue(encoding: copy()))])
      await session.restore()
      await session.restore()
      let calls = transport.recorded(.projectSyncRestore)
      #expect(calls.count == 1 && calls.first?.operationId != nil)
      let call = try #require(calls.first)
      let request = try call.params.decode(ProjectSyncRestore.Params.self)
      #expect(
        request
          == .init(
            id: id, generation: 2, treeSha256: revision(2).treeSha256, destination: "/work/b4-restore-2"))
      #expect(session.restored == copy() && !session.canRestore)
      #expect(session.projects.isEmpty && transport.recorded(.projectSyncStart).isEmpty)
      #expect(transport.recorded(.deploymentSubmit).isEmpty)
      session.back()
      #expect(session.history?.id == id && session.restored == nil && session.restoreParent == nil)
      session.back()
      #expect(session.history == nil)
      await model.disconnect()
    }

    @Test func rejectsOverlappingPagesAndUnconfirmedRestoreReceipts() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      let projects = ProjectSyncListing(projects: [receipt(.saved)])
      transport.script(.projectSyncStatus, [.result(try JSONValue(encoding: projects))])
      await session.refresh()
      transport.script(.projectSyncHistory, [try page([2], next: 2), try page([2, 1])])
      await session.showHistory(id)
      await session.showHistory(id, older: true)
      #expect(session.failure != nil && session.history?.revisions == [revision(2)])
      session.review(revision(2))
      session.restoreParent = folder.appending(path: "subfolder")
      #expect(!session.canRestore)
      session.restoreParent = URL(filePath: "/work")
      for name in ["", "..", "../copy", ".hidden", "a/b", "a:b", "a\nb"] {
        session.restoreName = name
        await session.restore()
        #expect(!session.canRestore && session.restoreIssue != nil)
      }
      #expect(transport.recorded(.projectSyncRestore).isEmpty)
      session.restoreName = "another"
      transport.script(
        .projectSyncRestore,
        [
          .failure(WorkspaceError(.authRequired, "sensitive context")),
          .result(try JSONValue(encoding: copy())),
        ])
      await session.restore()
      #expect(session.failure?.contains("sensitive") == false && session.restored == nil)
      await session.restore()
      #expect(session.failure != nil && session.restored == nil)
      #expect(session.projects == projects.projects)
      await model.disconnect()
    }

    @Test func switchingAccountsDuringApprovalDropsTheSelectionAndLateReceipt() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      transport.script(.projectSyncHistory, [try page([2])])
      await session.showHistory(id)
      session.review(revision(2))
      session.restoreParent = URL(filePath: "/work")
      transport.script(.projectSyncRestore, [.hold])
      let task = Task { await session.restore() }
      try await waitUntil("restore approval") { transport.heldCount(.projectSyncRestore) == 1 }
      await session.restore()
      model.forgetWorkspace()
      transport.release(.projectSyncRestore, with: .result(try JSONValue(encoding: copy())))
      await task.value
      #expect(transport.recorded(.projectSyncRestore).count == 1)
      #expect(session.restored == nil && session.selection == nil && session.history == nil)
      #expect(session.restoreParent == nil && session.restoreName.isEmpty)
      await model.disconnect()
    }
  }
#endif
