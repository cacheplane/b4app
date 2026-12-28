import CryptoKit
import Darwin
import Foundation
import WorkspaceProtocol

/// Match the standalone B4 capture recipe. Never call the selected folder's CLI, hooks or config.
/// Opening every descendant relative to a pinned directory with O_NOFOLLOW_ANY also rejects a
/// directory swapped for a symbolic link between enumeration and the read.
struct ProjectSourceRoot: Sendable, Codable, Equatable {
  let path: String
  private let volume: dev_t
  private let inode: ino_t
  private static let flags = O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY
  static let unsafe = WorkspaceError(
    .protocolInvalid,
    "Check the project folder, lockfile, file sizes, permissions and exclusions. Remove links and credential literals."
  )
  static let changed = WorkspaceError(
    .identityChanged, "The source changed during capture or the original folder is missing.")

  init(path: String) throws {
    let local = DeploymentPack.localPath(path.hasSuffix("/") ? String(path.dropLast()) : path)
    guard local.hasPrefix("/"), local.utf8.count <= 3800,
      local.rangeOfCharacter(from: .controlCharacters) == nil,
      local.dropFirst().split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
        !$0.isEmpty && $0 != "." && $0 != ".."
      })
    else { throw Self.unsafe }
    let fd = open(local, Self.flags)
    guard fd >= 0 else { throw Self.unsafe }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw Self.unsafe }
    self.path = local
    volume = info.st_dev
    inode = info.st_ino
  }

  func sameFolder(_ other: Self) -> Bool { volume == other.volume && inode == other.inode }

  /// Also compare location, since a replacement folder has a new inode. Keep
  /// overlapping paths off the watch list even on case-insensitive Mac volumes.
  func overlaps(_ location: String) -> Bool {
    let first = path.lowercased() + "/"
    let second = location.lowercased() + "/"
    return first.hasPrefix(second) || second.hasPrefix(first)
  }

  struct Snapshot: Sendable {
    let tree: String
    let files: [LangSmithPack.File]
    let contents: [String: Data]
    let policy: String
    let fingerprint: Fingerprint
  }

  /// All eligible components, including each enclosing directory, have to survive the second
  /// walk. The poller waits for two matching content fingerprints before sending anything.
  struct Fingerprint: Sendable {
    fileprivate let entries: [String: Entry]
  }

  /// Fast idle poll. Directory and file metadata are only a hint to skip work.
  /// A full content scan still precedes each upload and periodic status refresh.
  @concurrent func matches(_ fingerprint: Fingerprint) async throws -> Bool {
    let root = open(path, Self.flags)
    guard root >= 0 else { throw Self.changed }
    defer { close(root) }
    return try inventory(root) == fingerprint.entries
  }

  fileprivate struct Entry: Equatable, Sendable {
    let volume: dev_t
    let inode: ino_t
    let size: Int
    let seconds: Int
    let nanos: Int
    let directory: Bool

    init(_ info: stat) {
      volume = info.st_dev
      inode = info.st_ino
      size = Int(info.st_size)
      seconds = info.st_ctimespec.tv_sec
      nanos = info.st_ctimespec.tv_nsec
      directory = info.st_mode & S_IFMT == S_IFDIR
    }
  }

  @concurrent func capture() async throws -> Snapshot {
    let root = open(path, Self.flags)
    guard root >= 0 else { throw Self.changed }
    defer { close(root) }
    let before = try inventory(root)
    var contents = [String: Data]()
    var files = [LangSmithPack.File]()
    var npm = [String: Data]()
    for name in before.keys.sorted() {
      guard let entry = before[name], !entry.directory else { continue }
      try Task.checkCancellation()
      let claimed = LangSmithPack.File(path: name, sha256: "", size: entry.size, executable: false)
      let bytes = try DeploymentPlan.readFile(in: root, name: name, expected: claimed)
      guard DeploymentPackage.safeFile(name, bytes: bytes) else { throw Self.unsafe }
      if name == "package.json" || name == "package-lock.json" { npm[name] = bytes }
      let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
      files.append(.init(path: name, sha256: digest, size: bytes.count, executable: false))
      contents[digest] = bytes
    }
    guard before["b4.config.ts"] != nil, files.contains(where: { $0.path.hasPrefix("src/app/") }),
      DeploymentPackage.standaloneNpm(npm)
    else { throw Self.unsafe }
    try LangSmithPack.checkConflicts(files)
    guard before == (try inventory(root)), try Self(path: path) == self else { throw Self.changed }
    // Re-authorize previewing if dependencies or the security boundary change.
    let policy = files.filter {
      !$0.path.hasPrefix("src/app/") && !$0.path.hasPrefix("test/") && !$0.path.hasPrefix("tests/")
    }
    return Snapshot(
      tree: LangSmithDeployment.digest(files), files: files, contents: contents,
      policy: LangSmithDeployment.digest(policy), fingerprint: Fingerprint(entries: before))
  }

  private func inventory(_ root: Int32) throws -> [String: Entry] {
    var entries = [String: Entry]()
    var pending = [""]
    var visits = 0
    var total = 0
    var count = 0
    while let folder = pending.popLast() {
      try Task.checkCancellation()
      let descriptor = openat(root, folder.isEmpty ? "." : folder, Self.flags)
      guard descriptor >= 0 else { throw Self.changed }
      guard let stream = fdopendir(descriptor) else { close(descriptor); throw Self.changed }
      defer { closedir(stream) }
      var info = stat()
      guard fstat(descriptor, &info) == 0, info.st_dev == volume,
        folder.isEmpty ? info.st_ino == inode : entries[folder] == Entry(info)
      else { throw Self.changed }
      entries[folder] = Entry(info)
      while true {
        errno = 0
        guard let item = readdir(stream) else {
          guard errno == 0 else { throw Self.changed }
          break
        }
        let size = Int(item.pointee.d_namlen)
        let name = withUnsafeBytes(of: &item.pointee.d_name) {
          String(decoding: $0.prefix(size), as: UTF8.self)
        }
        if name == "." || name == ".." { continue }
        visits += 1
        guard visits <= 4000 else { throw Self.unsafe }
        guard try Self.include(name, in: folder) else { continue }
        let path = folder.isEmpty ? name : folder + "/" + name
        guard LangSmithPack.validPath(path), fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
          info.st_dev == volume
        else { throw Self.unsafe }
        let entry = Entry(info)
        if folder.isEmpty && Self.folders.contains(name) != entry.directory { throw Self.unsafe }
        if entry.directory {
          pending.append(path)
        } else {
          guard info.st_mode & S_IFMT == S_IFREG else { throw Self.unsafe }
          guard name.contains(#/\.(?:[cm]?[jt]s|[jt]sx|json|txt|md)$/#) else { continue }
          count += 1
          total += entry.size
          guard count <= 1000, entry.size <= 2_097_152, total <= 8_388_608,
            info.st_nlink == 1, info.st_mode & 0o111 == 0
          else { throw Self.unsafe }
        }
        entries[path] = entry
      }
    }
    return entries
  }

  private static let folders = ["src", "test", "tests"]

  private static func include(_ name: String, in folder: String) throws -> Bool {
    let lower = name.lowercased()
    if [
      "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml", "pnpm-lock.yml", "bun.lockb", "bun.lock",
      "deno.lock",
    ].contains(lower) {
      throw unsafe
    }
    if folder.isEmpty {
      guard lower.wholeMatch(of: #/(?:middleware|thread-access)\.[jt]s/#) == nil else { throw unsafe }
      return folders.contains(name)
        || ["package.json", "package-lock.json", "b4.config.ts", "tsconfig.json", "AGENTS.md"].contains(name)
    }
    guard lower != "package.json", lower != "package-lock.json" else { throw unsafe }
    if lower.hasPrefix(".")
      || lower.contains(
        #/^(?:node_modules|workspace|dist|build|coverage|logs?|cache|credentials?|secrets?|keys?)(?:\.|$)/#)
    {
      if folder.contains(#/^src\/(?:app|tools)(?:\/|$)/#) { throw unsafe }
      return false
    }
    return true
  }
}
