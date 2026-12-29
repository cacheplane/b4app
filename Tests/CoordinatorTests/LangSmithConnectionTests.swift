import Foundation
import Testing
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

@testable import Coordinator

@Suite(.serialized) struct LangSmithConnectionTests {
  private let id = UUID()
  private let other = UUID()
  private let control = "fixture-private-control"
  private let model = "sk-fixture-private-model"

  private var active: JSONValue {
    ["id": .string(id.uuidString), "display_name": "My workspace", "is_deleted": false]
  }

  private var inventory: JSONValue {
    [
      ["id": .string(other.uuidString), "display_name": "Removed", "is_deleted": true],
      active,
    ]
  }

  private func connection(_ wire: CloudWire) -> LangSmithConnection {
    LangSmithConnection(
      prompt: { [control, model, id] step, _ in
        switch step {
        case .discover: return .init(value: control)
        case .select(let choices):
          #expect(choices.map(\.id) == [id])
          #expect(choices.first?.label.contains("My workspace") == true)
          return .init(value: model, selection: id)
        }
      }, transport: { try await wire.respond($0) })
  }

  @Test func secureChooserRequiresAnExplicitInRangeSelectionAndTheDefaultButton() {
    let menu = LangSmithConnection.Step.select([
      .init(id: id, label: "First"), .init(id: other, label: "Second"),
    ])
    for index in [0, 3] {
      let flags = CFUserNotificationPopUpSelection(index)
      #expect(LangSmithConnection.choice(menu, response: flags, entered: model) == nil)
    }
    let second = CFUserNotificationPopUpSelection(2)
    let choice = LangSmithConnection.choice(menu, response: second, entered: " " + model)
    #expect(choice?.selection == other && choice?.value == model)
    for button: CFOptionFlags in [1, 2, 3] {
      #expect(LangSmithConnection.choice(menu, response: second | button, entered: model) == nil)
    }
  }

  @Test func closingTheAccountDuringSelectionFencesTheDeploymentRead() async throws {
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let wire = CloudWire([(200, inventory)])
    var options = connection(wire)
    options.prompt = { [control, model, id] step, gate in
      switch step {
      case .discover: return .init(value: control)
      case .select:
        gate.close()
        return .init(value: model, selection: id)
      }
    }
    let service = DeploymentService(
      database: db, secrets: MemorySecretStore(), gate: ScopeGate(), account: "one", connection: options,
      approve: { _ in
        Issue.record("Unexpected approval"); return false
      })
    let error = await #expect(throws: WorkspaceError.self) { try await service.connect(.init()) }
    #expect(error?.code == .signedOut)
    #expect(await wire.requests.count == 1)
    #expect(try db.deploymentWorkspaces().isEmpty)
  }

  @Test func choosesAnActiveWorkspaceAndReadsOnlyItsInventoryBeforeStoring() async throws {
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let secrets = MemorySecretStore()
    let server: JSONValue = ["resources": [["tenant_id": .string(id.uuidString)]]]
    let wire = CloudWire([(200, inventory), (200, server), (200, inventory), (200, ["resources": []])])
    let connection = connection(wire)
    let service = DeploymentService(
      database: db, secrets: secrets, gate: ScopeGate(), account: "one", connection: connection,
      approve: { [id] reason in
        #expect(
          reason.contains("account one") && reason.contains(id.uuidString)
            && !reason.contains("fixture-private"))
        return true
      })
    let connected = try await service.connect(.init())
    #expect(connected.workspaceID == id)
    #expect(try JSONValue(encoding: connected) == ["workspaceID": .string(id.uuidString)])
    #expect(try await service.list().workspaceIDs == [id])
    let version = try #require(try db.deploymentCredentials(workspaceID: id))
    let api = try #require(SecretRef(rawValue: "secret:deploy/one/\(version)/control"))
    let openAI = try #require(SecretRef(rawValue: "secret:deploy/one/\(version)/model"))
    #expect(try await secrets.read(api) == control)
    #expect(try await secrets.read(openAI) == model)
    await service.shutdown()

