import Darwin
import Foundation
import WorkspaceProtocol

/// Selected by a local client. Resolve directory identities before asking for
/// trust, then recheck them on both sides of the disposable build.
struct DeploymentProject: Sendable {
  typealias Build = @Sendable (URL, URL) async throws -> Data
  private let project: URL
  private let projectIdentity: Identity
  private let output: URL
  private let parent: URL
  private let parentIdentity: Identity
  private static let changed = WorkspaceError(.identityChanged, "Choose the project and output again.")
  private static let invalid = WorkspaceError(.protocolInvalid, "Choose local folders and a valid project.")
  private static let conflict = WorkspaceError(
    .ownedProcessConflict, "Choose a new folder outside the project.")

  private struct Identity: Sendable, Equatable {
    let volume: dev_t
    let inode: ino_t

    init(_ url: URL) throws {
      let fd = open(url.path, O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_RDONLY)
      guard fd >= 0 else { throw DeploymentProject.invalid }
      defer { close(fd) }
      var info = stat()
      guard fstat(fd, &info) == 0 else { throw DeploymentProject.invalid }
      volume = info.st_dev
      inode = info.st_ino
    }
  }

  private static func local(_ input: String) throws -> URL {
    var path = input
    if path.hasSuffix("/") { path.removeLast() }
    guard path.hasPrefix("/"), path.utf8.count <= 3800,
      path.rangeOfCharacter(from: .controlCharacters) == nil,
      path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
    else { throw invalid }
    path = DeploymentPack.localPath(path)
    return URL(filePath: path, directoryHint: .isDirectory)
  }

  init(_ params: DeploymentPack.Params) throws {
    project = try Self.local(params.project)
    output = try Self.local(params.output)
    parent = output.deletingLastPathComponent()
    projectIdentity = try Identity(project)
    parentIdentity = try Identity(parent)
    try check()
  }

  private func check() throws {
    guard (try? Identity(project)) == projectIdentity,
      (try? Identity(parent)) == parentIdentity
    else { throw Self.changed }
    // Compare physical directories even on case-insensitive volumes.
    var ancestor = parent
    while true {
      guard try Identity(ancestor) != projectIdentity else { throw Self.conflict }
      if ancestor.path == "/" { break }
      ancestor.deleteLastPathComponent()
    }
    var info = stat()
    guard lstat(output.path, &info) != 0, errno == ENOENT else { throw Self.conflict }
  }

  var reason: String {
    """
    Run this trusted project's installed B4 CLI, configuration, routes and authentication code on this Mac.
    Project: \(project.path)
    Save package: \(output.path)
    This code has your local permissions. Packing does not deploy.
    """
  }

  /// The CLI captures its supported tree and runs discovery from a copy.
  /// Keep the result private until it has been independently checked.
  @concurrent func publish(
    build: Build, authorize: @Sendable () throws -> Void
  ) async throws -> DeploymentPacked {
    try check()
    try authorize()
    let fm = FileManager.default
    let root = parent.appending(path: ".b4-package-\(UUID().uuidString)", directoryHint: .isDirectory)
    guard mkdir(root.path, 0o700) == 0 else { throw Self.invalid }
    let folder = try Identity(root)
    defer {
      if (try? Identity(root)) == folder { try? fm.removeItem(at: root) }
    }
    let stage = root.appending(path: "stage", directoryHint: .isDirectory)
    let report = root.appending(path: "report.json", directoryHint: .notDirectory)
    let bytes = try await build(project, stage)
    try authorize()
    try check()
    guard (try? Identity(root)) == folder,
      try fm.contentsOfDirectory(atPath: root.path) == ["stage"]
    else { throw Self.changed }
    let parsed = try LangSmithPack(json: bytes)
    guard parsed.isV2 else {
      throw WorkspaceError(.incompatibleVersion, "Use a CLI supporting LangSmith v2 packages.")
    }
    try bytes.write(to: report, options: .withoutOverwriting)
    let snapshot = try DeploymentPlan.capture(stage: stage, report: report)
    let pack = snapshot.pack
    guard pack.isV2, parsed.stageSha256 == pack.stageSha256, parsed.treeSha256 == pack.treeSha256,
      parsed.recipeSha256 == pack.recipeSha256, parsed.graphs == pack.graphs,
      try fm.contentsOfDirectory(atPath: root.path).sorted() == ["report.json", "stage"]
    else { throw Self.changed }
    let candidate = try? DeploymentPackage(snapshot: snapshot)
    try check()
    guard (try? Identity(root)) == folder else { throw Self.changed }
    try authorize()
    // An existing folder (even an empty one) must never be overwritten.
    guard renamex_np(root.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
      throw errno == EEXIST ? Self.conflict : Self.invalid
    }
    return DeploymentPacked(
      stage: output.appending(path: "stage").path,
      report: output.appending(path: "report.json").path,
      inspection: .init(
        graphs: pack.graphs.keys.sorted(), fileCount: pack.files.count, treeSha256: pack.treeSha256,
        recipeSha256: pack.recipeSha256, stageSha256: pack.stageSha256),
      files: pack.files.map(\.path), profile: candidate?.profile, graphs: candidate?.graphs ?? [])
  }
}
