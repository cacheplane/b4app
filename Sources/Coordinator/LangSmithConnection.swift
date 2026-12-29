import Foundation
import WorkspaceProtocol

/// Onboarding is independent of the deployment writer. The only two network actions are pinned
/// inventory reads. Workspace labels stay in the system chooser and never enter a receipt.
struct LangSmithConnection: Sendable {
  struct Choice: Sendable {
    let id: UUID
    let label: String
  }

  enum Step: Sendable {
    case discover
    case select([Choice])
  }

  struct Entry: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let value: String
    var selection: UUID?
    var description: String { "Workspace entry (redacted)" }
    var debugDescription: String { description }
  }

  typealias Prompt = @Sendable (Step, ScopeGate) async -> Entry?
  var prompt: Prompt = securePrompt
  var transport: LangSmithCloud.Transport = LangSmithCloud.transmit

  private func read(
    _ url: URL, key: String, workspace: UUID?, authorize: () throws -> Void
  ) async throws -> JSONValue {
    guard LangSmithCloud.validCredential(key), !key.hasPrefix("sk-") else { throw Self.rejected }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.httpMethod = "GET"
    request.setValue(key, forHTTPHeaderField: "X-Api-Key")
    if let workspace {
      request.setValue(workspace.uuidString.lowercased(), forHTTPHeaderField: "X-Tenant-Id")
    }
    try authorize()
    let response: (Int, Data)
    do {
      response = try await transport(request)
    } catch {
      throw Self.unavailable
    }
    try authorize()
    switch response.0 {
    case 401, 403: throw Self.rejected
    case 200: break
    default: throw Self.unavailable
    }
    guard response.1.count <= 2 * 1024 * 1024,
      let json = try? JSONCoding.decoder.decode(JSONValue.self, from: response.1)
    else { throw Self.invalid }
    return json
  }

  func discover(key: String, workspace: UUID?, authorize: () throws -> Void) async throws -> [Choice] {
    let result = try await read(
      URL(string: "https://api.smith.langchain.com/api/v1/workspaces")!,
      key: key, workspace: nil, authorize: authorize)
    guard let rows = result.arrayValue else { throw Self.invalid }
    var seen = Set<UUID>()
    var choices = [Choice]()
    for row in rows {
      guard let id = row["id"]?.stringValue.flatMap(UUID.init(uuidString:)),
        seen.insert(id).inserted, let deleted = row["is_deleted"]?.boolValue
      else { throw Self.invalid }
      guard !deleted, workspace == nil || workspace == id else { continue }
      // Do not show control characters, a reflected credential or markup in a system prompt.
      let name = row["display_name"]?.stringValue ?? ""
      let label =
        name.wholeMatch(of: #/[a-zA-Z0-9 ._()\-]{1,60}/#) != nil
          && !name.localizedCaseInsensitiveContains(key) && !name.contains("lsv2_") && !name.contains("sk-")
        ? "\(name) · \(id)" : id.uuidString
      choices.append(Choice(id: id, label: label))
    }
    guard !choices.isEmpty else { throw WorkspaceError(.notFound, "No matching active workspace.") }
    return choices
  }

  func check(key: String, workspace: UUID, authorize: () throws -> Void) async throws {
    let result = try await read(
      URL(string: "https://api.host.langchain.com/v2/deployments?limit=1")!,
      key: key, workspace: workspace, authorize: authorize)
    guard let rows = result["resources"]?.arrayValue, rows.count <= 1,
      rows.allSatisfy({ $0["tenant_id"]?.stringValue.flatMap(UUID.init(uuidString:)) == workspace })
    else { throw Self.invalid }
  }

  static let rejected = WorkspaceError(.credentialRejected, "Check the workspace and keys.")
  static let canceled = WorkspaceError(.authRequired, "The workspace prompt was canceled.")
  private static let unavailable = WorkspaceError(.endpointUnavailable, "Unable to confirm workspace access.")
  private static let invalid = WorkspaceError(.protocolInvalid, "Unexpected LangSmith inventory.")
}

/// A coordinator has no application window. macOS runs its secure dialog on the console.
/// Keep the blocking wait off the coordinator's actor and every cooperative executor.
extension LangSmithConnection {
  static func securePrompt(_ step: Step, gate: ScopeGate) async -> Entry? {
    await withCheckedContinuation { continuation in
      let thread = Thread { continuation.resume(returning: dialog(step, gate: gate)) }
      thread.name = "b4app.langsmith"
      thread.start()
    }
  }

  private static func dialog(_ step: Step, gate: ScopeGate) -> Entry? {
    guard !gate.isClosing else { return nil }
    var fields: [String: Any] = [
      kCFUserNotificationAlertHeaderKey as String: "Connect B4 to LangSmith US",
      kCFUserNotificationAlternateButtonTitleKey as String: "Cancel",
    ]
    switch step {
    case .discover:
      fields[kCFUserNotificationAlertMessageKey as String] =
        "B4 will list workspaces at api.smith.langchain.com. Use a dedicated US LangSmith key."
      fields[kCFUserNotificationDefaultButtonTitleKey as String] = "Find workspaces"
      fields[kCFUserNotificationTextFieldTitlesKey as String] = ["LangSmith API key"]
    case .select(let choices):
      // Reserve zero for no selection. The response has eight bits for the menu index.
      guard (1...255).contains(choices.count) else { return nil }
      fields[kCFUserNotificationPopUpTitlesKey as String] = ["Choose a workspace"] + choices.map(\.label)
      fields[kCFUserNotificationAlertMessageKey as String] =
        "B4 checks read access at api.host.langchain.com. The OpenAI key stays in Keychain until you approve a deployment. No model call."
      fields[kCFUserNotificationDefaultButtonTitleKey as String] = "Check access"
      fields[kCFUserNotificationTextFieldTitlesKey as String] = ["OpenAI API key"]
    }
    var error: Int32 = 0
    let flags = CFOptionFlags(kCFUserNotificationNoteAlertLevel) | CFUserNotificationSecureTextField(0)
    guard let dialog = CFUserNotificationCreate(nil, 120, flags, &error, fields as CFDictionary),
      error == 0
    else { return nil }
    // Bound both the system dialog and our wait. A sign-out must take a chooser containing
    // the old account’s workspaces off screen, even when no one answers the prompt.
    let deadline = ContinuousClock.now + .seconds(120)
    while !gate.isClosing && ContinuousClock.now < deadline {
      var response: CFOptionFlags = 0
      let status = CFUserNotificationReceiveResponse(dialog, 1, &response)
      if status == 0 {
        guard !gate.isClosing, ContinuousClock.now < deadline,
          let entered = CFUserNotificationGetResponseValue(dialog, kCFUserNotificationTextFieldValuesKey, 0)
        else { return nil }
        return choice(step, response: response, entered: entered as String)
      }
      // Receiving can time out repeatedly. Avoid spinning if the system service fails immediately.
      Thread.sleep(forTimeInterval: 0.1)
    }
    CFUserNotificationCancel(dialog)
    return nil
  }

  static func choice(_ step: Step, response: CFOptionFlags, entered: String) -> Entry? {
    guard response & 3 == CFOptionFlags(kCFUserNotificationDefaultResponse) else { return nil }
    let value = entered.trimmingCharacters(in: .whitespacesAndNewlines)
    switch step {
    case .discover: return Entry(value: value)
    case .select(let choices):
      let index = Int((response >> 24) & 0xff) - 1
      guard choices.indices.contains(index) else { return nil }
      return Entry(value: value, selection: choices[index].id)
    }
  }
}
