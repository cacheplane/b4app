import CryptoKit
import Darwin
import Foundation
import WorkspaceProtocol

/// A read-only comparison of one local stage against an external pack report.
/// Capture the verified bytes once. Only this in-memory snapshot can be archived.
package enum DeploymentPlan {
  package enum Invalid: Error { case report, stage }

  private static let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY

  /// Reading and hashing a selected folder runs off the router actor, inside
  /// the current account's admission gate. Never echo local paths or file data.
  @concurrent
  static func inspect(_ params: DeploymentInspect.Params) async throws -> DeploymentInspection {
    for path in [params.stage, params.report] {
      guard path.hasPrefix("/"), path.utf8.count <= 4096,
        path.rangeOfCharacter(from: .controlCharacters) == nil
      else {
        throw WorkspaceError(.protocolInvalid, "Select the package folder and report on this Mac.")
      }
    }
    let pack: LangSmithPack
    do {
      pack = try review(
        stage: URL(filePath: params.stage, directoryHint: .isDirectory),
        report: URL(filePath: params.report, directoryHint: .notDirectory))
    } catch Invalid.report {
      throw WorkspaceError(.protocolInvalid, "Select the original JSON report from b4 pack.")
    } catch {
      throw WorkspaceError(
        .protocolInvalid,
        "The package is unreadable or differs from the report. Check both inputs or pack again.")
    }
    return DeploymentInspection(
      graphs: pack.graphs.keys.sorted(), fileCount: pack.files.count, treeSha256: pack.treeSha256,
      recipeSha256: pack.recipeSha256, stageSha256: pack.stageSha256)
  }

  package static func review(stage: URL, report: URL) throws -> LangSmithPack {
    try capture(stage: stage, report: report).pack
  }

  struct Snapshot: Sendable {
    let pack: LangSmithPack
    let contents: [String: Data]
  }

  static func capture(stage: URL, report: URL) throws -> Snapshot {
    let pack: LangSmithPack
    do {
      let bytes = try readFile(in: AT_FDCWD, name: path(report), expected: nil)
      pack = try LangSmithPack(json: bytes)
      try validateInventory(pack)
    } catch {
      throw Invalid.report
    }
    let stagePath = try path(stage)
    let root = open(stagePath, flags | O_DIRECTORY)
    guard root >= 0 else { throw Invalid.stage }
    defer { close(root) }
    let start = try metadata(root)
    let contents = try verifyFiles(pack.files, root: root, configGraphs: pack.configGraphs)
    try checkUnchanged(root, before: start)
    let current = open(stagePath, flags | O_DIRECTORY)
    guard current >= 0 else { throw Invalid.stage }
    defer { close(current) }
    let end = try metadata(current)
    guard start.st_ino == end.st_ino, start.st_dev == end.st_dev else { throw Invalid.stage }
    return Snapshot(pack: pack, contents: contents)
  }

  private static func path(_ url: URL) throws -> String {
    let path = url.path
    guard url.isFileURL, path.hasPrefix("/"), !path.utf8.contains(0) else { throw Invalid.stage }
    // Use the real macOS temporary roots so the no-follow open can reject
    // symlinks anywhere in a user-supplied path, including a parent directory.
    if path.hasPrefix("/tmp/") || path.hasPrefix("/var/") { return "/private" + path }
    return path
  }

  private static func validateInventory(_ pack: LangSmithPack) throws {
    let required: Set<String> = ["src/auth.ts", "src/thread-access.ts", "b4.config.ts"]
    var generated: Set<String> = [".b4/build/auth.ts", "langgraph.json"]
    for entry in pack.graphs.values {
      let path = String(entry.dropFirst(2).dropLast(":graph".count))
      let slug = path.dropFirst(".b4/build/".count).dropLast(".ts".count)
      generated.insert(path)
      generated.insert(".b4/routes/\(slug)/tools.json")
    }
    let source = pack.files.filter { !generated.contains($0.path) }
    guard required.isSubset(of: Set(source.map(\.path))),
      !source.contains(where: { $0.path.hasPrefix(".b4/") }),
      LangSmithDeployment.digest(source) == pack.treeSha256,
      LangSmithDeployment.digest(pack.files) == pack.stageSha256
    else { throw Invalid.report }
  }

  // Slugs can collide. Only the host config records which route actually
  // points at each graph. Check the same bytes we just hashed.
  private static func validateConfig(_ bytes: Data, graphs: [String: String]) throws {
    let expected: JSONValue = [
      "graphs": .object(graphs.mapValues(JSONValue.string)),
      "dependencies": ["."],
      "node_version": "24",
      "auth": ["path": "./.b4/build/auth.ts:auth", "disable_studio_auth": true],
    ]
    guard (try? JSONCoding.decoder.decode(JSONValue.self, from: bytes)) == expected else {
      throw Invalid.stage
    }
    // Four root members, two in auth, one per route.
    guard LangSmithPack.hasMemberCount(6 + graphs.count, in: bytes) else { throw Invalid.stage }
  }

  /// Both callers validate conflicts before reaching this exact comparison of all staged entries.
  static func verifyFiles(
    _ inventory: [LangSmithPack.File], root: Int32, configGraphs: [String: String]? = nil
  ) throws -> [String: Data] {
    var contents: [String: Data] = [:]
    var files = Dictionary(uniqueKeysWithValues: inventory.map { ($0.path, $0) })
    var folders = Set<String>()
    for file in inventory {
      var path = file.path[...]
      while let slash = path.lastIndex(of: "/") {
        path = path[..<slash]
        if !folders.insert(String(path)).inserted { break }
        guard folders.count <= 40_000 else { throw Invalid.report }
      }
    }

    // Visit the actual names, including hidden entries. Opening only the
    // claimed paths would overlook extras and case changes on APFS.
    var pending = [""]
    while let directory = pending.popLast() {
      let fd = openat(root, directory.isEmpty ? "." : directory, flags | O_DIRECTORY)
      guard fd >= 0 else { throw Invalid.stage }
      guard let stream = fdopendir(fd) else { close(fd); throw Invalid.stage }
      defer { closedir(stream) }
      let before = try metadata(fd)
      while true {
        errno = 0
        guard let entry = readdir(stream) else {
          guard errno == 0 else { throw Invalid.stage }
          break
        }
        let length = Int(entry.pointee.d_namlen)
        let name = withUnsafeBytes(of: &entry.pointee.d_name) {
          String(decoding: $0.prefix(length), as: UTF8.self)
        }
        if name == "." || name == ".." { continue }
        guard name.utf8.allSatisfy({ $0 < 128 }) else { throw Invalid.stage }
        let path = directory.isEmpty ? name : "\(directory)/\(name)"
        if folders.remove(path) != nil {
          pending.append(path)
        } else {
          guard let file = files.removeValue(forKey: path) else { throw Invalid.stage }
          let data = try readFile(in: fd, name: name, expected: file)
          let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
          guard sha == file.sha256 else { throw Invalid.stage }
          contents[path] = data
          if path == "langgraph.json" {
            guard let configGraphs else { throw Invalid.stage }
            try validateConfig(data, graphs: configGraphs)
          }
        }
      }
      try checkUnchanged(fd, before: before)
    }
    guard files.isEmpty, folders.isEmpty else { throw Invalid.stage }
    return contents
  }

  static func readFile(
    in directory: Int32, name: String, expected: LangSmithPack.File?
  ) throws -> Data {
    var listed = stat()
    guard fstatat(directory, name, &listed, AT_SYMLINK_NOFOLLOW) == 0,
      listed.st_mode & S_IFMT == S_IFREG, listed.st_nlink == 1
    else { throw Invalid.stage }
    let fd = openat(directory, name, flags)
    guard fd >= 0 else { throw Invalid.stage }
    defer { close(fd) }
    let before = try metadata(fd)
    guard before.st_dev == listed.st_dev, before.st_ino == listed.st_ino,
      before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
      (0...16_777_216).contains(before.st_size)
    else { throw Invalid.stage }
    if let expected {
      guard expected.size == before.st_size, expected.executable == (before.st_mode & 0o111 != 0)
      else { throw Invalid.stage }
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    let data: Data
    do {
      data = try handle.read(upToCount: Int(before.st_size) + 1) ?? Data()
    } catch {
      throw Invalid.stage
    }
    guard data.count == before.st_size else { throw Invalid.stage }
    try checkUnchanged(fd, before: before)
    return data
  }

  private static func metadata(_ fd: Int32) throws -> stat {
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw Invalid.stage }
    return info
  }

  private static func checkUnchanged(_ fd: Int32, before: stat) throws {
    let after = try metadata(fd)
    guard before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
      before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
      before.st_size == after.st_size, before.st_mode == after.st_mode, before.st_nlink == after.st_nlink
    else { throw Invalid.stage }
  }
}
