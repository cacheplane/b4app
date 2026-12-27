import Foundation
import WorkspaceProtocol

enum DeploymentOutput {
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
    if let id = result.assistantID { lines.append("  assistant   \(id)") }
    if let url = result.consoleURL { lines.append("  console     \(url.absoluteString)") }
    lines += [
      "  graphs      \(package.graphs.joined(separator: ", "))",
      "  test        Owner greets Ada through Hello. A second user and an anonymous caller must be denied thread access.",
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
    fields["updatedAt"] = .string(result.updatedAt.ISO8601Format())
    fields["cost"] = .string(result.cost)
    fields["bindings"] = .array(result.bindings.map(JSONValue.string))
    fields["canSubmit"] = .bool(result.canSubmit)
    fields["canReconcile"] = .bool(result.canReconcile)
    fields["canCleanup"] = .bool(result.canCleanup)
    if let url = result.consoleURL { fields["consoleURL"] = .string(url.absoluteString) }
    return .object(fields)
  }
}
