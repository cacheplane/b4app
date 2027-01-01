import ArgumentParser
import Foundation
import WorkspaceClient
import WorkspaceProtocol

struct ProjectSyncCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "project-sync",
    abstract: "Back up one trusted B4 project to the signed-in Hub and optionally request private previews.",
    subcommands: [
      Library.self, Inspect.self, Usage.self, DisablePreviews.self,
      Start.self, Status.self, Stop.self, Backups.self, History.self, Restore.self, Writer.self, Handoff.self,
    ])

  struct Library: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "List local projects in ~/B4 Projects. Discovery does not upload files.")
    @OptionGroup var global: GlobalOptions
    @Flag(help: "Create the library folder if missing.") var create = false
    func render(_ result: ProjectLibraryListing) -> String {
      guard result.exists else { return "\(result.folder) is missing. Run project-sync library --create." }
      var lines = [result.folder] + result.projects.map { "  " + $0.project }
      if result.truncated { lines.append("Partial list. Inspect other projects directly by path.") }
      return lines.joined(separator: "\n")
    }
    func run() async throws {
      if create {
        await request(ProjectLibraryCreate.self, .init(), json: global.json, render: render)
      } else {
        await request(ProjectLibraryList.self, .init(), json: global.json, render: render)
      }
    }
  }

  struct Inspect: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Check a local folder without running code. Optionally read a saved project's beta offer.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Local project folder.") var project: String
    @Option(help: "Look up this saved project's preview offer.", transform: ProjectSyncCommand.projectID)
    var savedID: UUID?

    func render(_ report: ProjectInspection) -> String {
      var lines = [
        report.project, report.canSync ? "Ready for backup." : "Backup blocked.",
        "\(report.fileCount) files · \(report.byteCount) bytes",
        "Tree  \(report.treeSha256 ?? "unavailable")",
      ]
      lines += report.agents.map { "Agent entry  " + $0 }
      lines += report.tools.map { "Tool file  " + $0 }
      lines += report.dependencies.map { "Dependency  " + $0 }
      lines += report.issues
      if let policy = report.previewPolicy {
        lines.append(
          "Private US preview · \(policy.grantID.uuidString.lowercased()) · until \(policy.expiresAt)")
        lines.append(
          "Up to \(policy.maxSubmissions) submissions, \(policy.maxMinutes) minutes each. Estimated reservation \(policy.maxCents) US cents."
        )
        lines += policy.editable.map { "Editable  " + $0 }
      } else if report.canPreview {
        lines.append(
          "Local checks passed. A saved backup, beta offer and separate approval are required for hosted previews."
        )
      }
      return lines.joined(separator: "\n")
    }
    func run() async throws {
      await request(
        ProjectInspect.self, .init(project: Server.absolute(project), savedID: savedID),
        json: global.json, render: render)
    }
  }

  struct Usage: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Read project usage and preview queues for this account.")
    @OptionGroup var global: GlobalOptions
    func render(_ usage: ProjectUsageSummary) -> String {
      let projectLimit = usage.projectLimit.map { "/\($0)" } ?? ""
      let storageLimit = usage.storageLimitBytes.map { "/\($0)" } ?? ""
      return """
        Projects  \(usage.projectCount)\(projectLimit)
        Storage   \(usage.storedBytes)\(storageLimit) bytes
        Previews  \(usage.queuedJobs) queued · \(usage.inFlightJobs) active · \(usage.cleanupPending) awaiting removal
        """
    }
    func run() async throws {
      await request(ProjectUsage.self, .init(), json: global.json, render: render)
    }
  }

  struct DisablePreviews: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Turn off automatic previews. Continue source backup after the Hub confirms.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Project UUID.", transform: ProjectSyncCommand.projectID) var id: UUID
    func run() async throws {
      await request(ProjectSyncDisablePreviews.self, .init(id: id), json: global.json, render: summary)
    }
  }

  struct Start: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Watch a trusted standalone npm project after Mac owner approval.",
      discussion: """
        The Mac uploads matching source, tests, configuration and npm lock when files change.
        Review files for secrets first. Backups can remain on the Hub after you stop.
        Private previews require separate approval and a server-side grant. Charges can apply.
        """)
    @OptionGroup var global: GlobalOptions
    @Option(help: "Trusted project folder.") var project: String
    @Flag(help: "Request automatic private LangSmith previews.") var preview = false
    @Option(help: "Opt in for this saved hosted beta project ID. Requires --preview and Mac approval.")
    var consentProjectID: String?
    @Option(help: "Pin the tree from project-sync inspect.") var reviewedTree: String?
    @Option(help: "Require this saved project's reviewed offer.", transform: ProjectSyncCommand.projectID)
    var grantID: UUID?
    @Option(help: "Require the reviewed submission cap, 1 or 2.") var maxSubmissions: Int?

    mutating func validate() throws {
      if let reviewedTree, reviewedTree.wholeMatch(of: /[0-9a-f]{64}/) == nil {
        throw ValidationError("Provide the full lowercase tree SHA-256 from inspect.")
      }
      if grantID != nil || maxSubmissions != nil {
        guard grantID != nil, [1, 2].contains(maxSubmissions ?? 0),
          reviewedTree != nil, consentProjectID != nil, preview
        else {
          throw ValidationError(
            "Use --grant-id, --max-submissions, --reviewed-tree, --consent-project-id and --preview together."
          )
        }
      }
      if let consentProjectID, !preview || UUID(uuidString: consentProjectID) == nil {
        throw ValidationError("Use --consent-project-id with a saved project UUID and --preview.")
      }
      guard !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        project.rangeOfCharacter(from: .controlCharacters) == nil
      else {
        throw ValidationError("Select a trusted project folder.")
      }
    }

    func run() async throws {
      let path = Server.absolute(project)
      let id = consentProjectID.flatMap(UUID.init(uuidString:))
      var policy: ProjectPreviewPolicy?
      if let grantID, let id {
        do {
          let client = try await Link.open()
          let report: ProjectInspection
          do {
            report = try await client.request(
              ProjectInspect.self, .init(project: path, savedID: id),
              options: RequestOptions(timeout: .seconds(45)))
          } catch {
            await client.close()
            throw error
          }
          await client.close()
          guard let current = report.previewPolicy, current.grantID == grantID,
            current.treeSha256 == reviewedTree, current.maxSubmissions == maxSubmissions
          else {
            throw WorkspaceError(.identityChanged, "The offer changed. Inspect the saved project again.")
          }
          policy = current
        } catch {
          Output.fail(error, json: global.json)
          return
        }
      }
      await request(
        ProjectSyncStart.self,
        .init(
          project: path, preview: preview, consentProjectID: id,
          reviewedTreeSha256: reviewedTree, previewPolicy: policy),
        json: global.json, render: summary)
    }
  }

  struct Status: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Read this account’s last observed sync and preview status.")
    @OptionGroup var global: GlobalOptions
    func run() async throws {
      await request(ProjectSyncStatus.self, EmptyParams(), json: global.json) {
        $0.projects.isEmpty
          ? "No projects configured for sync." : $0.projects.map(summary).joined(separator: "\n")
      }
    }
  }

  struct Stop: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Stop local uploads and request a pause at the Hub. Existing deployments remain.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Project UUID from project-sync status.", transform: ProjectSyncCommand.projectID)
    var id: UUID

    func run() async throws {
      await request(ProjectSyncStop.self, .init(id: id), json: global.json, render: summary)
    }
  }

  static func projectID(_ text: String) throws -> UUID {
    guard let id = UUID(uuidString: text) else { throw ValidationError("Provide the project UUID.") }
    return id
  }

  struct Backups: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "List the signed-in Hub account’s source backups, including projects from other Macs.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Show projects after this UUID.", transform: ProjectSyncCommand.projectID)
    var after: UUID?

    func render(_ page: ProjectBackupPage) -> String {
      guard !page.backups.isEmpty else { return "No backups on this page." }
      var rows = page.backups.map { backup in
        """
        \(backup.id.uuidString.lowercased())
          generation \(backup.latest.generation)  saved \(backup.latest.createdAt)  \(backup.latest.fileCount) files
          preview    \(backup.latest.previewState)
        """
      }
      if let next = page.nextAfter {
        rows.append(
          "agent-workspace project-sync backups --after \(next.uuidString.lowercased())")
      }
      return rows.joined(separator: "\n")
    }

    func run() async throws {
      await request(ProjectSyncBackups.self, .init(after: after), json: global.json, render: render)
    }
  }

  struct History: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "List saved source snapshots, newest first, including their separate preview status.",
      discussion:
        "On a second Mac, sign in to the same Hub account and find the project UUID with project-sync backups."
    )
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Project UUID from project-sync backups.", transform: ProjectSyncCommand.projectID)
    var id: UUID
    @Option(help: "Show snapshots older than this generation.") var before: Int?

    mutating func validate() throws {
      if let before, before <= 0 { throw ValidationError("Provide a positive generation for --before.") }
    }

    func render(_ page: ProjectHistoryPage) -> String {
      guard !page.revisions.isEmpty else { return "No saved snapshots on this page." }
      var rows = page.revisions.map { revision in
        """
        Generation \(revision.generation)  saved \(revision.createdAt)  \(revision.fileCount) files  \(revision.byteCount) bytes
          tree        \(revision.treeSha256)
          preview     \(revision.previewState)
        """
      }
      if let next = page.nextBefore {
        rows.append(
          "agent-workspace project-sync history \(id.uuidString.lowercased()) --before \(next)"
        )
      }
      return rows.joined(separator: "\n")
    }

    func run() async throws {
      await request(ProjectSyncHistory.self, .init(id: id, before: before), json: global.json, render: render)
    }
  }

  struct Writer: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Check which Mac can save and get the handoff base.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Project UUID.", transform: ProjectSyncCommand.projectID) var id: UUID
    func run() async throws {
      await request(
        ProjectSyncWriter.self, .init(id: id), json: global.json, render: ProjectSyncCommand.describeWriter)
    }
  }

  struct Handoff: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Release or claim a paused project after Mac owner approval.",
      discussion:
        "Use the head generation from project-sync writer. For claim, restore the exact latest saved snapshot first. Start sync separately after claiming."
    )
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Project UUID.", transform: ProjectSyncCommand.projectID) var id: UUID
    @Argument(
      help: "release or claim",
      transform: { raw in
        guard let action = ProjectSyncHandoff.Action(rawValue: raw) else {
          throw ValidationError("Use release or claim.")
        }
        return action
      }) var action: ProjectSyncHandoff.Action
    @Option(help: "Current writer head.") var generation: Int
    @Option(help: "Full source tree SHA-256.") var tree: String
    @Option(help: "Matching local folder, for claim only.") var project: String?
    mutating func validate() throws {
      guard generation > 0, tree.wholeMatch(of: /[0-9a-f]{64}/) != nil,
        (action == .claim) == (project != nil)
      else {
        throw ValidationError("Use the head and tree from writer. Supply --project for claim only.")
      }
      if let project {
        guard !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          project.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw ValidationError("Choose the restored folder.") }
      }
    }
    var params: ProjectSyncHandoff.Params {
      .init(
        id: id, action: action, generation: generation, treeSha256: tree,
        project: project.map {
          DeploymentPack.localPath(
            URL(filePath: ($0 as NSString).expandingTildeInPath, directoryHint: .isDirectory).path)
        })
    }
    func run() async throws {
      await request(
        ProjectSyncHandoff.self, params, json: global.json, render: ProjectSyncCommand.describeWriter)
    }
  }

  static func describeWriter(_ result: ProjectWriter) -> String {
    let summary: String =
      switch result.state {
      case .current: "This Mac can save."
      case .active: "Another Mac can save. Stop sync there and release the project first."
      case .released, .revoked: "Ready to claim. Restore the saved generation on this Mac first."
      }
    return """
      \(summary)
        head      \(result.generation)
        saved     \(result.savedGeneration)
        tree      \(result.treeSha256)
      """
  }

  struct Restore: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Restore a saved source snapshot to a new folder after Mac owner approval.",
      discussion: """
        Use the generation and full tree digest from project-sync history. Choose a new folder outside
        synced projects. Restore never replaces files, starts sync or deploys the copy.
        """)
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Project UUID.", transform: ProjectSyncCommand.projectID) var id: UUID
    @Option(help: "Saved source generation.") var generation: Int
    @Option(help: "Full lowercase source tree SHA-256.") var tree: String
    @Option(help: "New folder in an existing local directory.") var destination: String

    mutating func validate() throws {
      guard generation > 0, tree.wholeMatch(of: /[0-9a-f]{64}/) != nil else {
        throw ValidationError("Use a positive generation and the full tree SHA-256 from history.")
      }
      guard !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        destination.rangeOfCharacter(from: .controlCharacters) == nil, destination != "/"
      else { throw ValidationError("Provide a new destination folder.") }
    }

    var params: ProjectSyncRestore.Params {
      let url = URL(filePath: (destination as NSString).expandingTildeInPath, directoryHint: .isDirectory)
      return .init(
        id: id, generation: generation, treeSha256: tree, destination: DeploymentPack.localPath(url.path))
    }

    func run() async throws {
      await request(ProjectSyncRestore.self, params, json: global.json) { result in
        """
        Restored generation \(result.generation) to \(result.destination)
          tree        \(result.treeSha256)
          source      \(result.fileCount) files  \(result.byteCount) bytes
        This copy is unsynced. No deployment was requested.
        """
      }
    }
  }

  static func summary(_ receipt: ProjectSyncReceipt) -> String {
    """
    \(receipt.id.uuidString.lowercased())  \(receipt.phase.rawValue)  \(receipt.project)
      generation  \(receipt.generation)
      snapshot    \(receipt.treeSha256 ?? "none")
      preview     \(receipt.previewState ?? (receipt.preview ? "requested" : "off"))
      \(receipt.message)
    """
  }

  private static func request<C: WorkspaceCommand>(
    _ command: C.Type, _ params: C.Params,
    json: Bool, render: (C.Result) -> String
  ) async {
    do {
      let client = try await Link.open()
      do {
        let options =
          C.method.isMutation ? Link.mutation(timeout: .seconds(180)) : RequestOptions(timeout: .seconds(45))
        let result = try await client.request(command, params, options: options)
        print(json ? try Format.jsonOk(result) : render(result))
      } catch {
        await client.close()
        throw error
      }
      await client.close()
    } catch {
      Output.fail(error, json: json)
    }
  }
}
