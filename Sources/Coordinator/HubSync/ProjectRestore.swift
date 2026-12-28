import Darwin
import Foundation
import WorkspaceProtocol
import WorkspaceSync

/// A single approved destination. Pin its existing parent across the prompt and download.
struct ProjectRestore: Sendable {
  private typealias Source = ProjectSourceRoot
  static let invalidRevision = WorkspaceError(
    .identityChanged, "Could not verify the requested backup. Refresh project history and try again.")
  private static let invalidFolder = WorkspaceError(
    .protocolInvalid, "Choose a new folder under a writable local folder without symbolic links.")
  private static let conflict = WorkspaceError(
    .ownedProcessConflict, "Choose a new folder outside watched projects and the Mac sync journal.")

  let path: String
  private let request: ProjectSyncRestore.Params
  private let journal: ProjectJournal
  private let watched: [Source]
  private let parent: FileHandle
  private let location: Source
  private let name: String

  init(_ request: ProjectSyncRestore.Params, journal: ProjectJournal, watched: [ProjectSourceRoot]) throws {
    guard (1..<Int.max).contains(request.generation),
      request.treeSha256.wholeMatch(of: /[0-9a-f]{64}/) != nil
    else { throw Self.invalidRevision }
    guard let path = try? Source.localPath(request.destination), let slash = path.utf8.lastIndex(of: 47),
      let location = try? Source(path: String(decoding: path.utf8[..<slash], as: UTF8.self))
    else { throw Self.invalidFolder }
    self.request = request
    self.journal = journal
    self.watched = watched
    self.path = path
    self.location = location
    name = String(decoding: path.utf8[slash...].dropFirst(), as: UTF8.self)
    let descriptor = open(location.path, Source.flags)
    guard descriptor >= 0 else { throw Self.invalidFolder }
    parent = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    try checkDestination()
  }

  // A file URL can still name a network share or a volume that ignores file ownership.
  static func supportsRestore(mountFlags: UInt32) -> Bool {
    mountFlags & UInt32(MNT_LOCAL) != 0 && mountFlags & UInt32(MNT_IGNORE_OWNERSHIP) == 0
  }

