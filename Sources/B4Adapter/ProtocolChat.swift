import Foundation
import WorkspaceProtocol

package enum ProtocolChat {
  package static func supports(_ agent: AgentProtocol.Agent, profile: ProtocolPeerProfile) -> Bool {
    let flags = agent.capabilities
    guard !agent.agentID.isEmpty, agent.agentID != ".", agent.agentID != "..",
      !agent.agentID.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
      flags["ap.io.messages"] != .bool(false), flags["ap.io.streaming"] != .bool(false)
    else { return false }
    if profile == .agentProtocol { return true }
    // A host without background runs (b4run's `host-reduced` profile) still lists commands, but
    // refuses every `run.start` with `not_supported`: such an agent cannot chat.
    let negotiated = flags["run.b4.protocol"]
    let transports = negotiated?["transports"]
    return negotiated?["backgroundRuns"] == .bool(true)
      && transports?["sse"] == .bool(true) && transports?["commands"] == .bool(true)
      && flags["run.b4.recovery"] != nil
      && AgentProtocol.PermissionPolicy(agent: agent, selected: agent.agentID) != nil
  }

  package static func accepts(_ schema: AgentProtocol.Value, for id: String) -> Bool {
    guard case .string(let returned) = schema["agent_id"], returned.utf8.elementsEqual(id.utf8),
      let input = schema["input_schema"], let output = schema["output_schema"]
    else { return false }
    return messages(in: input, input: true) && messages(in: output, input: false)
  }

  /// Only resolve document-local references. Discovery must never follow a schema URL.
  private static func messages(in document: AgentProtocol.Value, input: Bool) -> Bool {
    func resolve(_ value: AgentProtocol.Value?) -> AgentProtocol.Value? {
      var current = value
      var visited = Set<String>()
      while let ref = current?["$ref"] {
        guard case .string(let pointer) = ref, pointer.hasPrefix("#/"), visited.insert(pointer).inserted
        else { return nil }
        current = document
        for token in pointer.dropFirst(2).split(separator: "/", omittingEmptySubsequences: false) {
          let key = String(token).replacingOccurrences(of: "~1", with: "/")
            .replacingOccurrences(of: "~0", with: "~")
          current = current?[key]
        }
      }
      return current
    }
    guard let root = resolve(document), root["type"] == nil || root["type"] == .string("object"),
      let list = resolve(root["properties"]?["messages"]), list["type"] == .string("array")
    else { return false }
    if input, case .array(let required) = root["required"],
      required.contains(where: { $0 != .string("messages") })
    {
      return false
    }
    if case .integer(let max) = list["maxItems"], max < 1 { return false }
    if input, case .integer(let min) = list["minItems"], min > 1 { return false }
    if let items = list["items"] {
      guard let item = resolve(items), case .object = item,
        item["type"] == nil || item["type"] == .string("object")
      else { return false }
      let fields = input ? ["role", "content", "id"] : ["role", "content"]
      if input, case .array(let required) = item["required"],
        !required.allSatisfy(fields.map(AgentProtocol.Value.string).contains)
      {
        return false
      }
      for field in fields {
        guard let property = item["properties"]?[field] else {
          if item["additionalProperties"] == .bool(false) { return false }
          continue
        }
        guard let value = resolve(property), case .object = value else { return false }
        if let type = value["type"], type != .string("string") {
          guard !input, field == "content", type == .string("array") else { return false }
        }
        if input && field == "role" {
          if let role = value["const"], role != .string("user") { return false }
          if case .array(let roles) = value["enum"], !roles.contains(.string("user")) { return false }
        }
      }
    }
    return true
  }
}
