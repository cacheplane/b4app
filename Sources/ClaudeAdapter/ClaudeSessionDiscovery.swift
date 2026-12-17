import Darwin
import Foundation
import WorkspacePlatform
import WorkspaceProtocol

/// A hint for an explicit import. No launch, snapshot projection, or cached account state.
enum ClaudeSessionDiscovery {
  static let openFlags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
  static let directoryFlags = openFlags | O_DIRECTORY
  private static let byteLimit = 4 * 1024 * 1024
  private static let headerLimit = 64 * 1024
  private static let unavailable = WorkspaceError(
    .endpointUnavailable, "Could not read Claude Code’s session folders.")
  private enum Limit: Error { case reached }

  static func discover(
    executable: String, environment: [String: String], expectedScope: String
  ) async throws -> NativeSessionPage {
    let deadline = ContinuousClock.now + SessionDiscoveryBudget.timeout
    func verifiedProjects() async throws -> String {
      try await Self.verifiedProjects(
        executable: executable, environment: environment, expectedScope: expectedScope, deadline: deadline)
    }
    let projects = try await verifiedProjects()
    let page = try await scan(projects: projects, deadline: deadline)
    guard ContinuousClock.now < deadline else { return NativeSessionPage(limited: true) }
    guard try await verifiedProjects() == projects else {
      throw WorkspaceError(.identityChanged, "The Claude Code profile changed during discovery.")
    }
    return page
  }