    let reopened = DeploymentService(
      database: db, secrets: secrets, gate: ScopeGate(), account: "one", connection: connection,
      approve: { _ in true })
    #expect(try await reopened.verify(connected) == connected)
    #expect(try await reopened.disconnect(connected) == connected)
    #expect(try await reopened.list().workspaceIDs == [])
    #expect(try await secrets.read(api) == nil)
    #expect(try await secrets.read(openAI) == nil)
    let missing = await #expect(throws: WorkspaceError.self) { try await reopened.verify(connected) }
    #expect(missing?.code == .notFound)
    let requests = await wire.requests
    try #require(requests.count == 4)
    for (index, request) in requests.enumerated() {
      let discovery = index.isMultiple(of: 2)
      let url =
        discovery
        ? "https://api.smith.langchain.com/api/v1/workspaces"
        : "https://api.host.langchain.com/v2/deployments?limit=1"
      #expect(request.url?.absoluteString == url)
      #expect(request.httpMethod == "GET" && request.httpBody == nil)
      #expect(request.value(forHTTPHeaderField: "X-Api-Key") == control)
      #expect(
        request.value(forHTTPHeaderField: "X-Tenant-Id") == (discovery ? nil : id.uuidString.lowercased()))
      #expect(request.allHTTPHeaderFields?.values.contains(model) == false)
    }
  }

  @Test func verificationExcludesRemovalAndRotationWhileKeychainMigratesARead() async throws {
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let secrets = ProfileSecrets()
    let wire = CloudWire([(200, inventory), (200, ["resources": []])])
    let service = DeploymentService(
      database: db, secrets: secrets, gate: ScopeGate(), account: "one", connection: connection(wire),
      approve: { _ in true })
    let params = DeploymentConfigure.Params(workspaceID: id, apiKey: control, modelKey: model)
    let saved = try await service.configure(params)
    await secrets.duringNextRead {
      let removal = await #expect(throws: WorkspaceError.self) { try await service.disconnect(saved) }
      #expect(removal?.code == .workRunning)
      let rotation = await #expect(throws: WorkspaceError.self) { try await service.configure(params) }
      #expect(rotation?.code == .workRunning)
    }
    #expect(try await service.verify(saved) == saved)
    #expect(try await service.disconnect(saved) == saved)
    #expect(await secrets.isEmpty)
  }

  @Test func disconnectRetainsTheVersionForRetryWhenALegacyKeyCannotBeDeleted() async throws {
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let secrets = ProfileSecrets()
    let service = DeploymentService(
      database: db, secrets: secrets, gate: ScopeGate(), account: "one", approve: { _ in true })
    let saved = try await service.configure(.init(workspaceID: id, apiKey: control, modelKey: model))
    let version = try #require(try db.deploymentCredentials(workspaceID: id))
    let api = try #require(SecretRef(rawValue: "secret:deploy/one/\(version)/control"))
    let openAI = try #require(SecretRef(rawValue: "secret:deploy/one/\(version)/model"))
    await secrets.lockLegacyCopy(openAI)
    let failure = await #expect(throws: WorkspaceError.self) { try await service.disconnect(saved) }
    #expect(failure?.code == .internalError)
    #expect(failure?.message.contains("fixture-private") == false)
    #expect(try db.deploymentCredentials(workspaceID: id) == version)
    #expect(await secrets.read(api) == nil)
    #expect(await secrets.read(openAI) == model)
    await secrets.lockLegacyCopy(nil)
    #expect(try await service.disconnect(saved) == saved)
    #expect(await secrets.isEmpty)
    #expect(try db.deploymentCredentials(workspaceID: id) == nil)
  }

  @Test func failedChecksNeverReplaceTheOriginalProfileOrReflectProviderData() async throws {
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let api = MemorySecretStore()
    let original = UUID()
    try db.setDeploymentCredentials(workspaceID: id, version: original)
    let cases: [[(Int, JSONValue)]] = [
      [(401, .string(control))], [(302, .string(model))], [(200, [active, active])],
      [(200, [["id": .string(id.uuidString)]])], [(200, [])],
      [(200, inventory), (403, .string(model))],
      [(200, inventory), (200, ["resources": [["tenant_id": .string(other.uuidString)]]])],
      [(200, inventory), (200, ["resources": [["name": .string(control)]]])],
      [(200, inventory), (200, [:])], [],
    ]
    for responses in cases {
      let wire = CloudWire(responses)
      let service = DeploymentService(
        database: db, secrets: api, gate: ScopeGate(), account: "one", connection: connection(wire),
        approve: { _ in
          Issue.record("Unexpected approval"); return true
        })
      let error = await #expect(throws: WorkspaceError.self) {
        try await service.connect(.init(workspaceID: id))
      }
      #expect(error?.message.contains("fixture-private") == false)
      #expect(error?.details == nil)
      #expect(try db.deploymentCredentials(workspaceID: id) == original)
    }
  }

  @Test func deletedWorkspacesAndUnselectedIdentitiesCannotBeConnected() async throws {
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let wire = CloudWire([(200, inventory), (200, inventory)])
    var options = connection(wire)
    options.prompt = { [control, model, other] step, _ in
      switch step {
      case .discover: return .init(value: control)
      case .select: return .init(value: model, selection: other)
      }
    }
    let service = DeploymentService(
      database: db, secrets: MemorySecretStore(), gate: ScopeGate(), account: "one", connection: options,
      approve: { _ in
        Issue.record("Unexpected approval"); return false
      })
    let missing = await #expect(throws: WorkspaceError.self) {
      try await service.connect(.init(workspaceID: other))
    }
    #expect(missing?.code == .notFound)
    let mismatch = await #expect(throws: WorkspaceError.self) { try await service.connect(.init()) }
    #expect(mismatch?.code == .credentialRejected)
    #expect(await wire.requests.count == 2)
    #expect(try db.deploymentWorkspaces().isEmpty)
  }

  @Test func cancellationOrAnOpenAIKeyInTheFirstPromptSendsNothing() async throws {
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    for answer: LangSmithConnection.Entry? in [nil, .init(value: model), .init(value: "bad\nheader")] {
      let wire = CloudWire([])
      var options = connection(wire)
      options.prompt = { _, _ in answer }
      let service = DeploymentService(
        database: db, secrets: MemorySecretStore(), gate: ScopeGate(), account: "one", connection: options,
        approve: { _ in
          Issue.record("Unexpected approval"); return false
        })
      await #expect(throws: WorkspaceError.self) { try await service.connect(.init()) }
      #expect(await wire.requests.isEmpty)
      #expect(try db.deploymentWorkspaces().isEmpty)
    }
    #expect(!String(reflecting: LangSmithConnection.Entry(value: model)).contains(model))
  }

  @Test func canceledOwnerApprovalOrLateSignOutCannotSaveOrRemoveKeys() async throws {
    let db = try WorkspaceDatabase.temporary()
    defer { try? db.close() }
    let secrets = MemorySecretStore()
    let wire = CloudWire([
      (200, inventory), (200, ["resources": []]), (200, inventory), (200, ["resources": []]),
    ])
    let refused = DeploymentService(
      database: db, secrets: secrets, gate: ScopeGate(), account: "one", connection: connection(wire),
      approve: { _ in false })
    let existing = try await refused.configure(.init(workspaceID: id, apiKey: control, modelKey: model))
    let original = try #require(try db.deploymentCredentials(workspaceID: id))
    await #expect(throws: WorkspaceError.self) { try await refused.connect(.init()) }
    await #expect(throws: WorkspaceError.self) { try await refused.disconnect(existing) }
    let gate = ScopeGate()
    let closing = DeploymentService(
      database: db, secrets: secrets, gate: gate, account: "one", connection: connection(wire),
      approve: { _ in
        gate.close(); return true
      })
    let stopped = await #expect(throws: WorkspaceError.self) { try await closing.connect(.init()) }
    #expect(stopped?.code == .signedOut)
    #expect(try db.deploymentCredentials(workspaceID: id) == original)
    #expect(try await secrets.read(SecretRef(rawValue: "secret:deploy/one/\(original)/control")!) == control)
  }
}

/// A Keychain read may copy a legacy item to the current store after a prompt.
private actor ProfileSecrets: SecretStore {
  private var values: [SecretRef: String] = [:]
  private var locked: SecretRef?
  private var onRead: (@Sendable () async -> Void)?

  var isEmpty: Bool { values.isEmpty }
  func duringNextRead(_ action: @escaping @Sendable () async -> Void) { onRead = action }
  func lockLegacyCopy(_ ref: SecretRef?) { locked = ref }
  func put(_ ref: SecretRef, value: String) { values[ref] = value }
  func read(_ ref: SecretRef) async -> String? {
    let value = values[ref]
    if let action = onRead {
      onRead = nil
      await action()
      values[ref] = value
    }
    return value
  }
  func remove(_ ref: SecretRef) -> Bool { values.removeValue(forKey: ref) != nil }
  func removeAllCopies(_ ref: SecretRef) async throws {
    if ref == locked { throw WorkspaceError(.internalError, "fixture-private-keychain") }
    _ = remove(ref)
  }
}
