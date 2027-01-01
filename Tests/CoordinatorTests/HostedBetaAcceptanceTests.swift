import Darwin
import Foundation
import Testing
import WorkspaceProtocol
import WorkspaceStorage
import WorkspaceSync

@testable import Coordinator

/// Legacy isolated HTTPS operator exercise only. The shared beta requires a reviewed offer.
/// Uses two separate Mac registrations on the same synthetic account.
/// A successful run requests one preview. An interrupted run resumes the same writer session.
struct HostedBetaAcceptanceTests {
  private static let env = ProcessInfo.processInfo.environment
  private static let enabled =
    env["B4_PROJECT_TEST_MODE"] == "private-https" && env["CI"] == nil && env["GITHUB_ACTIONS"] == nil
  private static let baseline = "b48f73e0e181bcc2ec4961b79753b50c2ca4a7d25b40cd7a16068f5fe23e74b4"
  private static let edit = "6b49dd1e25769714cd6a496d6cbde12da43d89e0e6f5e72b63d5d0ecf64c98aa"
  private enum Failure: Error {
    case input, enroll, account, backup, sync, restore, preview, phone, awaitingPause, pause, logout
  }

  private struct Clients: Codable {
    let origin: URL
    let project: UUID
    let writer: String
    let reader: String
  }

  /// Never follow links or replace existing files. Keep the run directory open throughout.
  private struct Run {
    let directory: Int32

    init(_ path: String) throws {
      let fd = open(
        try ProjectSourceRoot.localPath(path), O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
      var info = stat()
      guard fd >= 0, fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700 else {
        if fd >= 0 { close(fd) }
        throw Failure.input
      }
      directory = fd
    }

    func read(_ name: String) throws -> Data? {
      let fd = openat(directory, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
      if fd < 0 && errno == ENOENT { return nil }
      guard fd >= 0 else { throw Failure.input }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? file.close() }
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
        info.st_nlink == 1, info.st_mode & 0o777 == 0o600, info.st_size > 0, info.st_size < 4096,
        let data = try file.read(upToCount: 4096), data.count == info.st_size
      else { throw Failure.input }
      return data
    }

    func write(_ name: String, _ data: Data) throws {
      let fd = openat(
        directory, name, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW_ANY | O_CLOEXEC, mode_t(0o600))
      guard fd >= 0 else { throw Failure.input }
      let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? file.close() }
      try file.write(contentsOf: data)
      try file.synchronize()
    }

    func invite(_ name: String) throws -> String {
      guard let bytes = try read(name), let input = String(data: bytes, encoding: .utf8),
        let code = HubURL.hostedInvite(input)
      else { throw Failure.input }
      return code
    }

    func clients(_ origin: URL, _ project: UUID) async throws -> Clients {
      let stored = try read("clients.json")
      if HostedBetaAcceptanceTests.env["B4_HOSTED_RESUME"] == "yes" {
        guard let stored, let saved = try? JSONDecoder().decode(Clients.self, from: stored),
          saved.origin.absoluteString == origin.absoluteString, saved.project == project,
          !saved.writer.isEmpty, !saved.reader.isEmpty, saved.writer != saved.reader
        else { throw Failure.input }
        return saved
      }
      guard stored == nil, try read("ready-2") == nil, try read("pause-2") == nil else {
        throw Failure.input
      }
      let writer = try invite("writer")
      let reader = try invite("reader")
      guard writer != reader else { throw Failure.input }
      let hub = HTTPHubAPI(baseURL: origin, token: { nil }, hostedOrigin: origin)
      func register(_ code: String) async throws -> EnrollResponse {
        try await hub.enroll(.init(code: code, deviceName: HubURL.hostedMacLabel(), platform: "macos"))
      }
      let first = try await register(writer)
      do {
        let second = try await register(reader)
        do {
          guard first.deviceId != second.deviceId, first.token != second.token else { throw Failure.enroll }
          let clients = Clients(origin: origin, project: project, writer: first.token, reader: second.token)
          try write("clients.json", JSONEncoder().encode(clients))
          return clients
        } catch {
          try? await HTTPHubAPI(baseURL: origin, token: { second.token }, hostedOrigin: origin).endSession()
          throw Failure.enroll
        }
      } catch {
        try? await HTTPHubAPI(baseURL: origin, token: { first.token }, hostedOrigin: origin).endSession()
        throw Failure.enroll
      }
    }
  }

