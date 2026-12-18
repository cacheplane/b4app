import B4Adapter
import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

extension SessionService {
  func addProtocolConnection(
    _ params: ConnectionAdd.Params, transport: @escaping CatalogTransport = { $0 }
  ) async throws -> ConnectionAdd.Result {
    guard params.kind == .agentProtocol, params.route == nil, params.executablePath == nil,
      let agent = params.agentId, !agent.isEmpty, let peer = params.peerProfile, let mode = params.authMode
    else { throw Self.settingsRefusal }
    let admission = try captureProjectionAdmission()
    let config = ConnectionCatalog.Params(
      url: params.url, serverId: params.serverId, peerProfile: peer, authMode: mode,
      authHeaderName: params.authHeaderName, authReference: params.authReference)
    let catalog = try await readCatalog(config, selected: agent, admission: admission, transport: transport)
    let ref = try reserveCredential(params.authReference)
    defer { if let ref { releaseCredential(ref) } }
    let target = catalog.target.absoluteString
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    let scope = try encoder.encode(["agent-protocol-v1", peer.rawValue, target])
    let local = ["127.0.0.1", "localhost", "::1", "[::1]"].contains(catalog.target.host ?? "")
    let b4: B4Mode = params.serverId != nil ? .managedLocal : (local ? .attachedLocal : .remote)
    let name = params.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var profile = Connection(
      id: UUID().uuidString.lowercased(), kind: .agentProtocol, label: name.isEmpty ? agent : name,
      target: target, b4Mode: peer == .b4 ? b4 : nil, localServerId: params.serverId,
      authReference: params.authReference, nativeScope: String(decoding: scope, as: UTF8.self),
      peerProfile: peer, agentId: agent, authMode: mode, authHeaderName: params.authHeaderName,
      authStatus: mode == .none ? .notRequired : .authenticated)
    if let id = params.serverId {
      profile.environmentId = try await context.environments.environmentId(forConnection: profile)
      guard profile.environmentId != nil, let servers = context.servers,
        try AgentProtocolClient.normalize(await servers.catalogTarget(id: id)) == catalog.target
      else { throw Self.settingsRefusal }
    }
    try db.checkProtocolSettings(admission)
    let inserted = try await insertStagedProtocolProfile(profile, under: admission)
    if let ref {
      protocolCredentials.removeValue(forKey: ref)
      temporaryCredentials.remove(ref)
    }
    return try await publishSettings(inserted)
  }

