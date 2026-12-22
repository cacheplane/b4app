import Foundation
import WorkspaceProtocol

/// What a request card offers, decided without SwiftUI. A wider allow is drawn only where the
/// request's adapter said the runtime applies one, and it is named for how far it reaches: Codex
/// stops asking for the session, B4 keeps the grant itself (D-248). Both send `allow_always`.
struct RequestChoices: Equatable {
  struct Choice: Equatable, Identifiable {
    let decision: RuntimeDecision
    let label: String
    /// The button's accessibility identifier.
    let identifier: String
    var id: String { identifier }
  }

  let choices: [Choice]
  /// What the wider allow covers, when the request names one rule; drawn above the buttons.
  let reach: String?

  /// `payload` is a runtime request's payload.
  init(payload: JSONValue) {
    var choices = [Choice(decision: .allowOnce, label: "Allow once", identifier: "allow-once")]
    switch AllowScope(requestPayload: payload) {
    case .session:
      choices.append(Choice(decision: .allowAlways, label: "Allow for session", identifier: "allow-wider"))
    case .always:
      choices.append(Choice(decision: .allowAlways, label: "Always allow", identifier: "allow-wider"))
    case nil: break
    }
    choices.append(Choice(decision: .deny, label: "Deny", identifier: "deny"))
    self.choices = choices
    let wider = choices.first { $0.decision == .allowAlways }?.label
    if let wider, let rule = AllowScope.rule(requestPayload: payload) {
      reach = "\(wider) covers \(rule)"
    } else {
      reach = nil
    }
  }

  /// The request is drawn as an agent-protocol prompt rather than a harness request (a B4 connection's
  /// historical request is neither).
  static func isProtocolPrompt(_ request: RuntimeRequest, connection: Connection?) -> Bool {
    connection?.kind != .b4
      && (connection?.kind == .agentProtocol || request.id.hasPrefix("protocol.prompt."))
  }

  /// An agent-protocol prompt can be answered here: a B4 peer's `protocol.prompt.` request.
  static func protocolPromptSupported(_ request: RuntimeRequest, connection: Connection?) -> Bool {
    connection?.kind == .agentProtocol && connection?.peerProfile == .b4
      && request.id.hasPrefix("protocol.prompt.")
  }

  /// A protocol request supplies its complete allowlist. A cached or unsupported schema
  /// cannot inherit the choices of a harness request.
  static func protocolChoices(_ request: RuntimeRequest, now: Date = Date()) -> [Choice] {
    guard request.kind == .toolPermission, request.state == .pending,
      let allowed = request.payload["allowedDecisions"]?.arrayValue
    else { return [] }
    let expiry = request.payload["expiresAt"]?.stringValue
    let deadline = expiry.map {
      Timestamp.date(from: $0) ?? (try? Date.ISO8601FormatStyle().parse($0)) ?? .distantPast
    }
    let expired = request.payload["expired"]?.boolValue == true || (deadline ?? .distantFuture) <= now
    var choices: [Choice] = []
    if !expired && allowed.contains("once") {
      choices.append(Choice(decision: .allowOnce, label: "Allow once", identifier: "allow-once"))
    }
    if !expired && allowed.contains("always") && request.payload["allowAlways"]?.boolValue == true {
      choices.append(Choice(decision: .allowAlways, label: "Always allow", identifier: "allow-wider"))
    }
    if allowed.contains("deny") {
      choices.append(Choice(decision: .deny, label: expired ? "Abandon request" : "Deny", identifier: "deny"))
    }
    return choices
  }

  /// Whether a question takes several of its options. One with no options is a text field either way.
  static func isMultiSelect(_ question: JSONValue) -> Bool {
    question["multiSelect"]?.boolValue == true && !(question["options"]?.arrayValue ?? []).isEmpty
  }

  /// A several-answer question's answer: the labels of the chosen options (by position, so two options
  /// with one label are ticked apart) in the order the question lists them, then what was typed, when
  /// anything was.
  static func answer(options: [String], chosen: Set<Int>, other: String) -> [String] {
    let typed = other.trimmingCharacters(in: .whitespacesAndNewlines)
    let labels = options.indices.filter(chosen.contains).map { options[$0] }
    return labels + (typed.isEmpty ? [] : [typed])
  }
}
