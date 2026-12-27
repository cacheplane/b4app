import Darwin
import Foundation
import WorkspacePlatform
import WorkspaceProtocol

/// Run only after the owner trusts the project. Its config, auth and routes
/// execute as the current user. An empty home is not a sandbox.
struct DeploymentPackager: Sendable {
  private let node: String?
  private let timeout: Duration
  private let outputLimit: Int

  init(
    environment: [String: String], timeout: Duration = .seconds(120),
    outputLimit: Int = 16_777_216
  ) {
    // NodeLocator.resolve probes with the coordinator's inherited environment.
    // Use the same executable lookup, then isolate the version probe as well.
    node = environment["B4APP_NODE_PATH"] ?? ExecutableLocator.find("node", environment: environment)?.path
    self.timeout = timeout
    self.outputLimit = outputLimit
  }

  private static let failed = WorkspaceError(
    .protocolInvalid,
    "Could not pack this project. Check the npm install, routes and LangSmith build settings.")

  private func entryPoint(project: URL) throws -> String {
    let path = project.appending(path: "node_modules/@b4run/cli/dist/index.js").path
    // The standalone npm profile does not support a linked CLI or a
    // project-local .bin shim.
    let missing = WorkspaceError(.missingExecutable, "Install the B4 CLI in the project before packing.")
    // Foundation may rewrite /private/tmp to /tmp even when the path
    // contains no links. Ask the kernel to reject links on every segment.
    guard path.hasPrefix("/") else { throw missing }
    let fd = open(
      DeploymentPack.localPath(path), O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY)
    guard fd >= 0 else { throw missing }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw missing }
    return path
  }

  /// Returns untrusted stdout. The caller must validate it against the
  /// independently enumerated stage before publishing either path.
  func run(project: URL, stage: URL) async throws -> Data {
    try Task.checkCancellation()
    let manager = FileManager.default
    guard let node, node.hasPrefix("/"), manager.isExecutableFile(atPath: node) else {
      throw WorkspaceError(.missingExecutable, "Install Node 24 or set B4APP_NODE_PATH.")
    }
    let cli = try entryPoint(project: project)
    let scratch = manager.temporaryDirectory.resolvingSymlinksInPath()
      .appending(path: "b4-pack-\(UUID().uuidString)", directoryHint: .isDirectory)
    do {
      try manager.createDirectory(
        at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    } catch { throw Self.failed }
    defer { try? manager.removeItem(at: scratch) }

    let clean = [
      "PATH": "/usr/bin:/bin", "HOME": scratch.path, "TMPDIR": scratch.path,
      "B4_TELEMETRY_DISABLED": "1",
    ]
    func execute(_ arguments: [String], deadline: Duration, limit: Int) async throws -> String {
      try Task.checkCancellation()
      let result: CommandResult
      do {
        result = try await CommandRunner.run(
          node, arguments,
          options: CommandOptions(
            timeout: deadline, environment: clean, workingDirectory: scratch.path, maxOutputBytes: limit))
      } catch {
        // Process errors and project output can both contain credentials.
        try Task.checkCancellation()
        throw Self.failed
      }
      try Task.checkCancellation()
      if result.timedOut {
        throw WorkspaceError(.endpointUnavailable, "The local package build timed out.")
      }
      guard result.succeeded else { throw Self.failed }
      return result.stdout
    }

    let version = try await execute(["--version"], deadline: .seconds(5), limit: 256)
    guard
      version.trimmingCharacters(in: .whitespacesAndNewlines)
        .wholeMatch(of: #/v24\.[0-9]+\.[0-9]+/#) != nil
    else { throw WorkspaceError(.incompatibleVersion, "Choose Node 24 for LangSmith packaging.") }

    let output = try await execute(
      [cli, "pack", "--target", "langsmith", "--json", "--cwd", project.path, "--output", stage.path],
      deadline: timeout, limit: outputLimit)
    return Data(output.utf8)
  }
}
