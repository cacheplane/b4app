import Foundation
import Synchronization
import Testing
import WorkspaceProtocol

@testable import Coordinator

/// Scripted HTTP replies keep the production request builders and response checks in the loop.
actor CloudWire {
  private var replies: [(Int, JSONValue)]
  private(set) var requests: [URLRequest] = []

  init(_ replies: [(Int, JSONValue)]) {
    self.replies = replies
  }

  nonisolated var client: LangSmithCloud {
    LangSmithCloud { request in try await self.respond(request) }
  }

  private func respond(_ request: URLRequest) throws -> (Int, Data) {
    requests.append(request)
    guard !replies.isEmpty else { throw URLError(.networkConnectionLost) }
    let (status, body) = replies.removeFirst()
    return (status, try JSONCoding.encoder.encode(body))
  }
}

struct CloudFixture {
  let destination = CloudDestination(workspaceID: UUID(), name: "hello-test", apiKey: "control-test")
  let bindings = CloudBindings(modelKey: "model-test", owner: "owner-test", peer: "peer-test")
  let revision = LangSmithDeployment.Revision(deploymentId: UUID(), revisionId: UUID())
  var id: UUID { revision.deploymentId }
  var controlPath: String { "/v2/deployments/\(id.uuidString.lowercased())" }
  var latest: JSONValue { .string(revision.revisionId.uuidString.lowercased()) }
  let object = "uploads/unique/archive.tar.gz"
  var uploadURL: String { "https://storage.googleapis.com/bucket/\(object)?X-Goog-Signature=test" }

  func admitting(_ count: Int) -> CloudDestination {
    final class Budget: Sendable {
      let remaining: Mutex<Int>
      init(_ count: Int) { remaining = Mutex(count) }
    }
    let budget = Budget(count)
    var limited = destination
    limited.authorize = {
      try budget.remaining.withLock { remaining in
        guard remaining > 0 else { throw CloudFailure.refused }
        remaining -= 1
      }
    }
    return limited
  }

  func server(_ updates: [String: JSONValue] = [:]) -> JSONValue {
    let fields: [String: JSONValue] = [
      "tenant_id": .string(destination.workspaceID.uuidString),
      "name": .string(destination.name), "id": .string(id.uuidString),
      "source": "internal_source", "source_config": ["deployment_type": "dev_zero"],
      "shareable": false, "deployment_tier": "SERVERLESS_S", "status": "READY",
      "latest_revision_id": .null, "active_revision_id": .null,
      "url": "https://hello-test-abcd.us.langgraph.app",
    ]
    return .object(fields.merging(updates) { _, new in new })
  }

  func build(_ status: String) -> JSONValue {
    ["id": latest, "source": "internal_source", "status": .string(status)]
  }

  func signed(_ url: String? = nil, headers: JSONValue? = nil) -> JSONValue {
    [
      "upload_url": .string(url ?? uploadURL), "object_path": .string(object),
      "upload_headers": headers ?? [
        "Host": "storage.googleapis.com", "X-Goog-Content-Length-Range": "1,10485760",
      ],
    ]
  }

  func body(_ request: URLRequest) throws -> JSONValue {
    try JSONCoding.decoder.decode(JSONValue.self, from: #require(request.httpBody))
  }
}

struct LangSmithCloudTests {
  private let f = CloudFixture()

