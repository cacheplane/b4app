import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol

@testable import Coordinator

struct DeploymentPackagerTests {
  private struct Fixture {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appending(path: UUID().uuidString)
    var project: URL { root.appending(path: "app $(whoami); one") }
    var stage: URL { root.appending(path: "new package") }
    var cli: URL { project.appending(path: "node_modules/@b4run/cli/dist/index.js") }
    var node: URL { root.appending(path: "node") }
    var environment: [String: String] {
      [
        "B4APP_NODE_PATH": node.path, "NODE_OPTIONS": "--require=untrusted",
        "HOME": project.path, "TMPDIR": project.path, "PATH": project.path,
        "OPENAI_API_KEY": "fixture-model", "LANGSMITH_API_KEY": "fixture-control",
        "B4_TRIAL_TOKEN": "fixture-owner", "NPM_TOKEN": "fixture-npm",
      ]
    }

    func create(version: String = "v24.20.0", script: String) throws {
      try FileManager.default.createDirectory(
        at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: cli)
      try Data("B4APP_PACK_CLI=/untrusted/dist/index.js".utf8).write(to: project.appending(path: ".env"))
      let source = """
        #!/bin/sh
        set -eu
        test "$PATH" = '/usr/bin:/bin'
        test "$HOME" = "$TMPDIR"
        test "$HOME" -ef .
        test "$B4_TELEMETRY_DISABLED" = 1
        if env | grep -Eq '^(OPENAI_|LANGSMITH_|B4_TRIAL_|B4APP_|NODE_|NPM_)'; then exit 3; fi
        if test "$1" = '--version'; then
          echo '\(version)'
          exit 0
        fi
        \(script)
        """
      try Data(source.utf8).write(to: node)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: node.path)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
  }

  @Test func runsBothCommandsInAPrivateHomeWithLiteralArguments() async throws {
    let f = Fixture()
    defer { f.remove() }
    try f.create(
      script: """
        test "$#" = 9
        test "$1" = "$7/node_modules/@b4run/cli/dist/index.js"
        test "$2 $3 $4 $5 $6 $8" = 'pack --target langsmith --json --cwd --output'
        test "$7" = '\(f.project.path)'
        test "$9" = '\(f.stage.path)'
        test ! -e "$9"
        mkdir "$9"
        printf '%s' "$HOME" > "$9/home"
        echo 'private-diagnostic' >&2
        printf '{"fixture":true}'
        """)
    let result = try await DeploymentPackager(environment: f.environment).run(
      project: f.project, stage: f.stage)
    #expect(result == Data(#"{"fixture":true}"#.utf8))
    let home = try String(contentsOf: f.stage.appending(path: "home"), encoding: .utf8)
    #expect(!FileManager.default.fileExists(atPath: home))
  }

  @Test func physicalPrivateDirectoryDoesNotLookLikeALink() async throws {
    let f = Fixture()
    defer { f.remove() }
    try f.create(script: #"printf '{}'"#)
    let project = URL(filePath: DeploymentPack.localPath(f.project.path))
    let data = try await DeploymentPackager(environment: f.environment).run(project: project, stage: f.stage)
    #expect(data == Data("{}".utf8))
  }

  @Test func rejectsWrongNodeBeforeProjectExecution() async throws {
    let f = Fixture()
    defer { f.remove() }
    try f.create(version: "v25.1.0", script: #"mkdir "$9""#)
    let error = await #expect(throws: WorkspaceError.self) {
      try await DeploymentPackager(environment: f.environment).run(project: f.project, stage: f.stage)
    }
    #expect(error?.code == .incompatibleVersion)
    #expect(!FileManager.default.fileExists(atPath: f.stage.path))
  }

  @Test func rejectsMissingOrLinkedLocalCLIAndIgnoresExternalOverrides() async throws {
    let f = Fixture()
    defer { f.remove() }
    let entry = f.root.appending(path: "other cli/dist/index.js")
    try f.create(script: #"mkdir "$9""#)
    try FileManager.default.createDirectory(
      at: entry.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: f.cli, to: entry)
    var environment = f.environment
    environment["B4APP_PACK_CLI"] = entry.path
    environment["B4APP_NODE_PATH"] = nil
    environment["PATH"] = f.root.path
    let packager = DeploymentPackager(environment: environment)
    let missing = await #expect(throws: WorkspaceError.self) {
      try await packager.run(project: f.project, stage: f.stage)
    }
    #expect(missing?.code == .missingExecutable)
    try FileManager.default.createSymbolicLink(at: f.cli, withDestinationURL: entry)
    let linked = await #expect(throws: WorkspaceError.self) {
      try await packager.run(project: f.project, stage: f.stage)
    }
    #expect(linked?.code == .missingExecutable)
    #expect(!FileManager.default.fileExists(atPath: f.stage.path))
  }

  @Test(arguments: ["echo private-key >&2; exit 1", "echo private-key", "exec /bin/sleep 20"])
  func rejectsFailedExcessiveOrStuckOutputWithoutReturningIt(_ script: String) async throws {
    let f = Fixture()
    defer { f.remove() }
    try f.create(script: script)
    let stuck = script.hasPrefix("exec")
    let packager = DeploymentPackager(
      environment: f.environment, timeout: stuck ? .milliseconds(500) : .seconds(10), outputLimit: 8)
    let error = await #expect(throws: WorkspaceError.self) {
      try await packager.run(project: f.project, stage: f.stage)
    }
    #expect(error?.code == (stuck ? .endpointUnavailable : .protocolInvalid))
    #expect(error?.message.contains("private-key") == false)
    #expect(error?.message.contains(f.root.path) == false)
  }
}