  /// A caller can rename the profile or replace the entire auth bundle. Changing the endpoint,
  /// kind, header destination or agent by reusing a stored key is deliberately impossible.
  func editProtocolConnection(
    _ old: Connection, _ params: ConnectionUpdate.Params, transport: @escaping CatalogTransport = { $0 }
  ) async throws -> ConnectionAdd.Result {
    let admission = try captureProjectionAdmission()
    guard old.id == params.connectionId, old.enabled, let peer = old.peerProfile, let agent = old.agentId,
      params.clearAuth != true, let current = try db.connection(id: old.id), current == old,
      try validatedProtocolTarget(current).utf8.elementsEqual(current.target.utf8)
    else { throw Self.settingsRefusal }
    let settings = try enrollmentReference(current, settingsOnly: true)
    guard let prior = try await context.secretStore.readHere(settings),
      prior.hasPrefix("secret:protocol-enrollment."), let previous = SecretRef(rawValue: prior),
      try await context.secretStore.readHere(previous) == "protocol-enrolled-v1", !closing
    else { throw Self.settingsRefusal }
    try db.checkProtocolSettings(admission)
    var next = current
    if let label = params.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
      next.label = label
    }
    let rotate = params.authMode != nil
    if let mode = params.authMode {
      guard current.b4Mode != .managedLocal || current.localServerId != nil else {
        throw Self.settingsRefusal
      }
      let config = ConnectionCatalog.Params(
        url: current.localServerId == nil ? current.target : nil, serverId: current.localServerId,
        peerProfile: peer, authMode: mode, authHeaderName: params.authHeaderName,
        authReference: params.authReference)
      _ = try await readCatalog(
        config, selected: agent, admission: admission, transport: transport, expectedTarget: current.target)
      next.authMode = mode
      next.authHeaderName = params.authHeaderName
      next.authReference = params.authReference
      next.authStatus = mode == .none ? .notRequired : .authenticated
      next.status = .unconfigured
      next.capabilities = .unverified
      next.profileRevision += 1
    } else if params.authReference != nil || params.authHeaderName != nil {
      throw Self.settingsRefusal
    }
    let ref = try reserveCredential(params.authReference)
    defer { if let ref { releaseCredential(ref) } }
    next.updatedAt = Timestamp.now()
    if rotate {
      let seal = try enrollmentReference(next)
      let replacement = try enrollmentReference(next, settingsOnly: true)
      try await context.secretStore.putHere(seal, value: "protocol-enrolled-v1")
      try await context.secretStore.putHere(replacement, value: seal.rawValue)
    }
    guard !closing, !Task.isCancelled else { throw Self.settingsRefusal }
    let changes = try db.changeProtocolSettings(
      from: current, to: next, rotate: rotate, admission: admission)
    if let ref {
      protocolCredentials.removeValue(forKey: ref)
      temporaryCredentials.remove(ref)
    }
    if rotate {
      stagedProtocolProfiles[Data(current.id.utf8)] = nil
      for id in changes.threads {
        let key = Data(id.utf8)
        closeProtocolConversation(key)
      }
      await evictAdapter(connectionId: current.id)
      for request in changes.expired {
        await publishVisibleEvent(
          AdapterEvent(
            kind: .runtimeRequestExpired, connectionId: current.id, threadId: request.threadId,
            turnId: request.turnId, nativeIds: ["requestId": request.nativeRequestId],
            adapterGeneration: request.adapterGeneration,
            payload: ["runtimeRequest": try JSONValue(encoding: request), "reason": "credential_changed"]))
      }
    }
    let result = try await publishSettings(next)
    if rotate {
      do {
        if let oldKey = current.authReference {
          _ = try await credentialRemove(.init(reference: oldKey))
        }
        _ = try await context.secretStore.remove(previous)
        _ = try await context.secretStore.remove(settings)
      } catch {
        await context.diagnostics.recordError(
          scope: "credential_cleanup", code: "internal",
          message: "Settings saved. An unused Keychain entry could not be deleted.")
      }
    }
    return result
  }

  /// If the picker timed out while discovery still held a key, honor its cleanup request
  /// after the last read. A save that committed in the meantime already consumed the reference.
  func releaseCredential(_ ref: SecretRef) {
    protocolCredentialsInUse.remove(ref)
    guard pendingCredentialRemovals.remove(ref) != nil,
      protocolCredentials.removeValue(forKey: ref) != nil
    else { return }
    Task { _ = try? await credentialRemove(.init(reference: ref.rawValue)) }
  }

  private func reserveCredential(_ raw: String?) throws -> SecretRef? {
    guard let raw else { return nil }
    guard let ref = SecretRef(rawValue: raw), protocolCredentials[ref]?.isEmpty == false,
      protocolCredentialsInUse.insert(ref).inserted
    else { throw Self.settingsRefusal }
    return ref
  }

  private func publishSettings(_ profile: Connection) async throws -> ConnectionAdd.Result {
    await context.eventLog.publish(
      try AdapterEvent.connectionChanged(
        connectionId: profile.id, status: profile.status, authStatus: profile.authStatus,
        transport: .disconnected
      ).carrying(profile))
    let inspection = ConnectionInspection(
      status: profile.status, authStatus: profile.authStatus,
      message: context.protocolTransport != nil && profile.peerProfile == .b4
        ? "Catalog verified. Ready for local conversations."
        : "Catalog verified. Runtime execution is disabled.")
    return ConnectionAdd.Result(connection: profile, inspection: inspection)
  }
}
