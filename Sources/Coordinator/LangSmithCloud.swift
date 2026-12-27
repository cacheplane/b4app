import Foundation
import WorkspaceProtocol

/// Pinned US hosted contract for a new, private, Small Serverless deployment.
/// A name match is useful inventory, never authorization to update or remove it.
extension LangSmithCloud {
  private func control(
    _ destination: CloudDestination, _ method: String, _ suffix: String = "", body: JSONValue? = nil
  ) async throws -> Response {
    guard Self.validCredential(destination.apiKey),
      destination.name.wholeMatch(of: #/[a-z0-9][a-z0-9-]*/#) != nil,
      let url = URL(string: "https://api.host.langchain.com/v2/deployments" + suffix)
    else { throw CloudFailure.refused }
    var request = try request(method, url, body: body)
    request.setValue(destination.apiKey, forHTTPHeaderField: "X-Api-Key")
    request.setValue(destination.workspaceID.uuidString.lowercased(), forHTTPHeaderField: "X-Tenant-Id")
    let response = try await send(request, for: destination)
    switch response.status {
    case 200..<300, 404:
      return response
    case 400, 401, 403, 409, 422:
      throw method == "GET" ? CloudFailure.unavailable : CloudFailure.refused
    default:
      throw CloudFailure.unavailable
    }
  }

  private func snapshot(
    _ server: JSONValue, _ destination: CloudDestination, expected: UUID? = nil
  ) throws -> CloudSnapshot {
    let type = server["source_config"]?["deployment_type"]
    guard let id = server["id"]?.stringValue.flatMap(UUID.init(uuidString:)),
      expected == nil || id == expected,
      server["tenant_id"]?.stringValue.flatMap(UUID.init(uuidString:)) == destination.workspaceID,
      server["name"]?.stringValue == destination.name, server["shareable"] == false,
      server["source"] == "internal_source", server["deployment_tier"] == "SERVERLESS_S",
      type == nil || type == .null || type == "dev_zero",
      ["compute_tier", "database_tier"].allSatisfy({ server[$0] == nil || server[$0] == "SERVERLESS_S" })
    else { throw CloudFailure.drift }
    func revision(_ field: String) throws -> UUID? {
      if server[field] == .null { return nil }
      guard let value = server[field]?.stringValue.flatMap(UUID.init(uuidString:))
      else { throw CloudFailure.drift }
      return value
    }
    var endpoint: URL?
    if let field = server["url"], field != .null {
      guard let raw = field.stringValue, let url = URL(string: raw, encodingInvalidCharacters: false),
        let host = url.host, raw == "https://\(host)" || raw == "https://\(host)/",
        host.hasPrefix(destination.name + "-"),
        host.dropFirst(destination.name.count + 1).wholeMatch(of: #/[a-z0-9-]+\.us\.langgraph\.app/#) != nil
      else { throw CloudFailure.drift }
      endpoint = url
    }
    return try CloudSnapshot(
      id: id, latest: revision("latest_revision_id"), active: revision("active_revision_id"),
      failed: false, endpoint: endpoint)
  }

  func lookup(_ destination: CloudDestination) async throws -> CloudSnapshot? {
    let response = try await control(destination, "GET", "?name=\(destination.name)&limit=2")
    guard response.status == 200, let rows = try response.json()["resources"]?.arrayValue
    else { throw CloudFailure.unavailable }
    guard rows.count <= 1 else { throw CloudFailure.drift }
    return try rows.first.map { try snapshot($0, destination) }
  }

  func create(_ destination: CloudDestination) async throws -> UUID {
    let response = try await control(
      destination, "POST",
      body: [
        "name": .string(destination.name), "source": "internal_source",
        "source_config": ["deployment_type": "dev_zero"],
        "source_revision_config": [:], "secrets": [], "shareable": false,
      ])
    guard response.succeeded else { throw CloudFailure.unavailable }
    let server = try snapshot(response.json(), destination)
    guard server.latest == nil, server.active == nil else { throw CloudFailure.drift }
    return server.id
  }

  func publish(
    _ destination: CloudDestination, id: UUID, archive: Data, bindings: CloudBindings
  ) async throws -> UUID {
    try checkBindings(bindings, destination)
    let path = "/" + id.uuidString.lowercased()
    func requireEmpty() async throws {
      let check = try await control(destination, "GET", path)
      guard check.status == 200 else { throw CloudFailure.drift }
      let empty = try snapshot(check.json(), destination, expected: id)
      guard empty.latest == nil, empty.active == nil else { throw CloudFailure.drift }
    }
    try await requireEmpty()
    let grant = try await control(
      destination, "POST", path + "/upload-url", body: ["supports_upload_headers": true])
    guard grant.succeeded else { throw CloudFailure.unavailable }
    let object = try await upload(archive, grant: grant.json(), for: destination)

    func secret(_ name: String, _ value: String) -> JSONValue {
      ["name": .string(name), "value": .string(value), "build": false, "type": "secret"]
    }
    try await requireEmpty()
    let response = try await control(
      destination, "PATCH", path,
      body: [
        "revision_source": "internal_source",
        "source_revision_config": [
          "source_tarball_path": .string(object), "langgraph_config_path": "langgraph.json",
        ],
        "source_config": ["install_command": "npm ci --ignore-scripts"],
        "secrets": [
          secret("B4_TRIAL_TOKEN", bindings.owner), secret("B4_TRIAL_PEER_TOKEN", bindings.peer),
          secret("OPENAI_API_KEY", bindings.modelKey),
        ],
      ])
    guard response.succeeded else { throw CloudFailure.unavailable }
    // Only this mutation receipt can pin the revision. Never fall back to
    // the latest build returned by a subsequent inventory query.
    let body = try response.json()
    let receipt = try snapshot(body, destination, expected: id)
    let source = body["source_revision_config"]?["source_tarball_path"]
    guard source == nil || source == .null || source?.stringValue == object,
      let revision = receipt.latest, receipt.active == nil || receipt.active == revision
    else { throw CloudFailure.drift }
    return revision
  }

  func inspect(_ destination: CloudDestination, id: UUID) async throws -> CloudSnapshot? {
    let path = "/" + id.uuidString.lowercased()
    let response = try await control(destination, "GET", path)
    if response.status == 404 {
      // A bare 404 does not establish that access to the workspace survived.
      guard try await lookup(destination) == nil else { throw CloudFailure.drift }
      return nil
    }
    guard response.status == 200 else { throw CloudFailure.unavailable }
    let server = try response.json()
    let current = try snapshot(server, destination, expected: id)
    // A pending deletion may still list its last revision even after the
    // revision endpoint has disappeared. Only confirmed absence ends cleanup.
    if server["status"] == "AWAITING_DELETE" || server["status"] == "AWAITING_FINAL_DELETE" {
      return CloudSnapshot(id: id, latest: current.latest, active: nil, failed: false, endpoint: nil)
    }
    guard let latest = current.latest else { return current }
    let revision = try await control(
      destination, "GET", path + "/revisions/" + latest.uuidString.lowercased())
    guard revision.status == 200 else { throw CloudFailure.unavailable }
    let build = try revision.json()
    guard build["id"]?.stringValue.flatMap(UUID.init(uuidString:)) == latest,
      build["source"] == "internal_source", let status = build["status"]?.stringValue
    else { throw CloudFailure.drift }
    let failed = ["CREATE_FAILED", "BUILD_FAILED", "DEPLOY_FAILED", "SKIPPED", "INTERRUPTED"].contains(status)
    if current.active == latest && (status != "DEPLOYED" || server["status"] != "READY") {
      throw CloudFailure.drift
    }
    return CloudSnapshot(
      id: id, latest: latest, active: current.active, failed: failed, endpoint: current.endpoint)
  }

  func remove(_ destination: CloudDestination, id: UUID) async throws {
    let path = "/" + id.uuidString.lowercased()
    let response = try await control(destination, "GET", path)
    guard response.status == 200 else { throw CloudFailure.drift }
    let current = try snapshot(response.json(), destination, expected: id)
    guard current.latest == destination.expectedRevision,
      current.active == nil || current.active == destination.expectedRevision
    else { throw CloudFailure.drift }
    let deletion = try await control(destination, "DELETE", path + "?delete_tracing_project=true")
    guard deletion.succeeded else { throw CloudFailure.unavailable }
  }
}
