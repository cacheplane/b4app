import Darwin
import Foundation
import WorkspaceProtocol

/// The discovery pass reads only names and marker metadata. Re-open and validate
/// the selected root independently before a review, import or source upload.
enum ProjectLibrary {
  static let limit = 64
  private static let unavailable = WorkspaceError(
    .protocolInvalid, "Check that B4 Projects is a readable folder in your home directory, without links.")

  static func list(
    home: String = FileManager.default.homeDirectoryForCurrentUser.path, create: Bool
  ) throws -> ProjectLibraryListing {
    let base = try ProjectSourceRoot.localPath(home)
    let parent = open(base, ProjectSourceRoot.flags)
    guard parent >= 0 else { throw unavailable }
    defer { close(parent) }
    let name = "B4 Projects"
    let folder = base + "/" + name
    if create && mkdirat(parent, name, 0o700) != 0 && errno != EEXIST { throw unavailable }
    let fd = openat(parent, name, ProjectSourceRoot.flags)
    if fd < 0 {
      if !create && errno == ENOENT { return .init(folder: folder, exists: false, projects: []) }
      throw unavailable
    }
    guard let stream = fdopendir(fd) else { close(fd); throw unavailable }
    defer { closedir(stream) }
    var visits = 0
    var paths = [String]()
    while true {
      errno = 0
      guard let item = readdir(stream) else {
        guard errno == 0 else { throw unavailable }
        break
      }
      visits += 1
      if visits > ProjectSourceRoot.maxEntries { break }
      let size = Int(item.pointee.d_namlen)
      guard
        let child = withUnsafeBytes(
          of: &item.pointee.d_name,
          {
            String(bytes: $0.prefix(size), encoding: .utf8)
          }), !child.hasPrefix("."), child.lowercased() != "node_modules",
        child.rangeOfCharacter(from: .controlCharacters) == nil
      else { continue }
      let descriptor = openat(fd, child, ProjectSourceRoot.flags)
      guard descriptor >= 0 else { continue }
      defer { close(descriptor) }
      var info = stat()
      guard fstatat(descriptor, "b4.config.ts", &info, AT_SYMLINK_NOFOLLOW) == 0,
        info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
      else { continue }
      paths.append(folder + "/" + child)
    }
    return .init(
      folder: folder, exists: true,
      projects: paths.sorted().prefix(limit).map { ProjectCandidate(project: $0) },
      truncated: paths.count > limit || visits > ProjectSourceRoot.maxEntries)
  }
}

extension ProjectSourceRoot.Snapshot {
  /// Only contents at the exact reviewed routes can change. The rest of
  /// the inventory, including tests, tools and all filenames, stays pinned.
  func frozenTree(editable: [String]) throws -> String {
    let allowed = Set(editable)
    let fixed = files.filter { !allowed.contains($0.path) }
    guard fixed.count + editable.count == files.count else { throw ProjectWatcher.conflict }
    return LangSmithDeployment.digest(fixed)
  }

  func inspection(project: String, policy: ProjectPreviewPolicy? = nil) -> ProjectInspection {
    let inventory = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.sha256) })
    func json(_ name: String) -> JSONValue? {
      guard let digest = inventory[name], let data = contents[digest] else { return nil }
      return try? JSONCoding.decoder.decode(JSONValue.self, from: data)
    }
    let manifest = json("package.json")
    let packages = json("package-lock.json")?["packages"]
    let declared = manifest?["dependencies"]?.objectValue ?? [:]
    let dependencies = declared.keys.sorted().compactMap { name -> String? in
      guard let version = packages?["node_modules/" + name]?["version"]?.stringValue else { return nil }
      return name + "@" + version
    }
    var issues = [String]()
    if manifest?["private"] != true {
      issues.append("Set private to true in package.json before requesting a preview.")
    }
    let runtime = ["@b4run/cli", "@b4run/sdk", "@b4run/langchain", "@langchain/langgraph-sdk"]
    if !["0.15.18", "0.15.19", "0.15.20"].contains(declared["@b4run/cli"]?.stringValue ?? "")
      || runtime.contains(where: {
        declared[$0]?.stringValue == nil
          || declared[$0]?.stringValue != packages?["node_modules/" + $0]?["version"]?.stringValue
      }) || packages?.objectValue?.values.contains(where: { $0["inBundle"] == true }) == true
    {
      issues.append(
        "Pin the four runtime dependencies to their locked versions. Use @b4run/cli 0.15.18, 0.15.19 or 0.15.20 and unbundled packages."
      )
    }
    if inventory["src/auth.ts"] != "44edec0c406fa28e2ee215e2ac01f742586e3b3786b0091623e68e6c49ca9d2f"
      || inventory["src/thread-access.ts"]
        != "9b77dc5c91e8e57c0a2ff16e8e343d17ad92378926d10eb89c595af9e504f73f"
      || inventory.keys.contains(where: { ["src/auth.js", "src/thread-access.js"].contains($0.lowercased()) })
    {
      issues.append("Use the reviewed private beta auth.ts and thread-access.ts files under src.")
    }
    var agents = [String]()
    var edits = [String]()
    var tools = [String]()
    var slugs: Set<String> = ["auth"]
    var unsupported = false
    let lowercase = Set(inventory.keys.map { $0.lowercased() })
    for path in inventory.keys.sorted() {
      if path.hasPrefix("src/") && path.contains("/tools/") && path.hasSuffix(".ts") {
        tools.append(path)
      }
      guard path.hasPrefix("src/app/"), path.hasSuffix("/index.ts") else { continue }
      if let policy, !policy.editable.contains(path) { continue }
      guard path.wholeMatch(of: #/src/app/(?:(?:[a-zA-Z0-9_-]+|\([a-zA-Z0-9_ -]+\))/)*index\.ts/#) != nil,
        !lowercase.contains(String(path.dropLast(2)).lowercased() + "js")
      else { unsupported = true; continue }
      let route = path.split(separator: "/").dropFirst(2).dropLast().filter { !$0.hasPrefix("(") }
      let slug = route.isEmpty ? "index" : route.joined(separator: "-")
      if !slugs.insert(slug.lowercased()).inserted { unsupported = true }
      agents.append("/" + route.joined(separator: "/") + "#agent")
      edits.append(path)
    }
    if !(1...32).contains(agents.count) || unsupported {
      issues.append("Use 1–32 distinct static agent routes under src/app, each with a unique index.ts entry.")
    }
    return .init(
      project: project, treeSha256: tree, fileCount: files.count,
      byteCount: files.reduce(0) { $0 + $1.size }, agents: agents, tools: tools, dependencies: dependencies,
      edits: edits, issues: issues, canSync: true, previewPolicy: policy)
  }
}