  @Test func createsAPrivateServerAndPublishesOneArchive() async throws {
    let wire = CloudWire([
      (200, ["resources": [], "offset": 0]), (201, f.server()), (200, f.server()),
      (200, f.signed()), (200, .null), (200, f.server()), (200, f.server(["latest_revision_id": f.latest])),
    ])
    let client = wire.client
    let empty = try await client.lookup(f.destination)
    #expect(empty == nil)
    let id = try await client.create(f.destination)
    #expect(id == f.id)
    let archive = Data("reviewed.tar.gz".utf8)
    let revision = try await client.publish(f.destination, id: id, archive: archive, bindings: f.bindings)
    #expect(revision == f.revision.revisionId)
    let sent = await wire.requests
    try #require(sent.count == 7)
    #expect(sent.compactMap(\.httpMethod) == ["GET", "POST", "GET", "POST", "PUT", "GET", "PATCH"])
    #expect(sent[0].url?.query?.contains("name=hello-test") == true)
    #expect(sent[1].url?.path == "/v2/deployments")
    #expect(sent[2].url?.path == f.controlPath)
    #expect(sent[3].url?.path == f.controlPath + "/upload-url")
    #expect(sent[5].url?.path == f.controlPath)
    for (index, request) in sent.enumerated() where index != 4 {
      #expect(request.url?.host == "api.host.langchain.com")
      #expect(request.url?.scheme == "https")
      #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "control-test")
      #expect(
        request.value(forHTTPHeaderField: "X-Tenant-Id") == f.destination.workspaceID.uuidString.lowercased())
      #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }
    let create: JSONValue = [
      "name": "hello-test", "source": "internal_source", "source_config": ["deployment_type": "dev_zero"],
      "source_revision_config": [:], "secrets": [], "shareable": false,
    ]
    #expect(try f.body(sent[1]) == create)
    #expect(try f.body(sent[3]) == ["supports_upload_headers": true])
    let put = sent[4]
    #expect(put.url?.absoluteString == f.uploadURL)
    #expect(put.httpBody == archive)
    #expect(put.value(forHTTPHeaderField: "Content-Type") == "application/gzip")
    #expect(put.value(forHTTPHeaderField: "X-Goog-Content-Length-Range") == "1,10485760")
    for header in ["X-Api-Key", "X-Tenant-Id", "Authorization", "Host", "Cookie"] {
      #expect(put.value(forHTTPHeaderField: header) == nil)
    }
    let publish = try f.body(sent[6])
    #expect(publish["revision_source"] == "internal_source")
    #expect(publish["source_config"] == ["install_command": "npm ci --ignore-scripts"])
    #expect(
      publish["source_revision_config"] == [
        "source_tarball_path": .string(f.object), "langgraph_config_path": "langgraph.json",
      ])
    let secrets = try #require(publish["secrets"]?.arrayValue)
    #expect(secrets.count == 3)
    for (name, value) in [
      "OPENAI_API_KEY": "model-test", "B4_TRIAL_TOKEN": "owner-test", "B4_TRIAL_PEER_TOKEN": "peer-test",
    ] {
      #expect(
        secrets.contains(["name": .string(name), "value": .string(value), "type": "secret", "build": false]))
    }
  }

  @Test func refusesAmbiguousOrForeignInventoryAndUnsafeDelete() async {
    let drift: [[String: JSONValue]] = [
      ["id": .string(UUID().uuidString)], ["name": "hello-test-copy"], ["shareable": true],
      ["tenant_id": .string(UUID().uuidString)], ["source": "github"],
      ["deployment_tier": "DEDICATED_L"], ["compute_tier": "SERVERLESS_M"],
      ["url": "https://hello-test-abcd.us.langgraph.app.evil.test"],
      ["url": "https://another.us.langgraph.app"],
      ["url": "https://user@hello-test-abcd.us.langgraph.app"],
      ["url": "https://hello-test-abcd.us.langgraph.app:8080/"],
      ["url": "https://hello-test-abcd.us.langgraph.app/path"],
    ]
    for change in drift {
      let wire = CloudWire([(200, f.server(change))])
      let client = wire.client
      await #expect(throws: CloudFailure.drift) { try await client.remove(f.destination, id: f.id) }
      #expect(await wire.requests.count == 1)
    }
    let wire = CloudWire([(200, ["resources": [f.server(), f.server()], "offset": 2])])
    await #expect(throws: CloudFailure.drift) {
      try await wire.client.lookup(f.destination)
    }
  }

  @Test func uploadIsRestrictedToTheSignedObjectAndSafeHeaders() async {
    let hostile: [JSONValue] = [
      f.signed("https://storage.googleapis.com.evil.test/bucket/\(f.object)?X-Goog-Signature=test"),
      f.signed("http://storage.googleapis.com/bucket/\(f.object)?X-Goog-Signature=test"),
      f.signed("https://user@storage.googleapis.com/bucket/\(f.object)?X-Goog-Signature=test"),
      f.signed("https://storage.googleapis.com/bucket/other?X-Goog-Signature=test"),
      f.signed("https://storage.googleapis.com/bucket/unrelated/\(f.object)?X-Goog-Signature=test"),
      f.signed(headers: ["X-Goog-Content-Length-Range": "100,200"]),
      f.signed(headers: ["Host": "another.test"]),
      f.signed(headers: ["Authorization": "bad"]),
      f.signed(headers: ["X-Goog-Content-Length-Range": "1,2\r\nCookie: value"]),
    ]
    for reply in hostile {
      let wire = CloudWire([(200, f.server()), (200, reply)])
      await #expect(throws: CloudFailure.drift) {
        try await wire.client.publish(
          f.destination, id: f.id, archive: Data([1]), bindings: f.bindings)
      }
      #expect(await wire.requests.count == 2)
    }
  }

  @Test func interruptedPublishNeverRetriesOrGuessesARevision() async {
    let accepted: [(Int, JSONValue)] = [
      (200, f.server()), (200, f.signed()), (200, .null), (200, f.server()),
    ]
    for response in [[], [(200, f.server())], [(307, ["private": "detail"])]] {
      let wire = CloudWire(accepted + response)
      await #expect(throws: CloudFailure.self) {
        try await wire.client.publish(
          f.destination, id: f.id, archive: Data([1]), bindings: f.bindings)
      }
      #expect(await wire.requests.count == 5)
    }
  }

  @Test func stopsAtEveryPublishBoundaryWhenAdmissionChanges() async {
    let replies: [(Int, JSONValue)] = [
      (200, f.server()), (200, f.signed()), (200, .null), (200, f.server()),
      (200, f.server(["latest_revision_id": f.latest])),
    ]
    for count in replies.indices {
      let wire = CloudWire(replies)
      await #expect(throws: CloudFailure.refused) {
        try await wire.client.publish(f.admitting(count), id: f.id, archive: Data([1]), bindings: f.bindings)
      }
      #expect(await wire.requests.count == count)
    }
  }

  @Test func refusesPublicationWhenAnotherRevisionArrivesDuringUpload() async {
    let wire = CloudWire([
      (200, f.server()), (200, f.signed()), (200, .null), (200, f.server(["latest_revision_id": f.latest])),
    ])
    await #expect(throws: CloudFailure.drift) {
      try await wire.client.publish(f.destination, id: f.id, archive: Data([1]), bindings: f.bindings)
    }
    let sent = await wire.requests
    #expect(sent.compactMap(\.httpMethod) == ["GET", "POST", "PUT", "GET"])
  }

  @Test func checksBothRevisionPointersImmediatelyBeforeDelete() async {
    var target = f.destination
    target.expectedRevision = f.revision.revisionId
    let other = JSONValue.string(UUID().uuidString)
    for changed in [
      f.server(), f.server(["latest_revision_id": other, "active_revision_id": f.latest]),
      f.server(["latest_revision_id": f.latest, "active_revision_id": other]),
    ] {
      let wire = CloudWire([(200, changed)])
      await #expect(throws: CloudFailure.drift) { try await wire.client.remove(target, id: f.id) }
      #expect(await wire.requests.count == 1)
    }
  }

  @Test func neverUpdatesAPreviouslyPublishedResource() async {
    let wire = CloudWire([(200, f.server(["latest_revision_id": f.latest]))])
    await #expect(throws: CloudFailure.drift) {
      try await wire.client.publish(
        f.destination, id: f.id, archive: Data([1]), bindings: f.bindings)
    }
    #expect(await wire.requests.count == 1)
  }

  @Test func waitsForDeletionEvenWhenTheOldRevisionStillAppears() async throws {
    let deleting = f.server([
      "status": "AWAITING_DELETE", "latest_revision_id": f.latest, "active_revision_id": f.latest,
    ])
    let wire = CloudWire([(200, deleting)])
    let snapshot = try await wire.client.inspect(f.destination, id: f.id)
    #expect(snapshot?.id == f.id)
    #expect(snapshot?.active == nil)
    #expect(snapshot?.endpoint == nil)
  }

  @Test func followsExactRevisionAndChecksDeletionAgainstScopedInventory() async throws {
    let wire = CloudWire([
      (200, f.server(["latest_revision_id": f.latest])), (200, f.build("BUILD_FAILED")),
      (200, f.server()), (204, .null), (404, .null), (200, ["resources": [], "offset": 0]),
    ])
    let client = wire.client
    let build = try await client.inspect(f.destination, id: f.id)
    #expect(build?.latest == f.revision.revisionId)
    #expect(build?.failed == true)
    try await client.remove(f.destination, id: f.id)
    let gone = try await client.inspect(f.destination, id: f.id)
    #expect(gone == nil)
    let sent = await wire.requests
    try #require(sent.count == 6)
    #expect(
      sent[1].url?.path == f.controlPath + "/revisions/" + f.revision.revisionId.uuidString.lowercased())
    #expect(sent[3].httpMethod == "DELETE")
    #expect(sent[3].url?.path == f.controlPath)
    #expect(sent[3].url?.query == "delete_tracing_project=true")
    #expect(sent[5].httpMethod == "GET")
  }

  @Test func acceptsAcknowledgmentsWithEvidenceAndChecksDeletionSeparately() async throws {
    let server = f.server(["source_config": [:]])
    let receipt = f.server(["latest_revision_id": f.latest, "source_config": ["deployment_type": nil]])
    let wire = CloudWire([
      (200, server), (200, server), (201, f.signed()), (200, .null), (200, server), (202, receipt),
      (200, receipt), (202, .null), (404, .null), (403, .null),
    ])
    let id = try await wire.client.create(f.destination)
    let revision = try await wire.client.publish(
      f.destination, id: id, archive: Data([1]), bindings: f.bindings)
    #expect(revision == f.revision.revisionId)
    var target = f.destination
    target.expectedRevision = revision
    try await wire.client.remove(target, id: id)
    await #expect(throws: CloudFailure.unavailable) {
      try await wire.client.inspect(f.destination, id: id)
    }
  }

  @Test func declinesTamperedOrOverlongResponses() async {
    let badReceipt = f.server([
      "latest_revision_id": f.latest, "source_revision_config": ["source_tarball_path": "other"],
    ])
    let wire = CloudWire([
      (200, f.server()), (200, f.signed()), (200, .null), (200, f.server()), (200, badReceipt),
    ])
    await #expect(throws: CloudFailure.drift) {
      try await wire.client.publish(f.destination, id: f.id, archive: Data([1]), bindings: f.bindings)
    }
    let huge = LangSmithCloud { _ in (200, Data(repeating: 0, count: 2 * 1024 * 1024 + 1)) }
    await #expect(throws: CloudFailure.unavailable) { try await huge.lookup(f.destination) }
  }

  @Test func transportDiagnosticIsDiscarded() async {
    let client = LangSmithCloud { _ in
      throw NSError(domain: "sensitive", code: 1, userInfo: [NSLocalizedDescriptionKey: "private"])
    }
    await #expect(throws: CloudFailure.unavailable) { try await client.create(f.destination) }
  }
}