  static func verifiedProjects(
    executable: String, environment: [String: String], expectedScope: String,
    deadline: ContinuousClock.Instant
  ) async throws -> String {
    try Task.checkCancellation()
    let read = await ClaudeAuth.readStatus(
      executable: executable, environment: environment,
      timeout: max(.zero, ContinuousClock.now.duration(to: deadline)))
    try Task.checkCancellation()
    guard let status = read.status else {
      throw WorkspaceError(.incompatibleVersion, "Could not verify Claude Code’s account.")
    }
    let assessment = ClaudeAuth.assess(status, environment: environment)
    guard assessment.authStatus == .authenticated, let scope = assessment.nativeScope,
      !scope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw WorkspaceError(
        assessment.error?.code ?? .authRequired, "Sign in to verify the Claude Code account.")
    }
    guard scope == expectedScope else {
      throw WorkspaceError(
        .identityChanged, "The signed-in account has changed since this connection was checked.")
    }
    guard let projects = status.projectsDirectory, projects.hasPrefix("/"), !projects.utf8.contains(0)
    else { throw unavailable }
    return projects
  }

  /// Count every entry, including unrelated files, without materializing a directory listing.
  static func visit(
    _ directory: Int32, deadline: ContinuousClock.Instant, _ body: (String) throws -> Void
  ) throws {
    let copy = dup(directory)
    guard copy >= 0 else { throw unavailable }
    guard let stream = fdopendir(copy) else { close(copy); throw unavailable }
    defer { closedir(stream) }
    while true {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw Limit.reached }
      errno = 0
      guard let entry = readdir(stream) else {
        guard errno == 0 else { throw unavailable }
        return
      }
      let length = Int(entry.pointee.d_namlen)
      let name = withUnsafeBytes(of: &entry.pointee.d_name) {
        String(validating: $0.prefix(length), as: UTF8.self)
      }
      if name != "." && name != ".." { try body(name ?? "") }
    }
  }

  static func regular(_ directory: Int32, _ name: String) -> stat? {
    var info = stat()
    guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG
    else { return nil }
    return info
  }

  /// Recheck the selected inode on the descriptor. A replacement FIFO must not block open.
  private static func prefix(_ directory: Int32, _ name: String, info: stat, limit: Int) -> Data? {
    let fd = openat(directory, name, openFlags)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var opened = stat()
    guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
      info.st_dev == opened.st_dev, info.st_ino == opened.st_ino
    else { return nil }
    var bytes = Data(count: limit)
    let count = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, limit) }
    guard count >= 0 else { return nil }
    bytes.count = count
    return bytes
  }

  private struct Transcript {
    let id: String
    let project: String
    let info: stat
    var ambiguous = false
    var modified: Date {
      let time = info.st_mtimespec
      return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
    }
    func newer(than other: Self) -> Bool {
      modified == other.modified ? id < other.id : modified > other.modified
    }
  }

  /// Keep paths for the newest distinct IDs only. An older, discarded copy still blocks the ID.
  private struct Recent {
    var seen = Set<String>()
    var files: [Transcript] = []

    mutating func insert(_ file: Transcript) {
      var next = file
      if !seen.insert(file.id).inserted {
        next.ambiguous = true
        if let index = files.firstIndex(where: { $0.id == file.id }) {
          if !file.newer(than: files[index]) { files[index].ambiguous = true; return }
          files.remove(at: index)
        }
      }
      let index = files.firstIndex(where: { next.newer(than: $0) }) ?? files.count
      files.insert(next, at: index)
      if files.count > SessionDiscoveryBudget.maxItems { files.removeLast() }
    }
  }

  @concurrent
  static func scan(
    projects: String, deadline: ContinuousClock.Instant, entryLimit: Int = 10_000
  ) async throws -> NativeSessionPage {
    try Task.checkCancellation()
    let root = Darwin.open(URL(fileURLWithPath: projects, isDirectory: true).path, directoryFlags)
    guard root >= 0 else { throw unavailable }
    defer { close(root) }
    var page = NativeSessionPage()
    var recent = Recent()
    var remaining = entryLimit
    func countEntry() throws {
      guard remaining > 0 else { throw Limit.reached }
      remaining -= 1
    }
    do {
      try visit(root, deadline: deadline) { project in
        try countEntry()
        guard !project.isEmpty, !project.hasPrefix(".") else { return }
        let folder = openat(root, project, directoryFlags)
        guard folder >= 0 else {
          if errno != ENOTDIR && errno != ELOOP { page.skipped += 1 }
          return
        }
        defer { close(folder) }
        try visit(folder, deadline: deadline) { name in
          try countEntry()
          guard name.hasSuffix(".jsonl") else { return }
          let id = String(name.dropLast(6))
          guard id.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil else { return }
          guard let info = regular(folder, name) else { page.skipped += 1; return }
          recent.insert(Transcript(id: id, project: project, info: info))
        }
      }
    } catch Limit.reached { page.limited = true }
    if recent.seen.count > recent.files.count { page.limited = true }
    do {
      let writers = try registeredWriters(projects: projects, deadline: deadline)
      var remainingBytes = byteLimit - writers.bytes
      for file in recent.files {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw Limit.reached }
        var item = NativeSessionSummary(
          nativeSessionId: file.id, workingDirectory: nil,
          updatedAt: Timestamp.string(from: file.modified), busy: writers.ids.contains(file.id),
          ambiguous: file.ambiguous)
        if !file.ambiguous {
          guard remainingBytes > 0 else { throw Limit.reached }
          let folder = openat(root, file.project, directoryFlags)
          guard folder >= 0 else { page.skipped += 1; continue }
          defer { close(folder) }
          let limit = min(headerLimit, remainingBytes)
          guard let data = prefix(folder, file.id + ".jsonl", info: file.info, limit: limit)
          else { page.skipped += 1; continue }
          remainingBytes -= data.count
          guard let cwd = try workingDirectory(data, id: file.id) else {
            if file.info.st_size > limit { page.limited = true }
            page.skipped += 1
            continue
          }
          item.workingDirectory = cwd
        }
        page.items.append(item)
      }
    } catch Limit.reached { page.limited = true }
    return page
  }

  private struct Header: Decodable {
    let type: String
    let isSidechain: Bool?
    let isMeta: Bool?
    let sessionId: String?
    let cwd: String?
  }

  /// Only complete lines up to the first root message count. Ignore the rest, even a torn tail.
  static func workingDirectory(_ data: Data, id: String, verifyingSelection: Bool = false) throws -> String? {
    var rest = data[...]
    while let end = rest.firstIndex(of: 10) {
      try Task.checkCancellation()
      let line = rest[..<end]
      rest = rest[(end + 1)...]
      if line.isEmpty { continue }
      guard String(validating: line, as: UTF8.self) != nil,
        let row = try? JSONDecoder().decode(Header.self, from: line)
      else { return nil }
      guard row.type == "user" || row.type == "assistant", row.isSidechain != true, row.isMeta != true else {
        continue
      }
      if verifyingSelection, let actual = row.sessionId, actual != id { throw SessionPreviewBudget.changed }
      guard row.sessionId == id, let cwd = row.cwd, cwd.hasPrefix("/"), !cwd.utf8.contains(0) else {
        return nil
      }
      return cwd
    }
    return nil
  }

  static func registeredWriters(
    projects: String, deadline: ContinuousClock.Instant
  ) throws -> (ids: Set<String>, bytes: Int) {
    let sessions = URL(fileURLWithPath: projects, isDirectory: true).deletingLastPathComponent()
      .appendingPathComponent("sessions", isDirectory: true)
    let folder = Darwin.open(sessions.path, directoryFlags)
    guard folder >= 0 else {
      if errno == ENOENT { return ([], 0) }
      throw unavailable
    }
    defer { close(folder) }
    var writers = Set<String>()
    var remaining = 1024
    var bytes = 0
    try visit(folder, deadline: deadline) { file in
      guard remaining > 0 else { throw Limit.reached }
      remaining -= 1
      guard let pid = ClaudeWriterRegistration.livePID(file),
        let info = regular(folder, file)
      else { return }
      let limit = min(headerLimit, byteLimit - bytes)
      guard limit > 0, info.st_size <= limit else { throw Limit.reached }
      guard let data = prefix(folder, file, info: info, limit: limit) else { return }
      bytes += data.count
      if let id = ClaudeWriterRegistration.session(in: data, pid: pid) { writers.insert(id) }
    }
    return (writers, bytes)
  }
}

/// Claude Code 2.1.282 publishes sessions/<pid>.json beside projects. D-302 is positive
/// evidence only. Discovery takes one sample and each import operation checks again.
struct ClaudeWriterRegistration: Decodable {
  private let pid: Int32
  private let sessionId: String

  static func livePID(_ file: String, excluding ownPID: Int32? = nil) -> Int32? {
    guard file.hasSuffix(".json"), let pid = Int32(file.dropLast(5)), file == "\(pid).json",
      pid > 0, pid != ownPID, ProcessInspector.isAlive(pid: pid)
    else { return nil }
    return pid
  }

  static func session(in data: Data, pid: Int32) -> String? {
    guard let owner = try? JSONDecoder().decode(Self.self, from: data), owner.pid == pid else { return nil }
    return owner.sessionId
  }
}
