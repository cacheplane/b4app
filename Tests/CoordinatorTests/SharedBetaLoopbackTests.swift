import Foundation
import Synchronization
import Testing
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator
@testable import WorkspaceSync

/// Only installed on the rehearsal's ephemeral sessions. Intercept every request
/// before DNS. Simulate the marker and send project and phone requests to the
/// disposable Rust listener. Neither the application nor .shared gets this adapter.
private final class LoopbackProjects: URLProtocol, @unchecked Sendable {
  static let origin = "https://hub.test.b4.run"
  static let port = Mutex<UInt16?>(nil)
  static let consents = Mutex(0)
  private let transfer = Mutex<URLSessionDataTask?>(nil)
  private static let transport: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    return URLSession(configuration: config, delegate: HubIdentityRedirectRefusal.shared, delegateQueue: nil)
  }()

  static func configuration() -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [LoopbackProjects.self]
    return config
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let target = request.url, target.absoluteString.hasPrefix(Self.origin + "/"),
      let port = Self.port.withLock({ $0 }), port > 0, port != 18083
    else { return refuse() }
    if target.path == "/hosted-beta" {
      guard request.value(forHTTPHeaderField: "Authorization") == nil else { return refuse() }
      return answer(target, 200, Data("b4-isolated-preview-v1".utf8))
    }
    guard target.path.hasPrefix("/v1/projects/") || target.path == "/v1/phone/status",
      let url = URL(string: "http://127.0.0.1:\(port)" + target.absoluteString.dropFirst(Self.origin.count))
    else { return refuse() }
    if request.httpMethod == "POST" && target.path.hasSuffix("/preview-consent") {
      Self.consents.withLock { $0 += 1 }
    }
    var local = request
    local.url = url
    // URLProtocol receives a stream even when the caller supplied Data.
    if let stream = request.httpBodyStream {
      stream.open()
      defer { stream.close() }
      var bytes = Data()
      var buffer = [UInt8](repeating: 0, count: 8192)
      while true {
        let n = stream.read(&buffer, maxLength: buffer.count)
        guard n >= 0, bytes.count + n <= 128 * 1024 else { return refuse() }
        if n == 0 { break }
        bytes.append(buffer, count: n)
      }
      local.httpBody = bytes
    }
    let task = Self.transport.dataTask(with: local) { [self] data, response, error in
      guard error == nil, let data, let http = response as? HTTPURLResponse, http.url == url
      else { return refuse() }
      answer(target, http.statusCode, data)
    }
    transfer.withLock { $0 = task }
    task.resume()
  }

  override func stopLoading() { transfer.withLock { $0?.cancel() } }

  private func refuse() { client?.urlProtocol(self, didFailWithError: URLError(.badURL)) }

  private func answer(_ target: URL, _ status: Int, _ data: Data) {
    guard let reply = HTTPURLResponse(url: target, statusCode: status, httpVersion: nil, headerFields: nil)
    else { return refuse() }
    client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }
}

