#if os(macOS)
  import CoreImage
  import Foundation
  import Testing
  import WorkspaceProtocol
  @testable import WorkspaceSync
  @testable import WorkspaceUI

  /// Accept the Mac's writer token only for issuance and the scanned capability
  /// only for a read. Intercept every request, including the unauthenticated probe.
  private nonisolated final class PhoneCodeService: URLProtocol, @unchecked Sendable {
    static let project = UUID()
    static let code = "b4s_" + String(repeating: "Ab3_-", count: 8) + "XYZ"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
      guard let url = request.url, url.absoluteString == "https://hub.test.b4.run" + url.path else {
        client?.urlProtocol(self, didFailWithError: URLError(.badURL))
        return
      }
      let body: String
      let now = Int(Date().timeIntervalSince1970)
      let bearer = request.value(forHTTPHeaderField: "Authorization")
      if url.path == "/hosted-beta", bearer == nil {
        body = "b4-isolated-preview-v1"
      } else if url.path == "/v1/projects/\(Self.project.uuidString.lowercased())/phone-status",
        request.httpMethod == "POST", bearer == "Bearer writer"
      {
        body = #"{"code":"\#(Self.code)","expiresAt":\#(now + 850)}"#
      } else if url.path == "/v1/phone/status", request.httpMethod == "GET",
        bearer == "Bearer " + Self.code
      {
        body = """
          {"projectId":"\(Self.project.uuidString)","generation":2,"previewState":"ready",
           "observedAt":\(now),"expiresAt":\(now + 850)}
          """
      } else {
        client?.urlProtocol(self, didFailWithError: URLError(.badURL))
        return
      }
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(body.utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
  }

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

    private func hosted(
      _ transport: ScriptedTransport, pin: String = "https://hub.test.b4.run"
    ) async throws -> WorkspaceModel {
      let model = try await connected(transport)
      let origin = try #require(HubURL.hostedOrigin(pin))
      model.signInConfiguration = .init(
        siteDomain: "hosted.invalid", appleSignIn: false, badge: nil, enrollmentOnly: true,
        hostedOrigin: origin)
      let account = AccountStatus.Account(
        id: "one", displayName: "Tester", orgName: "Test", hubURL: origin.absoluteString)
      model.applyAccountStatus(.init(state: .signedIn, account: account), loadStore: false)
      return model
    }

    private func sample(
      _ phase: ProjectSyncPhase = .saved, generation: Int = 1, preview: String? = nil,
      projectID: UUID? = nil, digest: String = ProjectPreviewPolicy.starterTree
    ) -> ProjectSyncReceipt {
      .init(
        id: projectID ?? id, project: folder.path, preview: preview != nil, phase: phase,
        generation: generation, treeSha256: digest, previewState: preview ?? "disabled", message: "")
    }

    private func inspection(
      path: String? = nil, tree: String = ProjectPreviewPolicy.starterTree,
      policy: ProjectPreviewPolicy? = nil, issues: [String] = []
    ) -> ProjectInspection {
      .init(
        project: path ?? folder.path, treeSha256: tree, fileCount: 12, byteCount: 840,
        agents: ["/report", "/review"], tools: ["search"], dependencies: ["lib@1.0.0"],
        edits: ["src/app/report/index.ts", "src/app/review/index.ts"],
        issues: issues, canSync: true, previewPolicy: policy)
    }

    private func chooseAndInspect(_ session: ProjectSyncSession, _ transport: ScriptedTransport) async throws
    {
      session.choose(folder)
      transport.script(.projectInspect, [.result(try JSONValue(encoding: inspection()))])
      await session.inspect()
    }

    private func listing(_ project: ProjectSyncReceipt) throws -> ScriptedTransport.Reply {
      .result(try JSONValue(encoding: ProjectSyncListing(projects: [project])))
    }

    @Test(arguments: [
      "https://preview.test.b4.run", "https://abc123def4.execute-api.us-east-2.amazonaws.com",
    ])
    func rehearsalPinsKeepManualPreviewSetupAndPhoneStatus(pin: String) async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport, pin: pin)
      model.hostedPhoneCode = { _, _ in throw CancellationError() }
      let session = ProjectSyncSession(model: model)
      let saved = sample()
      let stopped = sample(.stopped, generation: 2)
      transport.script(.projectSyncStatus, [try listing(saved)])
      transport.script(.projectSyncStop, [.result(try JSONValue(encoding: stopped))])
      transport.script(
        .projectSyncStart, [.result(try JSONValue(encoding: receipt(.watching, preview: true)))])

      await session.refresh()
      #expect(!session.selfServePreviews && session.canShowPhoneCode(saved))
      await session.reviewPreview(saved)
      #expect(session.previewReview == nil && !session.canReviewPreview(saved))
      await session.stop(saved)
      #expect(session.projects == [stopped])
      try await chooseAndInspect(session, transport)
      session.preview = true
      #expect(session.canStart)
      await session.start()
      let calls = transport.recorded(.projectSyncStart)
      let starts = try calls.map { try $0.params.decode(ProjectSyncStart.Params.self) }
      #expect(
        starts == [
          .init(project: folder.path, preview: true, reviewedTreeSha256: ProjectPreviewPolicy.starterTree)
        ])
      #expect(session.failure == nil && session.folder == nil)
      await model.disconnect()
    }

    @Test func regularBetaCanBackUpButCannotRequestPrivatePreviewsDirectly() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      model.signInConfiguration = .init(siteDomain: "test.b4.run", appleSignIn: true, badge: "Test hub")
      let account = AccountStatus.Account(
        id: "one", displayName: "Tester", orgName: "Test", hubURL: "https://hub.test.b4.run")
      model.applyAccountStatus(.init(state: .signedIn, account: account), loadStore: false)
      let session = ProjectSyncSession(model: model)
      try await chooseAndInspect(session, transport)
      #expect(session.previewsRequireHostedApp && !session.selfServePreviews && session.canStart)
      session.preview = true
      await session.start()
      #expect(!session.canStart && transport.recorded(.projectSyncStart).isEmpty)
      session.preview = false
      transport.script(.projectSyncStart, [.result(try JSONValue(encoding: sample()))])
      await session.start()
      #expect(session.projects == [sample()] && !session.canReviewPreview(sample()))
      #expect(transport.recorded(.projectSyncStart).first?.params["preview"] == false)
      await model.disconnect()
    }

    @Test func libraryReadsAndFolderReviewsAreLocalAndNeverEnrollAProject() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let root = "/work/B4 Projects"
      let candidate = ProjectCandidate(project: root + "/Report")
      let absent = ProjectLibraryListing(folder: root, exists: false, projects: [])
      let found = ProjectLibraryListing(folder: root, exists: true, projects: [candidate])
      transport.script(.projectLibraryList, [.result(try JSONValue(encoding: absent))])
      transport.script(.projectLibraryCreate, [.result(try JSONValue(encoding: found))])
      await session.discover()
      #expect(session.library == absent && session.candidates.isEmpty)
      #expect(transport.recorded(.projectLibraryList).first?.operationId == nil)
      #expect(transport.recorded(.projectLibraryCreate).isEmpty)
      await session.discover(create: true)
      #expect(session.candidates == [candidate])
      #expect(transport.recorded(.projectLibraryCreate).first?.operationId != nil)
      #expect(transport.recorded(.projectInspect).isEmpty)
      session.choose(ProjectFolder.url(candidate.project))
      await session.start()
      #expect(!session.canStart)
      let report = inspection(path: candidate.project)
      transport.script(.projectInspect, [.result(try JSONValue(encoding: report))])
      await session.inspect()
      #expect(session.canStart && session.inspection == report && !session.preview)
      let check = try #require(transport.recorded(.projectInspect).first)
      #expect(try check.params.decode(ProjectInspect.Params.self) == .init(project: candidate.project))
      #expect(check.operationId == nil)
      session.choose(folder)
      #expect(!session.canStart && session.inspection == nil)
      await session.start()
      #expect(transport.recorded(.projectSyncStart).isEmpty)
      #expect(transport.recorded(.projectUsage).isEmpty && transport.recorded(.deploymentSubmit).isEmpty)
      session.close()
      #expect(session.library == nil && session.candidates.isEmpty)
      await model.disconnect()
    }

    @Test func dropOpensOnlyLocalReviewAndCannotReplaceAnActiveSelection() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let remote = try #require(URL(string: "https://hub.test.b4.run/project"))
      let network = try #require(URL(string: "file://other/work/test"))
      for input in [[], [remote], [network], [folder, folder], [URL(filePath: "/")]] {
        session.drop(input)
        #expect(session.folder == nil && !session.canStart)
      }
      session.drop([folder])
      #expect(session.folder == folder && !session.canDropFolder && !session.canStart)
      transport.script(.projectInspect, [.result(try JSONValue(encoding: inspection()))])
      await session.inspect()
      #expect(session.canStart && !session.preview)
      session.drop([URL(filePath: "/work/another")])
      #expect(session.folder == folder && session.inspection?.project == folder.path)
      #expect(transport.recorded(.projectLibraryCreate).isEmpty)
      #expect(transport.recorded(.projectSyncStart).isEmpty && transport.recorded(.deploymentSubmit).isEmpty)
      session.back()
      #expect(session.canDropFolder && !session.canStart)
      await model.disconnect()
    }

    @Test func optionalHubUsageAndLibraryErrorsDoNotBlockExistingBackups() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let saved = sample()
      transport.script(.projectSyncStatus, [try listing(saved), try listing(saved)])
      transport.script(.projectLibraryList, [.failure(WorkspaceError(.protocolInvalid, "private"))])
      transport.script(.projectUsage, [.failure(WorkspaceError(.methodUnknown, "private"))])
      await session.refresh()
      await session.discover()
      await session.checkUsage()
      #expect(session.libraryIssue?.contains("private") == false)
      #expect(session.usageIssue?.contains("private") == false)
      #expect(session.failure == nil && session.canReviewPreview(saved))
      await session.refresh()
      #expect(transport.recorded(.projectSyncStatus).count == 2)
      #expect(transport.recorded(.projectSyncStart).isEmpty)
      await model.disconnect()
    }

    @Test func libraryRejectsAnEscapingCandidateAndNeverRevealsUnsafePaths() async throws {
      for path in ["", "/", "file:///tmp", "//host/path", "/a/../b", "/a/./b", "/a\nb"] {
        #expect(ProjectFolder.url(path) == nil)
      }
      #expect(ProjectFolder.url("/work/Report")?.path == "/work/Report")
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      let outside = ProjectLibraryListing(
        folder: "/work/B4 Projects", exists: true, projects: [.init(project: "/work/unrelated")])
      transport.script(.projectLibraryList, [.result(try JSONValue(encoding: outside))])
      await session.discover()
      #expect(session.failure != nil && session.library == nil)
      #expect(transport.recorded(.projectInspect).isEmpty)
      await model.disconnect()
    }

    @Test func mismatchedChecksBlockUploadsAndCompatibilityIssuesCanAllowBackupOnly() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      session.choose(folder)
      let unsafe = ProjectInspection(project: folder.path, issues: ["Check lock file"])
      let backupOnly = inspection(issues: ["Cannot build automatic previews"])
      transport.script(
        .projectInspect,
        [
          .result(try JSONValue(encoding: inspection(path: "/another"))),
          .result(try JSONValue(encoding: unsafe)), .result(try JSONValue(encoding: backupOnly)),
        ])
      await session.inspect()
      #expect(session.failure != nil && !session.canStart)
      await session.inspect()
      #expect(session.inspection == unsafe && !session.canStart)
      await session.inspect()
      #expect(session.inspection == backupOnly && session.canStart)
      session.preview = true
      await session.start()
      #expect(!session.canStart && transport.recorded(.projectSyncStart).isEmpty)
      await model.disconnect()
    }

    private func offer(
      tree: String, terms: String = ProjectPreviewPolicy.projectTerms,
      expiry: String = "2090-01-01T00:00:00.000Z",
      edits: [String]? = nil
    ) -> ProjectPreviewPolicy {
      .init(
        terms: terms, treeSha256: tree, editable: edits ?? inspection().edits, maxSubmissions: 2,
        maxCents: 30, grantID: UUID(), expiresAt: expiry)
    }

    @Test func savedGeneralProjectNeedsAnOfferAndConsentBoundToExactlyItsBackup() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let tree = String(repeating: "c", count: 64)
      let saved = sample(generation: 4, digest: tree)
      let policy = offer(tree: tree)
      let report = inspection(tree: tree, policy: policy)
      let pending = sample(.pending, generation: 4, preview: "disabled", digest: tree)
      transport.script(.projectSyncStatus, [try listing(saved), try listing(saved)])
      transport.script(.projectInspect, [.result(try JSONValue(encoding: report))])
      transport.script(.projectSyncStart, [.result(try JSONValue(encoding: pending))])
      await session.refresh()
      await session.reviewPreview(saved)
      let request = try #require(transport.recorded(.projectInspect).first)
      #expect(
        try request.params.decode(ProjectInspect.Params.self) == .init(project: folder.path, savedID: id))
      #expect(session.previewReview == saved && session.inspection == report)
      await session.confirmPreview()
      #expect(transport.recorded(.projectSyncStart).isEmpty)
      session.acceptedPreviewTerms = true
      await session.confirmPreview()
      await session.confirmPreview()
      let starts = try transport.recorded(.projectSyncStart).map {
        try $0.params.decode(ProjectSyncStart.Params.self)
      }
      #expect(
        starts == [
          .init(
            project: folder.path, preview: true, consentProjectID: id, reviewedTreeSha256: tree,
            previewPolicy: policy)
        ])
      #expect(session.inspection == nil && session.previewReview == nil && session.projects == [pending])
      #expect(transport.recorded(.deploymentSubmit).isEmpty)
      await model.disconnect()
    }

    @Test func expiredOrMismatchedOffersCannotUseStarterConsent() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let tree = String(repeating: "d", count: 64)
      let saved = sample(digest: tree)
      for report in [
        inspection(tree: tree), inspection(tree: tree, policy: offer(tree: tree, terms: "other")),
        inspection(tree: tree, policy: offer(tree: tree, expiry: "2000-01-01T00:00:00Z")),
        inspection(tree: tree, policy: offer(tree: tree, edits: ["another/file"])),
        inspection(tree: tree, policy: offer(tree: ProjectPreviewPolicy.starterTree)),
        inspection(policy: offer(tree: tree)),
      ] {
        transport.script(.projectSyncStatus, [try listing(saved)])
        transport.script(.projectInspect, [.result(try JSONValue(encoding: report))])
        await session.refresh()
        await session.reviewPreview(saved)
        #expect(session.failure != nil && session.previewReview == nil)
        session.acceptedPreviewTerms = true
        await session.confirmPreview()
        #expect(transport.recorded(.projectSyncStart).isEmpty)
      }
      await model.disconnect()
    }

    @Test func disablingPreviewsRequestsBackupResumeAndExplicitPauseCanCancelIt() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let ready = sample(generation: 2, preview: "ready")
      let waiting = ProjectSyncReceipt(
        id: id, project: folder.path, preview: true, phase: .stopping, generation: 2,
        treeSha256: ready.treeSha256, previewState: "ready", message: "", resumeBackup: true)
      let paused = sample(.stopping, generation: 2, preview: "ready")
      transport.script(.projectSyncStatus, [try listing(ready)])
      transport.script(.projectSyncDisablePreviews, [.result(try JSONValue(encoding: waiting))])
      transport.script(.projectSyncStop, [.result(try JSONValue(encoding: paused))])
      await session.refresh()
      await session.disablePreviews(sample())
      #expect(transport.recorded(.projectSyncDisablePreviews).isEmpty)
      await session.disablePreviews(ready)
      #expect(session.projects == [waiting] && !session.canDisablePreviews(waiting))
      #expect(transport.recorded(.projectSyncDisablePreviews).first?.operationId != nil)
      #expect(transport.recorded(.projectSyncStop).isEmpty)
      #expect(ProjectSyncSummary.state(waiting).contains("resume backups"))
      await session.stop(waiting)
      #expect(session.projects == [paused] && transport.recorded(.projectSyncStop).count == 1)
      #expect(transport.recorded(.projectSyncStart).isEmpty)
      await model.disconnect()
    }

    @Test func menuOnlySummarizesStatusAndClearsLateReadsOnAccountChange() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let saved = sample()
      #expect(ProjectMenuStatus([]) == .empty)
      #expect(ProjectMenuStatus([saved, receipt(.blocked)]) == .attention(1))
      #expect(ProjectMenuStatus([receipt(.saved, preview: true)]) == .attention(1))
      #expect(ProjectMenuStatus([receipt(.pending), receipt(.stopping)]) == .waiting(2))
      #expect(ProjectMenuStatus([receipt(.stopped)]) == .paused(1))
      transport.script(.projectSyncStatus, [try listing(saved), .hold])
      await model.readProjectStatus()
      #expect(model.currentProjectStatus == .saved(1))
      #expect(!model.currentProjectStatus.text.contains(folder.path))
      #expect(session.projects.isEmpty && transport.recorded(.projectLibraryList).isEmpty)
      let lateRead = Task { await model.readProjectStatus() }
      try await waitUntil("checking menu status") { transport.heldCount(.projectSyncStatus) == 1 }
      model.projectSyncRequested = true
      model.forgetWorkspace()
      transport.release(.projectSyncStatus, with: try listing(saved))
      await lateRead.value
      #expect(model.currentProjectStatus == .unavailable && !model.projectSyncRequested)
      await model.disconnect()
    }

    @Test func menuAndProjectCommandsRejectWrongHubRelayAndSignedOutAccounts() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      #expect(model.canOpenProjectSync)
      model.accountSource = .host
      await model.readProjectStatus()
      #expect(!model.canOpenProjectSync && transport.recorded(.projectSyncStatus).isEmpty)
      model.accountSource = .coordinator
      let different = AccountStatus.Account(
        id: "other", displayName: "Another", orgName: "Example", hubURL: "https://hub.b4.run")
      model.applyAccountStatus(.init(state: .signedIn, account: different), loadStore: false)
      let session = ProjectSyncSession(model: model)
      await session.refresh()
      await session.discover()
      #expect(!model.canOpenProjectSync && transport.recorded(.projectSyncStatus).isEmpty)
      #expect(transport.recorded(.projectLibraryList).isEmpty)
      model.applyAccountStatus(.init(state: .signedOut))
      await model.readProjectStatus()
      #expect(!model.canOpenProjectSync && transport.recorded(.projectSyncStatus).isEmpty)
      await model.disconnect()
    }

    @Test func changedSourceRequiresFreshInspectionBeforeTryingAgain() async throws {
      let transport = ScriptedTransport()
      let model = try await connected(transport)
      let session = ProjectSyncSession(model: model)
      try await chooseAndInspect(session, transport)
      transport.script(.projectSyncStart, [.failure(WorkspaceError(.identityChanged, "private"))])
      await session.start()
      #expect(!session.canStart && session.inspection == nil && session.folder == folder)
      await session.start()
      #expect(transport.recorded(.projectSyncStart).count == 1)
      await model.disconnect()
    }

    @Test(arguments: ["2090-01-01T00:00:00Z", "2090-01-01T00:00:00.125Z"])
    func previewOfferCanExpireWhileReadingTheTerms(expiry: String) async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let tree = String(repeating: "c", count: 64)
      let saved = sample(digest: tree)
      let report = inspection(tree: tree, policy: offer(tree: tree, expiry: expiry))
      transport.script(.projectSyncStatus, [try listing(saved)])
      transport.script(.projectInspect, [.result(try JSONValue(encoding: report))])
      await session.refresh()
      await session.reviewPreview(saved)
      session.acceptedPreviewTerms = true
      #expect(session.canConfirmPreview)
      model.now = { Date.distantFuture }
      await session.confirmPreview()
      #expect(session.failure != nil && session.previewReview == nil && session.inspection == nil)
      #expect(!session.acceptedPreviewTerms && transport.recorded(.projectSyncStart).isEmpty)
      await model.disconnect()
    }

    @Test func statusRetriesTransientErrorsAndUsageIsOnDemand() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let report = ProjectUsageSummary(
        projectCount: 2, projectLimit: 8, storedBytes: 650, storageLimitBytes: 4096, queuedJobs: 1,
        inFlightJobs: 0, cleanupPending: 0)
      transport.script(
        .projectSyncStatus,
        [.failure(WorkspaceError(.endpointUnavailable, "private")), try listing(sample())])
      transport.script(.projectUsage, [.result(try JSONValue(encoding: report))])
      await session.refresh()
      #expect(session.failure?.contains("private") == false && session.retryStatus)
      await session.refresh()
      #expect(session.failure == nil && !session.retryStatus && session.projects == [sample()])
      #expect(session.usage == nil && transport.recorded(.projectUsage).isEmpty)
      await session.checkUsage()
      #expect(session.usage == report && transport.recorded(.projectUsage).first?.operationId == nil)
      session.close()
      #expect(session.usage == nil)
      await model.disconnect()
    }

    @Test func usageNamesOnlyTheLimitsTheAccountHas() {
      func line(_ projects: Int?, _ bytes: Int?, count: Int = 2) -> String {
        ProjectUsageView.stored(
          ProjectUsageSummary(
            projectCount: count, projectLimit: projects, storedBytes: 650, storageLimitBytes: bytes,
            queuedJobs: 0, inFlightJobs: 0, cleanupPending: 0))
      }
      #expect(line(8, 4096) == "2 of 8 projects · 650 bytes of 4 KB stored")
      #expect(line(nil, 4096) == "2 projects · 650 bytes of 4 KB stored")
      #expect(line(8, nil) == "2 of 8 projects · 650 bytes stored")
      #expect(line(0, 4096) == "2 of 0 projects · 650 bytes of 4 KB stored")
      #expect(line(nil, nil) == "2 projects · 650 bytes stored")
      #expect(line(nil, nil, count: 1) == "1 project · 650 bytes stored")
      #expect(line(nil, nil, count: 0) == "0 projects · 650 bytes stored")
      #expect(line(8, nil, count: 1) == "1 of 8 projects · 650 bytes stored")
    }

    @Test func hostedBackupThenPreviewNeedsSeparateConsentForTheSavedGeneration() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let saved = sample()
      #expect(session.selfServePreviews)
      let pending = sample(.pending, preview: "disabled")
      let ready = sample(generation: 2, preview: "ready")
      transport.script(
        .projectSyncStart,
        [
          .result(try JSONValue(encoding: sample(.watching, generation: 0))),
          .result(try JSONValue(encoding: pending)),
        ])
      transport.script(.projectSyncStatus, [try listing(saved), try listing(saved), try listing(ready)])

      try await chooseAndInspect(session, transport)
      session.preview = true
      await session.start()
      #expect(transport.recorded(.projectSyncStart).isEmpty)
      try await chooseAndInspect(session, transport)
      await session.start()
      let watching = try #require(session.projects.first)
      #expect(!session.canReviewPreview(watching))
      await session.refresh()
      await session.reviewPreview(saved)
      await session.confirmPreview()
      #expect(transport.recorded(.projectSyncStart).count == 1)
      session.acceptedPreviewTerms = true
      session.back()
      await session.reviewPreview(saved)
      #expect(!session.canConfirmPreview && !session.acceptedPreviewTerms)
      session.acceptedPreviewTerms = true
      await session.confirmPreview()
      await session.confirmPreview()
      let calls = transport.recorded(.projectSyncStart)
      let starts = try calls.map { try $0.params.decode(ProjectSyncStart.Params.self) }
      #expect(
        starts == [
          .init(project: folder.path, reviewedTreeSha256: ProjectPreviewPolicy.starterTree),
          .init(project: folder.path, preview: true, consentProjectID: id),
        ])
      #expect(calls.allSatisfy { $0.operationId != nil })
      #expect(session.previewReview == nil && !session.acceptedPreviewTerms && session.projects == [pending])
      #expect(ProjectSyncSummary.state(pending, hosted: true).contains("Private preview requested"))
      #expect(!HostedProjectGuide.nextStep(pending).contains("ready"))
      await session.refresh()
      #expect(session.projects == [ready] && !session.canReviewPreview(ready))
      #expect(HostedProjectGuide.nextStep(ready).contains(HostedProjectGuide.edit))
      #expect(transport.recorded(.projectSyncStop).isEmpty && transport.recorded(.deploymentSubmit).isEmpty)
      await model.disconnect()
    }

    @Test func hostedConsentCannotMoveToAReplacementBackupOrAnotherAccount() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let saved = sample()
      for other in [
        sample(.pending), sample(.stopped), sample(generation: 0), sample(preview: "queued"),
        sample(digest: "invalid"),
      ] {
        transport.script(.projectSyncStatus, [try listing(other)])
        await session.refresh()
        #expect(!session.canReviewPreview(other))
      }
      for replacement in [sample(projectID: UUID()), sample(digest: String(repeating: "b", count: 64))] {
        transport.script(.projectSyncStatus, [try listing(saved), try listing(replacement)])
        await session.refresh()
        await session.reviewPreview(saved)
        session.acceptedPreviewTerms = true
        await session.confirmPreview()
        #expect(session.failure != nil && session.projects == [replacement])
        #expect(session.previewReview == nil && !session.acceptedPreviewTerms)
      }
      transport.script(.projectSyncStatus, [try listing(saved), .hold])
      await session.refresh()
      await session.reviewPreview(saved)
      session.acceptedPreviewTerms = true
      let review = Task { await session.confirmPreview() }
      try await waitUntil("re-checking the backup") { transport.heldCount(.projectSyncStatus) == 1 }
      model.forgetWorkspace()
      transport.release(.projectSyncStatus, with: try listing(saved))
      await review.value
      #expect(session.previewReview == nil && session.projects.isEmpty)
      #expect(transport.recorded(.projectSyncStart).isEmpty)
      await model.disconnect()
    }

    @Test func refusedOrUnconfirmedPreviewNeedsFreshStatusAndExplicitConsent() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let saved = sample()
      for code in [ErrorCode.authRequired, .unsupportedCapability, .submissionUnknown] {
        transport.script(.projectSyncStatus, [try listing(saved), try listing(saved)])
        transport.script(.projectSyncStart, [.failure(WorkspaceError(code, "sensitive context"))])
        await session.refresh()
        await session.reviewPreview(saved)
        session.acceptedPreviewTerms = true
        await session.confirmPreview()
        #expect(session.failure == HostedProjectGuide.previewFailure(code))
        #expect(session.failure?.contains("sensitive") == false && session.projects == [saved])
        await session.reviewPreview(saved)
        #expect(session.previewReview == nil && !session.acceptedPreviewTerms)
      }
      let observed = sample(generation: 2, preview: "unconfirmed")
      transport.script(.projectSyncStatus, [try listing(observed)])
      await session.refresh()
      await session.confirmPreview()
      #expect(session.projects == [observed] && !session.canReviewPreview(observed))
      #expect(HostedProjectGuide.nextStep(observed).contains("History"))
      #expect(transport.recorded(.projectSyncStart).count == 3)
      await model.disconnect()
    }

    @Test func twoHostedSessionsCanRestoreTheSameRevisionWithoutSharingPreviewConsent() async throws {
      let writer = ScriptedTransport()
      let reader = ScriptedTransport()
      let original = try await hosted(writer)
      let other = try await hosted(reader)
      let source = ProjectSyncSession(model: original)
      let recovery = ProjectSyncSession(model: other)
      let saved = sample()
      writer.script(.projectSyncStatus, [try listing(saved)])
      await source.refresh()
      await source.reviewPreview(saved)
      source.acceptedPreviewTerms = true
      #expect(source.canConfirmPreview)
      let latest = ProjectRevisionSummary(
        generation: saved.generation, treeSha256: try #require(saved.treeSha256),
        createdAt: "2026-12-30T00:00:00Z", fileCount: 5, byteCount: 1024, previewState: "disabled")
      let backup = ProjectBackupPage(backups: [.init(id: saved.id, latest: latest)], nextAfter: nil)
      let history = ProjectHistoryPage(revisions: [latest], nextBefore: nil)
      let copy = ProjectRestoreReceipt(
        id: saved.id, generation: latest.generation, treeSha256: latest.treeSha256,
        destination: "/work/b4-restore-1", fileCount: latest.fileCount, byteCount: latest.byteCount)
      reader.script(.projectSyncBackups, [.result(try JSONValue(encoding: backup))])
      reader.script(.projectSyncHistory, [.result(try JSONValue(encoding: history))])
      reader.script(.projectSyncRestore, [.result(try JSONValue(encoding: copy))])
      await recovery.browse()
      let selected = try #require(recovery.backups?.backups.first)
      await recovery.showHistory(selected.id)
      recovery.review(selected.latest)
      recovery.restoreParent = URL(filePath: "/work")
      await recovery.restore()
      #expect(recovery.restored == copy && source.restored == nil)
      await recovery.reviewPreview(saved)
      #expect(!recovery.canConfirmPreview && recovery.previewReview == nil)
      #expect(source.canConfirmPreview && source.projects == [saved])
      #expect(reader.recorded(.projectSyncHandoff).isEmpty && reader.recorded(.projectSyncStart).isEmpty)
      #expect(writer.recorded(.projectSyncStart).isEmpty)
      source.close()
      #expect(!source.acceptedPreviewTerms && !source.canConfirmPreview)
      await original.disconnect()
      await other.disconnect()
    }

    @Test func previewTermsNameTheWorkspaceEditableFileAndLimits() {
      #expect(
        HostedProjectGuide.access.contains("b4run") && HostedProjectGuide.access.contains("LangSmith US"))
      #expect(HostedProjectGuide.access.contains("No model calls or publishing"))
      #expect(HostedProjectGuide.changes.contains("src/app/release-notes/index.ts"))
      #expect(HostedProjectGuide.limits.contains("two submissions"))
      #expect(
        HostedProjectGuide.limits.contains("30 minutes") && HostedProjectGuide.limits.contains("45-minute"))
      #expect(HostedProjectGuide.cost.contains("US$0.30"))
      #expect(HostedProjectGuide.cost.contains("Pausing ends"))
      #expect(HostedProjectGuide.automaticStop.contains("other file"))
      #expect(HostedProjectGuide.automaticStop.contains("expiry"))
      #expect(HostedProjectGuide.nextStep(sample(preview: "failed")).contains("History"))
    }

    @Test func hostedStatusQRRoundTripsFromMacToTheReadOnlyPhoneClient() async throws {
      let transport = ScriptedTransport()
      let model = try await hosted(transport)
      let session = ProjectSyncSession(model: model)
      let origin = try #require(session.hostedOrigin)
      let config = URLSessionConfiguration.ephemeral
      config.protocolClasses = [PhoneCodeService.self]
      let http = URLSession(configuration: config)
      defer { http.invalidateAndCancel() }
      let hub = HTTPHubAPI(baseURL: origin, token: { "writer" }, session: http, hostedOrigin: origin)
      model.hostedPhoneCode = { id, _ in try await hub.hostedPhoneCode(id) }
      let saved = sample(generation: 2, preview: "ready", projectID: PhoneCodeService.project)
      transport.script(.projectSyncStatus, [try listing(saved)])
      await session.refresh()
      let reference = try #require(await session.issuePhoneCode(saved))
      let manual = try #require(reference.read())
      let image = try #require(QRCode.image(for: manual))
      let detector = try #require(
        CIDetector(
          ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
      let codes = detector.features(in: CIImage(cgImage: image)).compactMap {
        ($0 as? CIQRCodeFeature)?.messageString
      }
      let scanned = try #require(codes.first)
      #expect(codes.count == 1 && scanned == manual && HostedPhoneCode.accepts(scanned))
      #expect(HubURL.hostedInvite(scanned) == nil && transport.recorded(.hubPair).isEmpty)
      #expect(PhonePreviewStatus(origin: "https://hub.b4.run", configuration: config) == nil)
      let phone = try #require(PhonePreviewStatus(origin: origin.absoluteString, configuration: config))
      defer { phone.forget() }
      await phone.open { scanned }
      let status = try #require(phone.summary)
      #expect(
        status.projectId == saved.id && status.generation == saved.generation && status.previewState == .ready
      )
      session.close()
      #expect(reference.read() == nil)
      await model.disconnect()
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
      try await chooseAndInspect(session, transport)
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
      try await chooseAndInspect(session, transport)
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
      try await chooseAndInspect(session, transport)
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
      try await chooseAndInspect(session, transport)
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
