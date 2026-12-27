import ArgumentParser
import Coordinator
import Foundation
import WorkspaceProtocol

struct DeploymentCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "deployment", abstract: "Inspect a local LangSmith deployment package.",
    subcommands: [Inspect.self])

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
