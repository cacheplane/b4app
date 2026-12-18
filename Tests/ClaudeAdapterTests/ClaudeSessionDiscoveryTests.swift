import Darwin
import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

struct ClaudeSessionDiscoveryTests {
  private let owner = "owner@example.com"

  private func header(_ id: String, _ cwd: String = "/gone", sidechain: Bool = false) -> String {
    #"{"type":"user","sessionId":"\#(id)","cwd":"\#(cwd)","isSidechain":\#(sidechain),"message":{"content":"private text"}}"#
      + "\n"
  }

  @discardableResult
  private func write(
    _ rig: Rig, _ id: String, _ text: String? = nil, project: String = "-example",
    modified: TimeInterval = 100
  ) throws -> URL {
    let folder = URL(fileURLWithPath: rig.projects).appendingPathComponent(project)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("\(id).jsonl")
    try Data((text ?? header(id)).utf8).write(to: file)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: file.path)
    return file
  }

  @Test func onlyRootHeaderMetadataAndNoConversationOrWrites() async throws {
    let rig = try Rig()
    let prefix = #"{"type":"file-history-snapshot","cwd":"/misleading"}"# + "\n"
    let meta = #"{"type":"user","sessionId":"first","cwd":"/ignored","isMeta":true}"# + "\n"
    try write(rig, "first", prefix + meta + header("first", rig.workDir) + "{", modified: 200)
    try write(rig, "gone", header("gone").replacingOccurrences(of: "user", with: "assistant"))
    try write(rig, "child", project: "-example/first/subagents")
    try write(rig, ".hidden")
    try write(rig, "hidden", project: ".project")
    try write(rig, "not.safe")
    func manifest() throws -> [String: Data] {
      var files: [String: Data] = [:]
      for relative in try FileManager.default.subpathsOfDirectory(atPath: rig.projects) {
        let path = rig.projects + "/" + relative
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        if attributes[.type] as? FileAttributeType == .typeRegular {
          files[relative] = try Data(contentsOf: URL(fileURLWithPath: path))
        }
      }
      return files
    }
    let before = try manifest()
    let page = try await rig.adapter.discoverSessions(expectedScope: owner)
    #expect(page.items.map(\.nativeSessionId) == ["first", "gone"])
    #expect(page.items.map(\.workingDirectory) == [rig.workDir, "/gone"])
    #expect(page.items.first?.updatedAt == Timestamp.string(from: Date(timeIntervalSince1970: 200)))
    #expect(page.items.allSatisfy { $0.name == nil && !$0.busy && !$0.ambiguous })
    #expect(!page.limited)
    #expect(try rig.logLines().isEmpty)
    #expect(try manifest() == before)
    await rig.adapter.dispose()
  }

  @Test func skipsBadHeadersAndNeverFollowsLinksOrOpensPipes() async throws {
    let rig = try Rig()
    let file = try write(rig, "invalid")
    try Data([255, 10]).write(to: file)
    try write(rig, "mismatch", header("other"))
    try write(rig, "relative", header("relative", "somewhere"))
    try write(rig, "agent", header("agent", sidechain: true))
    try write(rig, "unrelated", #"{"type":"system","cwd":"/","sessionId":"unrelated"}"# + "\n")
    try write(rig, "huge", String(repeating: "x", count: 65536) + "\n" + header("huge"))
    try write(rig, "tail", String(header("tail").dropLast()))
    let external = URL(fileURLWithPath: rig.workDir).appendingPathComponent("linked.jsonl")
    try Data(header("linked").utf8).write(to: external)
    try FileManager.default.createSymbolicLink(
      atPath: rig.projects + "/alias", withDestinationPath: rig.workDir)
    try FileManager.default.createSymbolicLink(
      at: file.deletingLastPathComponent().appendingPathComponent("linked.jsonl"),
      withDestinationURL: external)
    #expect(mkfifo(rig.projects + "/-example/fifo.jsonl", 0o600) == 0)
    let page = try await rig.adapter.discoverSessions(expectedScope: owner)
    #expect(page.items.isEmpty)
    #expect(page.skipped >= 7)
    #expect(page.limited)
    await rig.adapter.dispose()
  }

  @Test func largeLibraryKeepsTheNewestAcrossProjects() async throws {
    let rig = try Rig()
    for i in 0..<1200 {
      try write(rig, "s\(i)", project: "-project\(i % 24)", modified: Double(i + 1))
    }
    let page = try await rig.adapter.discoverSessions(expectedScope: owner)
    #expect(page.limited)
    #expect(page.items.map(\.nativeSessionId) == (1100..<1200).reversed().map { "s\($0)" })
    await rig.adapter.dispose()
  }

  @Test func slowLoginChangeDiscardsThePreview() async throws {
    let email = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: email) }
    try Data(owner.utf8).write(to: email)
    let rig = try Rig(environment: [
      "FAKE_CLAUDE_EMAIL_FILE": email.path, "FAKE_CLAUDE_NEXT_EMAIL": "other@example.com",
      "FAKE_CLAUDE_SLOW_AUTH_FILE": email.path,
    ])
    let ref = NativeSessionRef(
      nativeSessionId: "chat", nativeScope: owner,
      importDirectory: URL(fileURLWithPath: "/tmp").standardizedFileURL.resolvingSymlinksInPath().path)
    try write(
      rig, "chat",
      #"{"type":"user","sessionId":"chat","cwd":"/tmp","uuid":"1","message":{"role":"user","content":"request"}}"#
        + "\n")
    let failure = await #expect(throws: WorkspaceError.self) { try await rig.adapter.previewSession(ref) }
    #expect(failure?.code == .identityChanged)
    await rig.adapter.dispose()
  }

  @Test func newestDistinctIDsWithDeterministicTiesAndOlderDuplicate() async throws {
    let rig = try Rig()
    for i in 0...100 { try write(rig, "s\(i)", modified: Double(i + 1)) }
    try write(rig, "s100", project: "-another", modified: 0)
    try write(rig, "other", modified: 101)
    let page = try await rig.adapter.discoverSessions(expectedScope: owner)
    #expect(page.items.count == 100)
    #expect(page.limited)
    #expect(page.items.first?.nativeSessionId == "other")
    #expect(page.items.last?.nativeSessionId == "s2")
    let duplicate = try #require(page.items.first { $0.nativeSessionId == "s100" })
    #expect(duplicate.ambiguous && duplicate.workingDirectory == nil)
    await rig.adapter.dispose()
  }

  @Test func writerEvidenceRequiresLiveMatchingPIDAndSessionAndIsReadAgain() async throws {
    let rig = try Rig()
    try write(rig, "busy")
    try write(rig, "idle")
    let dir = URL(fileURLWithPath: rig.projects).deletingLastPathComponent().appendingPathComponent(
      "sessions")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func register(_ pid: Int32, as file: Int32, session: String) throws {
      let record = try JSONSerialization.data(withJSONObject: ["pid": pid, "sessionId": session])
      try record.write(to: dir.appendingPathComponent("\(file).json"))
    }
    let pid = getpid()
    try register(pid, as: pid, session: "busy")
    try register(.max, as: .max, session: "idle")
    let page = try await rig.adapter.discoverSessions(expectedScope: owner)
    #expect(page.items.filter(\.busy).map(\.nativeSessionId) == ["busy"])
    #expect(ClaudeWriterRegistration.livePID("\(pid).json", excluding: pid) == nil)
    try register(.max, as: pid, session: "busy")
    let fresh = try await rig.adapter.discoverSessions(expectedScope: owner)
    #expect(fresh.items.allSatisfy { !$0.busy })
    try Data(count: 65537).write(to: dir.appendingPathComponent("\(pid).json"))
    let limited = try await rig.adapter.discoverSessions(expectedScope: owner)
    #expect(limited.limited && limited.items.isEmpty)
    await rig.adapter.dispose()
  }

  @Test func discoveryLimitsDoNotBlockAnUnrelatedImport() async throws {
    let rig = try Rig()
    let cwd = URL(fileURLWithPath: rig.workDir).resolvingSymlinksInPath().path
    let ref = NativeSessionRef(nativeSessionId: "target", nativeScope: owner, importDirectory: cwd)
    let row = header("target", cwd).replacingOccurrences(of: #""message""#, with: #""uuid":"u","message""#)
    try write(rig, "target", row)
    let dir = URL(fileURLWithPath: rig.projects).deletingLastPathComponent().appendingPathComponent(
      "sessions")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let record = try JSONSerialization.data(withJSONObject: [
      "pid": getpid(), "sessionId": "other", "extra": String(repeating: "a", count: 65536),
    ])
    try record.write(to: dir.appendingPathComponent("\(getpid()).json"))
    let snapshot = try await rig.adapter.loadSession(ref)
    #expect(snapshot.items.map(\.nativeItemId) == ["u"])
    await rig.adapter.dispose()
  }

  @Test func registrationBytesCountTowardReadLimit() async throws {
    let rig = try Rig()
    let dir = URL(fileURLWithPath: rig.projects).deletingLastPathComponent().appendingPathComponent(
      "sessions")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(count: 65536).write(to: dir.appendingPathComponent("\(getpid()).json"))
    let padded = String(repeating: "x", count: 65536)
    for i in 1...63 { try write(rig, "s\(i)", padded, modified: Double(i)) }
    try write(rig, "old", modified: 0)
    let page = try await rig.adapter.discoverSessions(expectedScope: owner)
    #expect(page.limited && page.items.isEmpty)
    await rig.adapter.dispose()
  }

  @Test func enforcesTotalReadAndEntryLimits() async throws {
    let rig = try Rig()
    let padded = String(repeating: "x", count: 65536)
    for i in 0...64 { try write(rig, "s\(i)", padded, modified: Double(i + 1)) }
    try write(rig, "old", modified: 0)
    let page = try await rig.adapter.discoverSessions(expectedScope: owner)
    #expect(page.limited && page.items.isEmpty)
    #expect(page.skipped == 64)
    let limited = try await ClaudeSessionDiscovery.scan(
      projects: rig.projects, deadline: .now + .seconds(5), entryLimit: 1)
    #expect(limited.limited && limited.items.isEmpty)
    let expired = try await ClaudeSessionDiscovery.scan(projects: rig.projects, deadline: .now)
    #expect(expired.limited && expired.items.isEmpty)
    await rig.adapter.dispose()
  }

  @Test func rejectsLinkedProjectsRootWithoutLeakingItsPath() async throws {
    let rig = try Rig()
    try write(rig, "external")
    let link = rig.workDir + "/private-link"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: rig.projects)
    let linked = try Rig(environment: ["FAKE_CLAUDE_PROJECTS": link])
    let error = await #expect(throws: WorkspaceError.self) {
      _ = try await linked.adapter.discoverSessions(expectedScope: owner)
    }
    #expect(error?.code == .endpointUnavailable)
    #expect(error?.message.contains(link) == false)
    await rig.adapter.dispose()
    await linked.adapter.dispose()
  }

  @Test func usesFreshScopeBeforeAndAfterScanAndRequiresAbsoluteRoot() async throws {
    let email = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: email) }
    try Data(owner.utf8).write(to: email)
    let rig = try Rig(environment: ["FAKE_CLAUDE_EMAIL_FILE": email.path])
    try write(rig, "good")
    _ = try await rig.adapter.discoverSessions(expectedScope: owner)
    try Data("other@example.com".utf8).write(to: email)
    let error = await #expect(throws: WorkspaceError.self) {
      _ = try await rig.adapter.discoverSessions(expectedScope: owner)
    }
    #expect(error?.code == .identityChanged)
    let relative = try Rig(environment: ["FAKE_CLAUDE_PROJECTS": "relative"])
    await #expect(throws: WorkspaceError.self) {
      _ = try await relative.adapter.discoverSessions(expectedScope: owner)
    }
    let change = try Rig(environment: [
      "FAKE_CLAUDE_EMAIL_FILE": email.path, "FAKE_CLAUDE_NEXT_EMAIL": "other@example.com",
    ])
    try Data(owner.utf8).write(to: email)
    let switched = await #expect(throws: WorkspaceError.self) {
      _ = try await change.adapter.discoverSessions(expectedScope: owner)
    }
    #expect(switched?.code == .identityChanged)
    await rig.adapter.dispose()
    await relative.adapter.dispose()
    await change.adapter.dispose()
  }

  @Test func cancellationStopsDiscovery() async throws {
    let rig = try Rig()
    let task = Task { try await rig.adapter.discoverSessions(expectedScope: owner) }
    task.cancel()
    await #expect(throws: CancellationError.self) { _ = try await task.value }
    await rig.adapter.dispose()
  }
}
