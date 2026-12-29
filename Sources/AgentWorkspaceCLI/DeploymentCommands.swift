import ArgumentParser
import Coordinator
import Foundation
import WorkspaceClient
import WorkspaceProtocol

struct DeploymentCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "deployment", abstract: "Review, deploy and recover a private LangSmith agent.",
    subcommands: [
      Connect.self, Workspaces.self, Verify.self, Disconnect.self,
      Inspect.self, Pack.self, Configure.self, Plan.self, Submit.self, Status.self, List.self, Reconcile.self,
      Cleanup.self,
    ], aliases: ["deploy"])

  struct Inspect: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Compare a staged directory with its pack report offline. No upload.")
    @OptionGroup var global: GlobalOptions
    @Option(name: .long, help: "Directory containing the staged project.") var stage: String
    @Option(name: .long, help: "JSON report written by b4 pack, outside the stage.") var report: String

    private struct Summary: Encodable {
      let target = "langsmith"
      let verification = "unverified"
      let fileCount: Int
      let graphs: [String]
      let treeSha256: String
      let recipeSha256: String
      let stageSha256: String
    }

    func render(_ pack: LangSmithPack) throws -> String {
      let summary = Summary(
        fileCount: pack.files.count, graphs: pack.graphs.keys.sorted(), treeSha256: pack.treeSha256,
        recipeSha256: pack.recipeSha256, stageSha256: pack.stageSha256)
      if global.json { return try Format.jsonOk(summary) }
      return """
        LangSmith package matches the local report (\(summary.fileCount) files)
          deployment  \(summary.verification) (offline inspection only)
          graphs      \(summary.graphs.joined(separator: ", "))
          source      \(summary.treeSha256)
          recipe      \(summary.recipeSha256)
          stage       \(summary.stageSha256)
        """
    }

    func output() throws -> String {
      let pack: LangSmithPack
      do {
        pack = try DeploymentPlan.review(stage: URL(filePath: stage), report: URL(filePath: report))
      } catch DeploymentPlan.Invalid.report {
        throw WorkspaceError(
          .protocolInvalid, "Provide the original JSON report from b4 pack --target langsmith --json.")
      } catch {
        throw WorkspaceError(
          .protocolInvalid,
          "The stage is unreadable or differs from the report. Check both inputs or pack again.")
      }
      return try render(pack)
    }

    func run() async throws {
      do {
        print(try output())
      } catch {
        Output.fail(error, json: global.json)
      }
    }
  }
}

extension DeploymentCommand {
  static func identifier(_ text: String) throws -> UUID {
    guard let id = UUID(uuidString: text) else { throw ValidationError("Enter a UUID.") }
    return id
  }

