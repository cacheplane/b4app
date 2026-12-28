import Foundation
import WorkspaceProtocol

enum DeploymentOutput {
  /// A pinned assistant is evidence of a completed check. The phase on
  /// the receipt still determines whether the entire revision is ready.
  private static func mappings(_ graphs: [DeploymentGraph], phase: DeploymentPhase? = nil) -> [String] {
    graphs.flatMap { graph -> [String] in
      let check =
        graph.probe.map { graph.assistantID == nil ? "Run \($0.title)" : "\($0.title) invocation verified" }
        ?? "Discovery and access only, no invocation"
      var lines = ["  \(graph.route) → \(graph.graphID) · \(check)"]
      if let assistant = graph.assistantID {
        lines.append("    last successful check · assistant \(assistant)")
      } else if let phase, phase != .planned {
        lines.append("    no successful check recorded")
      }
      return lines
    }
  }

  /// Always include the route mapping, including for receipts that
  /// predate multi-graph support and have a derived mapping.
  private static func graphFields(_ graphs: [DeploymentGraph]) -> JSONValue {
    .array(
      graphs.map { graph in
        .object([
          "route": .string(graph.route), "graphID": .string(graph.graphID),
          "probe": graph.probe.map { .string($0.rawValue) } ?? .null,
          "assistantID": graph.assistantID.map { .string($0.uuidString) } ?? .null,
        ])
      })
  }

  static func packed(_ result: DeploymentPacked, json: Bool) throws -> String {
    if json {
      var fields = try JSONValue(encoding: result).objectValue ?? [:]
      fields.removeValue(forKey: "reviewedGraphs")
      fields["profile"] = result.profile.map { .string($0.rawValue) } ?? .null
      fields["graphs"] = graphFields(result.graphs)
      fields["canPlan"] = .bool(result.profile != nil)
      return try Format.jsonOk(JSONValue.object(fields))
    }
    let inspection = result.inspection
    var lines = [
      "LangSmith package · \(inspection.fileCount) local files · unverified",
      "  stage       \(result.stage)",
      "  report      \(result.report)",
      "  source      \(inspection.treeSha256)",
      "  recipe      \(inspection.recipeSha256)",
      "  stage hash  \(inspection.stageSha256)",
    ]
    if result.profile != nil && !result.graphs.isEmpty {
      lines.append("Checks after deployment")
      lines += mappings(result.graphs)
    } else {
      lines.append("  graphs      \(inspection.graphs.joined(separator: ", "))")
    }
    lines.append("Included files")
    lines += result.files.map { "  \($0)" }
    if let profile = result.profile {
      func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
      }
      lines.append("\(profile.title) is ready for review. Nothing was uploaded.")
      lines.append("Set WORKSPACE_ID to your US LangSmith workspace UUID, then run")
      lines.append(
        "agent-workspace deploy plan --workspace \"$WORKSPACE_ID\" --name \(profile.rawValue) --stage \(quoted(result.stage)) --report \(quoted(result.report))"
      )
    } else {
      lines.append(
        "Local package only. Check the v2 deployment requirements for routes, authentication and dependencies."
      )
    }
    return lines.joined(separator: "\n")
  }

  static func history(_ result: DeploymentListing, json: Bool) throws -> String {
    if json {
      return try Format.jsonOk(["receipts": result.receipts.map(fields)])
    }
    guard !result.receipts.isEmpty else {
      return "No deployment reviews for this account. Start with agent-workspace deploy plan --help."
    }
    var lines = result.receipts.map {
      "\($0.id)  \($0.phase.rawValue)  \($0.name)  \($0.updatedAt.ISO8601Format())"
    }
    lines.append("Read a receipt with agent-workspace deploy status <review-id>.")
    return lines.joined(separator: "\n")
  }

  static func receipt(_ result: DeploymentReceipt, json: Bool) throws -> String {
    if json { return try Format.jsonOk(fields(result)) }
    let package = result.inspection
    var lines = [
      "LangSmith · \(result.name) · \(result.phase.rawValue)",
      "  review      \(result.id)",
      "  workspace   \(result.workspaceID) (US, private)",
      "  observed    \(result.updatedAt.ISO8601Format())",
      "  status      \(result.message)",
    ]
    if let id = result.deploymentID { lines.append("  deployment  \(id)") }
    if let id = result.revisionID { lines.append("  revision    \(id)") }
    if result.graphs.isEmpty, let id = result.assistantID { lines.append("  assistant   \(id)") }
    if let url = result.consoleURL { lines.append("  console     \(url.absoluteString)") }
    if result.graphs.isEmpty {
      lines.append("  graphs      \(package.graphs.joined(separator: ", "))")
    } else {
      lines.append("  checks      B4 route → LangSmith graph")
      lines += mappings(result.graphs, phase: result.phase)
    }
    lines += [
      "  test        \(result.probeDescription)",
      "  bindings    \(result.bindings.joined(separator: ", "))",
      "  estimate    \(result.cost)",
      "  source      \(package.treeSha256)",
      "  recipe      \(package.recipeSha256)",
      "  stage       \(package.stageSha256)",
    ]
    if result.phase == .planned {
      lines.append("\(result.files.count) included files")
      lines += result.files.map { "  \($0)" }
      if result.canSubmit {
        lines.append("Pending owner approval. Review the files and costs, then confirm on this Mac.")
        lines.append("agent-workspace deploy submit \(result.id) --confirm-stage \(package.stageSha256)")
      } else {
        lines.append("Missing credentials. Configure this workspace, then create a new plan.")
        lines.append("agent-workspace deploy configure --workspace \(result.workspaceID)")
      }
    }
    switch result.phase {
    case .submitting, .uploading, .deploying, .verifying, .removing:
      lines.append("Work is pending. Check agent-workspace deploy status \(result.id).")
    case .unconfirmed:
      lines.append("Check the original attempt before starting another deployment.")
    default: break
    }
    if result.canReconcile { lines.append("agent-workspace deploy reconcile \(result.id)") }
    if result.canCleanup {
      lines.append("To remove this deployment, run agent-workspace deploy cleanup \(result.id) --confirm")
    }
    return lines.joined(separator: "\n")
  }

  /// Include the computed review facts as well as the fields stored on a local receipt.
  private static func fields(_ result: DeploymentReceipt) throws -> JSONValue {
    var fields = try JSONValue(encoding: result).objectValue ?? [:]
    fields.removeValue(forKey: "reviewedGraphs")
    fields["updatedAt"] = .string(result.updatedAt.ISO8601Format())
    fields["profile"] = .string(result.profile.rawValue)
    fields["test"] = .string(result.probeDescription)
    fields["graphs"] = graphFields(result.graphs)
    fields["cost"] = .string(result.cost)
    fields["bindings"] = .array(result.bindings.map(JSONValue.string))
    fields["canSubmit"] = .bool(result.canSubmit)
    fields["canReconcile"] = .bool(result.canReconcile)
    fields["canCleanup"] = .bool(result.canCleanup)
    if let url = result.consoleURL { fields["consoleURL"] = .string(url.absoluteString) }
    return .object(fields)
  }
}