  @Test func hostedRunRefusesLinksAndPermissiveFilesOffline() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let run = try Run(folder.path)
    defer { close(run.directory) }
    try run.write("writer", Data("BCDF2345\n".utf8))
    #expect(try run.invite("writer") == "BCDF2345")
    #expect(throws: Failure.self) { try run.write("writer", Data("new".utf8)) }
    try FileManager.default.createSymbolicLink(
      at: folder.appending(path: "reader"), withDestinationURL: folder.appending(path: "writer"))
    #expect(throws: Failure.self) { try run.invite("reader") }
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o644], ofItemAtPath: folder.appending(path: "writer").path)
    #expect(throws: Failure.self) { try run.invite("writer") }
  }

  // Refuse the shared service before reading any invite or enrolling either Mac.
  private static func isolatedOrigin(_ pin: String) -> URL? {
    guard pin != "https://hub.test.b4.run" else { return nil }
    return HubURL.hostedOrigin(pin)
  }

  @Test func legacyTrialRefusesTheSharedBetaOffline() {
    #expect(Self.isolatedOrigin("https://hub.test.b4.run") == nil)
    #expect(Self.isolatedOrigin("https://hub.b4.run") == nil)
    #expect(Self.isolatedOrigin("https://preview.test.b4.run") != nil)
  }

  // The edited copy has a pinned, nonstarter tree. It can also serve as a
  // general project before its first save in the local shared-beta rehearsal.
  static func editedSample(
    _ source: String, in scratch: URL
  ) async throws -> (
    ProjectSourceRoot.Snapshot, ProjectSourceRoot, ProjectSourceRoot.Snapshot
  ) {
    let folder = scratch.appending(path: "Writer")
    let original = try await ProjectSourceRoot(path: source).capture()
    guard original.tree == Self.baseline else { throw Failure.input }
    for file in original.files {
      let target = folder.appending(path: file.path)
      try FileManager.default.createDirectory(
        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      guard let bytes = original.contents[file.sha256] else { throw Failure.input }
      try bytes.write(to: target)
    }
    let entry = folder.appending(path: "src/app/release-notes/index.ts")
    let text = try String(contentsOf: entry, encoding: .utf8)
    let updated = text.replacingOccurrences(of: "from the changes.", with: "as a bullet list.")
    try Data(updated.utf8).write(to: entry, options: .atomic)
    let root = try ProjectSourceRoot(path: folder.path)
    let edit = try await root.capture()
    guard edit.tree == Self.edit else { throw Failure.input }
    return (original, root, edit)
  }

  @Test(.enabled(if: enabled)) func twoMacsAndPhone() async throws {
    guard let pin = Self.env["B4_HOSTED_ORIGIN"], let origin = Self.isolatedOrigin(pin),
      let raw = Self.env["B4_PROJECT_TEST_ID"], let project = UUID(uuidString: raw),
      let path = Self.env["B4_HOSTED_INVITES"], let source = Self.env["B4_PROJECT_TEST_SOURCE"]
    else { throw Failure.input }
    let run = try Run(path)
    defer { close(run.directory) }
    let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(
      at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: scratch) }
    let (original, root, edit) = try await Self.editedSample(source, in: scratch)

    var stage = Failure.enroll
    do {
      let clients = try await run.clients(origin, project)
      let writer = HTTPHubAPI(baseURL: origin, token: { clients.writer }, hostedOrigin: origin)
      let reader = HTTPHubAPI(baseURL: origin, token: { clients.reader }, hostedOrigin: origin)
      stage = .account
      var first = try await writer.me()
      let second = try await reader.me()
      guard first.userId != nil, first.orgId != nil, first.orgId == second.orgId,
        first.userId == second.userId, first.deviceId != second.deviceId,
        first.platform == "macos", second.platform == "macos"
      else { throw stage }
      if !first.onboarded { first = try await writer.setProfile(.init(fullName: "Private Beta")) }
      guard first.onboarded else { throw stage }
      print("Hosted acceptance · Two Mac registrations verified on one test account.")
      stage = .backup
      var head: ProjectHead
      do {
        head = try await writer.projectStatus(project)
        guard Self.env["B4_HOSTED_RESUME"] == "yes" else { throw stage }
      } catch let error as HubError where error.status == 404 {
        var plan = ProjectManifest(
          id: UUID(), generation: 0, tree: original.tree, files: original.files, preview: false)
        let missing = try await writer.planProject(project, manifest: plan)
        guard Set(missing.missing).isSubset(of: original.contents.keys) else { throw stage }
        plan.blobs = original.contents.filter { missing.missing.contains($0.key) }
        head = try await writer.commitProject(project, manifest: plan)
      }
      if head.generation == 1 {
        guard head.treeSha256 == Self.baseline, head.previewState == "disabled" else { throw stage }
        stage = .sync
        try await uploadEdit(project, head, root, edit.policy, first, scratch, origin, writer)
        head = try await writer.projectStatus(project)
      }
      guard head.treeSha256 == Self.edit, head.generation == 2 || head.generation == 3 else { throw stage }
      stage = .restore
      let history = try await reader.projectHistory(project, before: nil)
      guard history.revisions.map(\.generation) == [2, 1],
        history.revisions.map(\.treeSha256) == [Self.edit, Self.baseline]
      else { throw stage }
      let restored = try await reader.projectRevision(project, generation: 2)
      guard restored.treeSha256 == Self.edit, restored.blobs == edit.contents,
        LangSmithDeployment.digest(restored.files) == Self.edit
      else { throw stage }
      print("Hosted acceptance · Generation 1 backed up. Second Mac verified edited generation 2.")

      if head.generation == 2 {
        stage = .preview
        let deadline = ContinuousClock.now + .seconds(600)
        while head.previewState != "ready" {
          guard ["queued", "building", "submitting", "unconfirmed"].contains(head.previewState),
            ContinuousClock.now < deadline
          else { throw stage }
          try await Task.sleep(for: .seconds(5))
          head = try await writer.projectStatus(project)
          guard head.generation == 2, head.treeSha256 == Self.edit else { throw stage }
        }
        stage = .phone
        try await verifyPhone(writer, project, origin, generation: 2, state: .ready)
        print("Hosted acceptance · Phone verified ready generation 2. Awaiting operator pause.")
        stage = .awaitingPause
        let proof = Data((Self.edit + "\n").utf8)
        if try run.read("ready-2") == nil { try run.write("ready-2", proof) }
        guard try run.read("ready-2") == proof else { throw stage }
        let limit = ContinuousClock.now + .seconds(600)
        while try run.read("pause-2") == nil {
          guard ContinuousClock.now < limit else { throw stage }
          try await Task.sleep(for: .seconds(2))
        }
        guard try run.read("pause-2") == proof else { throw stage }
        stage = .pause
        let current = try await writer.projectStatus(project)
        guard current.generation == 2, current.treeSha256 == Self.edit, current.previewState == "ready"
        else { throw stage }
        head = try await writer.pauseProject(project, requestID: UUID())
      }
      guard head.generation == 3, head.previewState == "disabled", head.treeSha256 == Self.edit else {
        throw Failure.pause
      }
      stage = .phone
      try await verifyPhone(writer, project, origin, generation: 3, state: .disabled)
      stage = .logout
      try await reader.endSession()
      try await writer.endSession()
      guard unlinkat(run.directory, "clients.json", 0) == 0 else { throw stage }
      print("Hosted acceptance · Phone verified pause at generation 3. Both sessions ended.")
    } catch let error as HubError {
      print("Hosted acceptance · HTTP \(error.status) during \(stage).")
      throw stage
    } catch {
      throw stage
    }
  }

  private func uploadEdit(
    _ id: UUID, _ head: ProjectHead, _ root: ProjectSourceRoot, _ policy: String, _ identity: MeResponse,
    _ scratch: URL, _ origin: URL, _ writer: HTTPHubAPI
  ) async throws {
    let account = AccountRow(
      id: "writer", hubURL: origin.absoluteString, hubUserId: identity.userId ?? "",
      deviceId: identity.deviceId, database: "fixture", displayName: "", orgName: "")
    let journal = ProjectJournal(directory: scratch.path, account: account)
    var record = ProjectJournal.Record(id: id, root: root, preview: false, policy: policy)
    try record.observe(head)
    record.phase = .stopped
    try journal.write([id: record])
    let watcher = ProjectWatcher(
      journal: journal, gate: ScopeGate(), hubURL: origin.absoluteString,
      client: { writer }, approve: { _ in true }, interval: .milliseconds(250))
    do {
      try await watcher.restore()
      let receipt = try await watcher.start(.init(project: root.path, preview: true))
      guard receipt.id == id else { throw Failure.sync }
      let deadline = ContinuousClock.now + .seconds(90)
      while true {
        guard let status = try await watcher.status().projects.first, status.phase != .blocked,
          ContinuousClock.now < deadline
        else { throw Failure.sync }
        if status.phase == .saved {
          guard status.generation == 2, status.treeSha256 == Self.edit else { throw Failure.sync }
          break
        }
        try await Task.sleep(for: .seconds(1))
      }
    } catch {
      await watcher.shutdown()
      throw error
    }
    await watcher.shutdown()
  }

  @MainActor private func verifyPhone(
    _ writer: HTTPHubAPI, _ project: UUID, _ origin: URL, generation: Int,
    state: PhonePreviewStatus.Summary.State
  ) async throws {
    let code = try await writer.hostedPhoneCode(project)
    guard let phone = PhonePreviewStatus(origin: origin.absoluteString) else { throw Failure.phone }
    defer { phone.forget() }
    await phone.open { code.code }
    guard let summary = phone.summary, summary.projectId == project, summary.generation == generation,
      summary.previewState == state
    else { throw Failure.phone }
  }
}