extension ProjectSyncAcceptanceTests {
  /// Preview/test/supervisor.test.mjs supplies both disposable registrations
  /// and independently reviews the expected tree before issuing its v2 grant.
  @Test(
    .enabled(
      if: env["B4_PROJECT_TEST_MODE"] == "shared-loopback"
        && env["CI"] == nil && env["GITHUB_ACTIONS"] == nil))
  func sharedBetaLoopback() async throws {
    let fixture = try localFixture(#require(Self.env["B4_PROJECT_TEST_FIXTURE"]))
    let url = try HubURL.validate(fixture.hubUrl)
    let port = try #require(url.port.flatMap(UInt16.init(exactly:)))
    try #require(fixture.hubUrl == "http://127.0.0.1:\(port)" && port != 0 && port != 18083)
    guard fixture.token != fixture.readerToken, fixture.device != fixture.readerDevice else {
      throw ProjectWatcher.conflict
    }
    LoopbackProjects.consents.withLock { $0 = 0 }
    LoopbackProjects.port.withLock { $0 = port }
    defer { LoopbackProjects.port.withLock { $0 = nil } }
    let session = URLSession(configuration: LoopbackProjects.configuration())
    defer { session.invalidateAndCancel() }
    let pin = try #require(HubURL.hostedOrigin(LoopbackProjects.origin))
    let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(
      at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: scratch) }
    let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "Preview/example/project")
    let (_, root, baseline) = try await HostedBetaAcceptanceTests.editedSample(source.path, in: scratch)
    try #require(baseline.tree != ProjectPreviewPolicy.starterTree)
    let writer = HTTPHubAPI(baseURL: pin, token: { fixture.token }, session: session, hostedOrigin: pin)
    let reader = HTTPHubAPI(baseURL: pin, token: { fixture.readerToken }, session: session, hostedOrigin: pin)
    let copy = scratch.appending(path: "Recovered")
    let expected = Mutex<[String]>([])
    func watch(_ device: UUID, _ client: HTTPHubAPI) -> ProjectWatcher {
      let account = AccountRow(
        id: device.uuidString, hubURL: pin.absoluteString, hubUserId: fixture.owner.uuidString,
        deviceId: device.uuidString, database: "fixture", displayName: "", orgName: "")
      return ProjectWatcher(
        journal: ProjectJournal(directory: scratch.path, account: account), gate: ScopeGate(),
        hubURL: pin.absoluteString, client: { client },
        approve: { prompt in
          expected.withLock { details in
            guard !details.isEmpty, details.allSatisfy({ prompt.contains($0) }) else { return false }
            details.removeAll()
            return true
          }
        }, interval: .milliseconds(100))
    }
    let mac = watch(fixture.device, writer)
    let other = watch(fixture.readerDevice, reader)
    do {
      try await mac.restore()
      try await other.restore()
      let report = try await mac.inspect(.init(project: root.path))
      try #require(report.canPreview && report.previewPolicy == nil && report.treeSha256 == baseline.tree)
      let direct = await #expect(throws: WorkspaceError.self) {
        try await mac.start(.init(project: root.path, preview: true))
      }
      #expect(direct?.code == .authRequired)
      #expect(try await mac.status().projects.isEmpty)
      expected.withLock { $0 = ["Continuously upload", pin.absoluteString, root.path] }
      let id = try await mac.start(.init(project: root.path, reviewedTreeSha256: report.treeSha256)).id
      try await waitForSync { try await mac.status().projects.first?.phase == .saved }
      #expect(expected.withLock { $0.isEmpty })
      let initial = try await mac.status().projects.first
      try #require(initial?.generation == 1 && initial?.previewState == "disabled")
      let oldPath = await #expect(throws: WorkspaceError.self) {
        try await mac.start(.init(project: root.path, preview: true, consentProjectID: id))
      }
      #expect(oldPath?.code == .unsupportedCapability)
      // The operator does not know this project's UUID until the backup arrives.
      try await waitForSync {
        do {
          _ = try await writer.projectOffer(id)
          return true
        } catch let error as HubError where error.status == 404 {
          try await Task.sleep(for: .milliseconds(100))
          return false
        }
      }
      let review = try await mac.inspect(.init(project: root.path, savedID: id))
      let policy = try #require(review.previewPolicy)
      let edit = "src/app/hello/index.ts"
      try #require(policy.treeSha256 == baseline.tree && policy.editable == report.edits)
      try #require(policy.editable.contains(edit) && policy.maxSubmissions == 2 && policy.maxCents == 30)
      let request = ProjectSyncStart.Params(
        project: root.path, preview: true, consentProjectID: id,
        reviewedTreeSha256: review.treeSha256, previewPolicy: policy)
      let declined = await #expect(throws: WorkspaceError.self) { try await mac.start(request) }
      #expect(declined?.code == .authRequired)
      #expect(LoopbackProjects.consents.withLock { $0 } == 0)
      #expect(try await writer.projectStatus(id).generation == 1)
      expected.withLock {
        $0 =
          [
            "Reviewed revision 1 · " + baseline.tree, root.path, "LangSmith", "US$0.30", policy.expiresAt,
          ] + policy.editable
      }
      let pending = try await mac.start(request)
      #expect(expected.withLock { $0.isEmpty })
      #expect(LoopbackProjects.consents.withLock { $0 } == 1)
      try #require(pending.id == id && pending.preview && pending.phase == .pending)
      func ready(_ generation: Int, _ tree: String) async throws {
        // The optional offline builder allows two minutes. After the first
        // five-second refresh the watcher checks the service every 30 seconds.
        let limit = ContinuousClock.now + .seconds(170)
        while true {
          let current = try #require(try await mac.status().projects.first)
          try #require(current.phase != .blocked && current.generation <= generation)
          if current.generation == generation && current.phase == .saved {
            try #require(current.treeSha256 == tree)
            if current.previewState == "ready" { return }
            try #require(current.previewState != "failed")
          }
          try #require(ContinuousClock.now < limit)
          try await Task.sleep(for: .milliseconds(100))
        }
      }
      try await ready(2, baseline.tree)
      let entry = URL(filePath: root.path).appending(path: edit)
      let updated = try Data("// New greeting.\n".utf8) + Data(contentsOf: entry)
      try updated.write(to: entry, options: .atomic)
      let revision = try await root.capture()
      try #require(revision.tree != baseline.tree)
      try await ready(3, revision.tree)
      try await checkPhone(writer, id, generation: 3, state: .ready)

      let backups = try await other.backups(.init())
      try #require(backups.backups.map(\.id) == [id])
      let history = try await other.history(.init(id: id))
      try #require(history.revisions.map(\.generation) == [3, 2, 1])
      #expect(history.revisions.map(\.treeSha256) == [revision.tree, baseline.tree, baseline.tree])
      expected.withLock {
        $0 = ["Restore revision 1 of project " + id.uuidString, baseline.tree, pin.absoluteString]
      }
      _ = try await other.restoreRevision(
        .init(id: id, generation: 1, treeSha256: baseline.tree, destination: copy.path))
      let restored = try await ProjectSourceRoot(path: copy.path).capture()
      #expect(restored.tree == baseline.tree && restored.contents == baseline.contents)
      #expect(expected.withLock { $0.isEmpty })
      #expect(try await other.status().projects.isEmpty)
      #expect(try await writer.projectStatus(id).treeSha256 == revision.tree)
      _ = try await mac.stop(id)
      try await waitForSync { try await mac.status().projects.first?.phase == .stopped }
      try await checkPhone(writer, id, generation: 4, state: .disabled)
    } catch {
      await mac.shutdown()
      await other.shutdown()
      throw error
    }
    await mac.shutdown()
    await other.shutdown()
  }

  @MainActor private func checkPhone(
    _ writer: HTTPHubAPI, _ id: UUID, generation: Int, state: PhonePreviewStatus.Summary.State
  ) async throws {
    let phone = try #require(
      PhonePreviewStatus(
        origin: LoopbackProjects.origin, configuration: LoopbackProjects.configuration()))
    defer { phone.forget() }
    let code = try await writer.hostedPhoneCode(id)
    await phone.open { code.code }
    let summary = try #require(phone.summary)
    #expect(summary.projectId == id && summary.generation == generation && summary.previewState == state)
  }
}