  private func checkDestination() throws {
    var info = stat()
    var volume = statfs()
    guard name.utf8.count <= 255, location.matchesDirectory(parent.fileDescriptor),
      fstatfs(parent.fileDescriptor, &volume) == 0, Self.supportsRestore(mountFlags: volume.f_flags),
      (try? Source(path: location.path)) == location
    else { throw Self.invalidFolder }
    guard fstatat(parent.fileDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT,
      !Source.overlaps(path, journal.directory), !watched.contains(where: { $0.overlaps(path) })
    else { throw Self.conflict }
    // Also exclude a watched folder that moved, or was reached through a volume alias.
    var protected = watched
    if let folder = try? Source(path: journal.directory) { protected.append(folder) }
    if protected.isEmpty { return }
    var ancestor = location.path
    while !ancestor.isEmpty {
      guard let current = try? Source(path: ancestor) else { throw Self.invalidFolder }
      guard !protected.contains(where: { current.sameFolder($0) }) else { throw Self.conflict }
      ancestor = String(ancestor.prefix(upTo: ancestor.lastIndex(of: "/") ?? ancestor.startIndex))
    }
  }

  /// Check every byte and every path before creating anything. Count duplicate content once per
  /// path against the expanded limit. A blob with no reference is an invalid response too.
  private func verify(_ revision: ProjectRevision) throws -> (directories: [String], bytes: Int) {
    guard revision.generation == request.generation, revision.treeSha256 == request.treeSha256,
      (1...Source.maxFiles).contains(revision.files.count), revision.blobs.count <= revision.files.count
    else { throw Self.invalidRevision }
    var total = 0
    var directories = Set<String>()
    var hashes = Set<String>()
    var npm = [String: Data]()
    for file in revision.files {
      guard LangSmithPack.validPath(file.path), !file.executable,
        (0...Source.maxFileBytes).contains(file.size), file.sha256.utf8.count == 64,
        let bytes = revision.blobs[file.sha256], bytes.count == file.size
      else { throw Self.invalidRevision }
      total += file.size
      guard total <= Source.maxTotalBytes, Source.digest(bytes) == file.sha256,
        DeploymentPackage.safeFile(file.path, bytes: bytes)
      else { throw Self.invalidRevision }
      hashes.insert(file.sha256)
      if file.path == "package.json" || file.path == "package-lock.json" { npm[file.path] = bytes }
      var folder = ""
      for component in file.path.split(separator: "/") {
        guard try Source.include(String(component), in: folder) else { throw Self.invalidRevision }
        if !folder.isEmpty {
          directories.insert(folder)
          guard directories.count + revision.files.count <= Source.maxEntries else {
            throw Self.invalidRevision
          }
          folder += "/"
        }
        folder += component
      }
    }
    try Source.validate(revision.files, npm: npm)
    guard hashes.count == revision.blobs.count,
      LangSmithDeployment.digest(revision.files) == request.treeSha256
    else { throw Self.invalidRevision }
    return (directories.sorted(), total)
  }

  @concurrent func publish(
    _ revision: ProjectRevision, gate: ScopeGate, authorize: @Sendable () async throws -> Void
  ) async throws -> ProjectRestoreReceipt {
    guard let verified = try? verify(revision) else { throw Self.invalidRevision }
    try checkDestination()
    try Self.checkOpen(gate)
    let directory = parent.fileDescriptor
    let temporary = ".b4-restore-\(UUID().uuidString)"
    let stage = try Created.makeDirectory(temporary, in: directory, name: temporary)
    var published = false
    defer { if !published { stage.removeIfOriginal(in: directory, name: temporary) } }
    let root = openat(directory, temporary, Source.flags)
    guard root >= 0 else { throw Self.invalidFolder }
    defer { close(root) }
    var stageInfo = stat()
    var parentInfo = stat()
    guard fstat(root, &stageInfo) == 0, fstat(directory, &parentInfo) == 0,
      stageInfo.st_dev == parentInfo.st_dev, stage.isPrivate(stageInfo)
    else { throw Self.invalidFolder }
    var made: [Created] = []
    defer {
      if !published {
        for entry in made.reversed() {
          try? Self.inParent(root, entry.path) { fd, leaf in
            entry.removeIfOriginal(in: fd, name: leaf)
          }
        }
      }
    }
    for folder in verified.directories {
      try Self.checkOpen(gate)
      try Self.inParent(root, folder) { fd, leaf in
        let entry = try Created.makeDirectory(folder, in: fd, name: leaf)
        made.append(entry)
        guard entry.volume == stage.volume else { throw Self.invalidFolder }
        try entry.verify(in: fd, name: leaf)
      }
    }
    for file in revision.files {
      try Self.checkOpen(gate)
      guard let data = revision.blobs[file.sha256] else { throw Self.invalidRevision }
      try Self.inParent(root, file.path) { fd, leaf in
        let flags = O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW_ANY
        let output = openat(fd, leaf, flags, mode_t(0o600))
        guard output >= 0 else { throw Self.invalidFolder }
        let handle = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        var info = stat()
        guard fstat(output, &info) == 0 else { throw Self.invalidFolder }
        let entry = Created(file.path, directory: false, info: info)
        made.append(entry)
        guard entry.volume == stage.volume, entry.isPrivate(info) else { throw Self.invalidFolder }
        do {
          try handle.write(contentsOf: data)
          try handle.close()
        } catch { throw Self.invalidFolder }
      }
    }

    try await authorize()
    // Re-read the exact inventory, including hidden entries and modes. A normal source capture
    // intentionally ignores unrelated files, which would be unsafe at this boundary.
    do {
      _ = try DeploymentPlan.verifyFiles(revision.files, root: root)
    } catch { throw Self.invalidRevision }
    for entry in made {
      try Self.inParent(root, entry.path) { fd, leaf in try entry.verify(in: fd, name: leaf) }
    }
    try checkDestination()
    try stage.verify(in: directory, name: temporary)
    try gate.publishIfOpen {
      guard
        renameatx_np(directory, temporary, directory, name, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0
      else { throw errno == EEXIST ? Self.conflict : Self.invalidFolder }
    }
    published = true
    return .init(
      id: request.id, generation: request.generation, treeSha256: request.treeSha256, destination: path,
      fileCount: revision.files.count, byteCount: verified.bytes)
  }

  private static func checkOpen(_ gate: ScopeGate) throws {
    guard !gate.isClosing, !Task.isCancelled else {
      throw WorkspaceError(.signedOut, "The account has closed.")
    }
  }

  /// Record identity at creation, before writing any source. A replacement with identical
  /// contents is still a different file and must survive a failed restore.
  private struct Created: Sendable {
    let path: String
    let volume: dev_t
    private let inode: ino_t
    private let generation: UInt32
    private let directory: Bool

    init(_ path: String, directory: Bool, info: stat) {
      self.path = path
      volume = info.st_dev
      inode = info.st_ino
      generation = info.st_gen
      self.directory = directory
    }

    static func makeDirectory(_ path: String, in parent: Int32, name: String) throws -> Self {
      var info = stat()
      guard mkdirat(parent, name, 0o700) == 0,
        fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0
      else { throw ProjectRestore.invalidFolder }
      return Self(path, directory: true, info: info)
    }

    private func matches(_ info: stat) -> Bool {
      info.st_dev == volume && info.st_ino == inode && info.st_gen == generation
        && info.st_uid == getuid() && info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG)
    }

    func isPrivate(_ info: stat) -> Bool {
      matches(info) && info.st_mode & 0o7777 == (directory ? 0o700 : 0o600)
        && (directory || info.st_nlink == 1)
    }

    func verify(in parent: Int32, name: String) throws {
      var info = stat()
      guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, isPrivate(info)
      else { throw ProjectRestore.invalidFolder }
    }

    // Permission changes invalidate publication but should not strand our own private files.
    func removeIfOriginal(in parent: Int32, name: String) {
      var info = stat()
      guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, matches(info) else { return }
      unlinkat(parent, name, directory ? AT_REMOVEDIR : 0)
    }
  }

  /// mkdirat and unlinkat have no no-follow argument for intermediate directories.
  private static func inParent(
    _ root: Int32, _ path: String, _ operation: (Int32, String) throws -> Void
  ) throws {
    guard let slash = path.lastIndex(of: "/") else { return try operation(root, path) }
    let folder = openat(root, String(path[..<slash]), Source.flags)
    guard folder >= 0 else { throw invalidFolder }
    defer { close(folder) }
    try operation(folder, String(path[slash...].dropFirst()))
  }
}
