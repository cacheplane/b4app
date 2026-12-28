import ArgumentParser
import Foundation
import WorkspaceClient
import WorkspaceProtocol

struct ProjectSyncCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "project-sync",
    abstract: "Back up one trusted B4 project to the signed-in Hub and optionally request private previews.",
    subcommands: [Start.self, Status.self, Stop.self])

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

    mutating func validate() throws {
      guard !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        project.rangeOfCharacter(from: .controlCharacters) == nil
      else {
        throw ValidationError("Select a trusted project folder.")
      }
    }

    func run() async throws {
      await request(
        ProjectSyncStart.self, .init(project: Server.absolute(project), preview: preview),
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
    @Argument(
      help: "Project UUID from project-sync status.",
      transform: { value -> UUID in
        guard let id = UUID(uuidString: value) else { throw ValidationError("Provide the project UUID.") }
        return id
      }) var id: UUID

    func run() async throws {
      await request(ProjectSyncStop.self, .init(id: id), json: global.json, render: summary)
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
        let options = C.method.isMutation ? Link.mutation(timeout: .seconds(180)) : RequestOptions()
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
