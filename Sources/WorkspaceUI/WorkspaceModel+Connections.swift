import Foundation
import WorkspaceClient
import WorkspaceProtocol

/// A connection check that has said which try it is on ("try 2 of 3").
public struct ConnectionCheck: Sendable, Equatable {
  public var attempt: Int
  public var attempts: Int

  public init(attempt: Int, attempts: Int) {
    self.attempt = attempt
    self.attempts = attempts
  }
}

/// Usage, checks, and adding or editing connections (settings connections design).
extension WorkspaceModel {
  /// Every connection's usage from the coordinator. The phone's mirror has none: usage stays on the
  /// Mac, so a refused or failed read leaves the dictionary as it was.
  public func refreshUsage() async {
    guard let client, let result = try? await client.request(UsageRead.self, EmptyParams()) else { return }
    usage = Dictionary(result.usage.map { ($0.connectionId, $0) }, uniquingKeysWith: { _, new in new })
  }

  /// The caller exchanges the secure field for a reference before a catalog or settings request.
  /// Only the reference survives long enough to select an agent.
  func discoverProtocolAgents(
    _ config: ConnectionCatalog.Params, key: String
  ) async -> (ConnectionCatalog.Params, [ConnectionCatalog.Entry])? {
    guard !relaysThroughHub else { return nil }
    let generation = accountGeneration
    var bound = config
    if config.authMode != .none {
      guard !key.isEmpty, let ref = await storeKey(key, label: "Agent Protocol", temporary: true)
      else { return nil }
      guard generation == accountGeneration else { return nil }
      bound.authReference = ref
    } else if !key.isEmpty || config.authReference != nil {
      return nil
    }
    let agents = await perform {
      let options = RequestOptions(timeout: .seconds(60))
      return try await $0.request(ConnectionCatalog.self, bound, options: options).agents
    }
    guard generation == accountGeneration else { return nil }
    guard let agents, !agents.isEmpty else {
      if let ref = bound.authReference { await takeBackKey(ref) }
      if agents != nil { lastError = "This server has no compatible chat agents." }
      return nil
    }
    return (bound, agents)
  }

  func saveProtocolSelection(
    _ config: ConnectionCatalog.Params, agentId: String, label: String?
  ) async -> Bool {
    guard !relaysThroughHub else { return false }
    let generation = accountGeneration
    let connection = await perform {
      try await $0.request(
        ConnectionAdd.self, config.add(agentId: agentId, label: label),
        options: Self.mutation(timeout: .seconds(60))
      ).connection
    }
    guard generation == accountGeneration else { return false }
    guard let connection else {
      if let ref = config.authReference { await takeBackKey(ref) }
      return false
    }
    merge(connection)
    return true
  }

  func editProtocolSettings(
    _ connection: Connection, label: String?, auth: ConnectionAuthMode?, header: String?, key: String
  ) async -> Bool {
    guard !relaysThroughHub, connection.kind == .agentProtocol else { return false }
    let generation = accountGeneration
    var reference: String?
    if let auth, auth != .none {
      guard !key.isEmpty else { return false }
      reference = await storeKey(key, label: connection.label, temporary: true)
      guard reference != nil else { return false }
    }
    guard generation == accountGeneration else { return false }
    let params = ConnectionUpdate.Params(
      connectionId: connection.id, label: label, authReference: reference, authMode: auth,
      authHeaderName: header)
    let edited = await perform {
      let options = Self.mutation(timeout: .seconds(60))
      return try await $0.request(ConnectionUpdate.self, params, options: options).connection
    }
    guard generation == accountGeneration else { return false }
    guard let edited else {
      if let reference { await takeBackKey(reference) }
      return false
    }
    merge(edited)
    return true
  }

  func removeConnection(_ connection: Connection) async {
    guard connection.canRemoveIndividually, WorkspaceDevice.managesWorkspace else { return }
    let params = ConnectionRemove.Params(
      connectionId: connection.id, profileRevision: connection.profileRevision)
    if let removed = await perform({
      try await $0.request(ConnectionRemove.self, params, options: Self.mutation()).connection
    }) {
      merge(removed)
    }
  }

  /// Rename a connection and, for B4, replace or remove its key. Returns whether the change was made.
  @discardableResult
  public func updateConnection(id: String, label: String?, apiKey: String?, clearKey: Bool) async -> Bool {
    var reference: String?
    if let apiKey, !apiKey.isEmpty {
      let name = connections.first { $0.id == id }?.label ?? "B4 endpoint"
      reference = await storeKey(apiKey, label: name)
      guard reference != nil else { return false }
    }
    let updated = await perform {
      try await $0.request(
        ConnectionUpdate.self,
        ConnectionUpdate.Params(
          connectionId: id, label: label, authReference: reference, clearAuth: clearKey ? true : nil),
        options: Self.mutation(timeout: .seconds(60))
      ).connection
    }
    guard let updated else {
      if let reference { await takeBackKey(reference) }
      return false
    }
    merge(updated)
    return true
  }

  /// A check nobody waits for (the Connections page opening): the coordinator answers at once and
  /// reports through events, and the model is never marked busy, so sending and approvals stay free.
  /// A connection checked in the last two minutes is left alone. Returns whether a check was asked for.
  @discardableResult
  public func checkInBackground(id: String) async -> Bool {
    guard let client else { return false }
    if let last = lastChecked[id], Date().timeIntervalSince(last) < 120 { return false }
    lastChecked[id] = Date()
    _ = try? await client.request(
      ConnectionInspect.self, ConnectionInspect.Params(connectionId: id, background: true),
      options: Self.mutation())
    return true
  }

  /// Check a connection again; progress arrives as `checks`, the result as the connection's status.
  public func checkConnection(id: String) async {
    await inspectConnection(id: id)
    await refreshUsage()
  }

  /// Delete a key stored for an add or edit that then failed, so no Keychain item is left with no
  /// connection. Quiet: the failure the person sees is the add's or the edit's.
  func takeBackKey(_ reference: String) async {
    _ = try? await client?.request(
      CredentialRemove.self, CredentialRemove.Params(reference: reference), options: Self.mutation())
  }

  private func storeKey(_ value: String, label: String, temporary: Bool? = nil) async -> String? {
    await perform {
      try await $0.request(
        CredentialAdd.self, CredentialAdd.Params(label: label, value: value, temporary: temporary),
        options: Self.mutation()
      ).reference
    }
  }

  func noteCheck(_ event: AdapterEvent) {
    // One thread's process that exited (Claude) ends no check of its connection.
    guard event.nativeIds["threadId"] == nil else { return }
    if let attempt = event.payload["attempt"]?.numberValue,
      let attempts = event.payload["attempts"]?.numberValue
    {
      checks[event.connectionId] = ConnectionCheck(attempt: Int(attempt), attempts: Int(attempts))
    } else {
      checks[event.connectionId] = nil
    }
  }

  func applyUsage(_ event: AdapterEvent) {
    if let connection = connections.first(where: { $0.id == event.connectionId }),
      ConnectionSummary.usesCodexAPI(connection)
    {
      usage[event.connectionId] = nil
      return
    }
    // The phone's mirror sends the whole usage (plan reading and token totals) as the Mac wrote it.
    if let usage = try? event.payload["usage"]?.decode(ConnectionUsage.self) {
      self.usage[event.connectionId] = usage
      return
    }
    guard let reading = try? event.payload["reading"]?.decode(UsageReading.self) else { return }
    var entry = usage[event.connectionId] ?? ConnectionUsage(connectionId: event.connectionId)
    entry.reading = reading
    usage[event.connectionId] = entry
  }
}