  struct Connect: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Choose a LangSmith US workspace using secure prompts on this Mac.",
      discussion: """
        Enter a dedicated LangSmith API key, choose a workspace, and enter the OpenAI key in
        macOS dialogs. Approve saving or replacing this account’s keys in Keychain. B4 checks
        deployment read access only. No upload or model request. For stdin see deploy configure.
        """)
    @OptionGroup var global: GlobalOptions
    @Option(help: "Restrict the chooser to this workspace UUID.", transform: DeploymentCommand.identifier)
    var workspace: UUID?

    func run() async throws {
      await DeploymentCommand.request(
        DeploymentConnect.self, .init(workspaceID: workspace), json: global.json
      ) {
        global.json
          ? try Format.jsonOk($0)
          : "Saved LangSmith US workspace \($0.workspaceID). Deployment read access confirmed. Run deploy plan to review a new package."
      }
    }
  }

  struct Workspaces: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "List this account’s saved workspace IDs on this Mac without contacting LangSmith.")
    @OptionGroup var global: GlobalOptions

    func render(_ listing: DeploymentListing) throws -> String {
      guard let ids = listing.workspaceIDs else {
        throw WorkspaceError(.methodUnknown, "Update the Mac coordinator.")
      }
      if global.json { return try Format.jsonOk(["workspaceIDs": ids]) }
      if ids.isEmpty { return "No saved workspaces. Run agent-workspace deploy connect." }
      return ids.map { "LangSmith US  \($0)" }.joined(separator: "\n")
        + "\nCheck read access with agent-workspace deploy verify --workspace <UUID>."
    }

    func run() async throws {
      await DeploymentCommand.request(DeploymentList.self, EmptyParams(), json: global.json, render: render)
    }
  }

  struct Verify: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Check saved LangSmith US workspace membership and deployment read access.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Saved workspace UUID.", transform: DeploymentCommand.identifier) var workspace: UUID

    func run() async throws {
      await DeploymentCommand.request(DeploymentVerify.self, .init(workspaceID: workspace), json: global.json)
      {
        global.json
          ? try Format.jsonOk($0)
          : "LangSmith US workspace \($0.workspaceID) allows deployment reads. Writes and model access remain untested."
      }
    }
  }

  struct Disconnect: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Remove both keys from this Mac. Hosted resources and billing continue.",
      discussion: "Remove hosted deployments first if needed. Revoke the original keys at their providers.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Saved workspace UUID.", transform: DeploymentCommand.identifier) var workspace: UUID
    @Flag(help: "Request owner approval for local removal.") var confirm = false

    mutating func validate() throws {
      guard confirm else {
        throw ValidationError("Review active deployments first, then pass --confirm to remove local keys.")
      }
    }

    func run() async throws {
      await DeploymentCommand.request(
        DeploymentDisconnect.self, .init(workspaceID: workspace), json: global.json
      ) {
        global.json
          ? try Format.jsonOk($0)
          : "Removed local keys for \($0.workspaceID). Hosted deployments and billing continue. Revoke keys at their providers."
      }
    }
  }

  struct Configure: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Store keys for one US LangSmith workspace on this Mac.",
      discussion:
        "Enter the LangSmith API key and then the OpenAI model key at the hidden prompts, or pipe one per line. Review the package again after changing keys."
    )
    @OptionGroup var global: GlobalOptions
    @Option(help: "LangSmith workspace UUID.", transform: DeploymentCommand.identifier) var workspace: UUID

    func run() async throws {
      await DeploymentCommand.request(
        DeploymentConfigure.self,
        try .init(
          workspaceID: workspace, apiKey: HiddenPrompt.read("LangSmith API key: "),
          modelKey: HiddenPrompt.read("OpenAI model key: ")),
        json: global.json
      ) { result in
        global.json
          ? try Format.jsonOk(result)
          : "Configured LangSmith workspace \(result.workspaceID). Run agent-workspace deploy plan to review a package."
      }
    }
  }

  struct Pack: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Pack a trusted B4 project on this Mac without uploading it.",
      discussion: """
        Packaging runs local project code. Install its dependencies first. The Mac owner must approve.
        Choose a new directory outside the project for the stage folder and report.json.
        Review eligible v2 projects before deploying. Only recognized example agents run during verification.
        Other agents receive discovery and access checks only.
        """)
    @OptionGroup var global: GlobalOptions
    @Option(help: "Trusted B4 project directory.") var project: String
    @Option(help: "New output directory outside the project.") var output: String
    @Flag(help: "Confirm you trust this project and its installed dependencies to run on this Mac.")
    var trustProject = false

    var params: DeploymentPack.Params {
      .init(project: Server.absolute(project), output: Server.absolute(output))
    }

    mutating func validate() throws {
      guard trustProject else {
        throw ValidationError(
          "Packaging runs project code. Review the project first, then pass --trust-project.")
      }
      guard
        [project, output].allSatisfy({
          !$0.trimmingCharacters(in: .whitespaces).isEmpty
            && $0.rangeOfCharacter(from: .controlCharacters) == nil
        })
      else { throw ValidationError("Provide local project and output paths.") }
      let paths = params
      guard paths.project != "/", paths.output != "/", paths.project != paths.output,
        !paths.output.hasPrefix(paths.project + "/")
      else {
        throw ValidationError("Choose a new output directory outside the project.")
      }
    }

    func run() async throws {
      await DeploymentCommand.request(DeploymentPack.self, params, json: global.json) {
        try DeploymentOutput.packed($0, json: global.json)
      }
    }
  }

  struct Plan: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract:
        "Review a staged v2 project and its planned graph checks without uploading it.")
    @OptionGroup var global: GlobalOptions
    @Option(help: "Package directory from b4 pack.") var stage: String
    @Option(help: "JSON report from b4 pack, outside the stage.") var report: String
    @Option(help: "LangSmith workspace UUID.", transform: DeploymentCommand.identifier) var workspace: UUID
    @Option(
      help:
        "Name prefix, 3–28 lowercase letters, digits or hyphens, starting with a letter. A unique suffix is added."
    )
    var name: String

    var params: DeploymentPrepare.Params {
      .init(
        stage: Server.absolute(stage), report: Server.absolute(report), workspaceID: workspace, name: name)
    }

    func run() async throws {
      await DeploymentCommand.receipt(DeploymentPrepare.self, params, json: global.json)
    }
  }

  struct Submit: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Ask the Mac owner to approve the reviewed package. Use status to track verification.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Review UUID from plan.", transform: DeploymentCommand.identifier) var id: UUID
    @Option(help: "Exact stage SHA-256 from your reviewed plan.") var confirmStage: String

    mutating func validate() throws {
      guard confirmStage.wholeMatch(of: #/[0-9a-f]{64}/#) != nil else {
        throw ValidationError("Pass the full lowercase stage SHA-256 from deploy plan.")
      }
    }

    var params: DeploymentSubmit.Params { .init(id: id, stageSha256: confirmStage) }

    func run() async throws {
      await DeploymentCommand.receipt(DeploymentSubmit.self, params, json: global.json)
    }
  }

  struct Status: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Read the latest local receipt for this deployment attempt.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Review UUID.", transform: DeploymentCommand.identifier) var id: UUID

    func run() async throws {
      await DeploymentCommand.receipt(DeploymentStatus.self, .init(id: id), json: global.json)
    }
  }

  struct Reconcile: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Check LangSmith for the original attempt without creating a new deployment.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Review UUID.", transform: DeploymentCommand.identifier) var id: UUID

    func run() async throws {
      await DeploymentCommand.receipt(DeploymentReconcile.self, .init(id: id), json: global.json)
    }
  }

  struct Cleanup: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Ask the Mac owner to remove this review’s identified deployment from LangSmith.")
    @OptionGroup var global: GlobalOptions
    @Argument(help: "Review UUID.", transform: DeploymentCommand.identifier) var id: UUID
    @Flag(help: "Confirm the removal request. The Mac will ask for owner approval.") var confirm = false

    mutating func validate() throws {
      guard confirm else {
        throw ValidationError("Review deploy status first, then pass --confirm to remove.")
      }
    }

    func run() async throws {
      await DeploymentCommand.receipt(DeploymentCleanup.self, .init(id: id), json: global.json)
    }
  }

  struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "List this account’s local deployment reviews and receipts.")
    @OptionGroup var global: GlobalOptions

    func run() async throws {
      await DeploymentCommand.request(DeploymentList.self, EmptyParams(), json: global.json) {
        try DeploymentOutput.history($0, json: global.json)
      }
    }
  }

  private static func receipt<C: WorkspaceCommand>(
    _ command: C.Type, _ params: C.Params, json: Bool
  ) async where C.Result == DeploymentReceipt {
    await request(command, params, json: json) { try DeploymentOutput.receipt($0, json: json) }
  }

  private static func request<C: WorkspaceCommand>(
    _ command: C.Type, _ params: @autoclosure () throws -> C.Params, json: Bool,
    render: (C.Result) throws -> String
  ) async {
    do {
      let input = try params()
      let client = try await Link.open()
      let result: C.Result
      do {
        let options: RequestOptions
        switch C.method {
        case .deploymentConnect: options = Link.mutation(timeout: .seconds(600))
        case .deploymentVerify: options = RequestOptions(timeout: .seconds(270))
        default: options = C.method.isMutation ? Link.mutation(timeout: .seconds(180)) : RequestOptions()
        }
        result = try await client.request(command, input, options: options)
      } catch {
        await client.close()
        throw error
      }
      await client.close()
      print(try render(result))
    } catch {
      // Transport messages and decoder diagnostics can include private request fields.
      let code = WorkspaceError.from(error).code
      Output.fail(WorkspaceError(code, DeploymentFailure.describe(code, method: C.method)), json: json)
    }
  }
}
