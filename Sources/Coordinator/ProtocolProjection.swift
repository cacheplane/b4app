import B4Adapter
import CryptoKit
import Foundation
import WorkspacePlatform
import WorkspaceProtocol
import WorkspaceStorage

/// Enrollment lasts for this account scope. A later scope must reauthorize the profile before
/// using its durable projection. Import and adapter events cannot enroll profiles.
struct StagedProtocolProfile: Sendable {
  let profile: Connection
  let admission: ProtocolProjectionAdmission
}

struct StagedProtocolProjection: Sendable {
  let precondition: ProtocolProjectionPrecondition
  let session: ObjectIdentifier
  let admission: ProtocolProjectionAdmission
}

extension SessionService {
  /// Enroll a newly verified owner-local profile in this account scope.
  /// Existing rows (including archive rows with private auth) cannot acquire local provenance here.
  @discardableResult
  func insertStagedProtocolProfile(
    _ configured: Connection, under verified: ProtocolProjectionAdmission? = nil
  ) async throws -> Connection {
    let admission = try verified ?? captureProjectionAdmission()
    var profile = configured
    profile.ownerDeviceId = nil
    profile.target = try validatedProtocolTarget(profile)
    guard try db.connection(id: profile.id) == nil else { throw Self.projectionAdmissionFailure }
    // Use a fresh creation identity for this enrollment. A failed keychain write must leave
    // no database row, and an existing or imported row must never gain provenance.
    profile.createdAt = Timestamp.now()
    profile.updatedAt = profile.createdAt
    let seal = try enrollmentReference(profile)
    let settings = verified == nil ? nil : try enrollmentReference(profile, settingsOnly: true)
    try admission.requireAccount()
    do {
      try await context.secretStore.putHere(seal, value: "protocol-enrolled-v1")
      if let settings {
        try await context.secretStore.putHere(settings, value: seal.rawValue)
      }
    } catch { throw Self.projectionAdmissionFailure }
    try admission.requireAccount()
    guard !closing else { throw Self.projectionAdmissionFailure }
    let inserted = try db.insertProtocolProjectionProfile(profile, admission: admission)
    stagedProtocolProfiles[Data(inserted.id.utf8)] = StagedProtocolProfile(
      profile: inserted, admission: admission)
    return inserted
  }

  /// An imported row cannot authorize itself. This device-local marker is outside the workspace
  /// archive and includes the original active account, device, credential references and endpoint.
  /// Only the settings marker survives a fresh login on this device. It can identify a profile
  /// for editing but cannot authorize recovery or execution with the old endpoint credential.
  func enrollmentReference(_ profile: Connection, settingsOnly: Bool = false) throws -> SecretRef {
    guard let account = context.currentProtocolAccount?(), account.active else {
      throw Self.projectionAdmissionFailure
    }
    let binding: [String?] = [
      account.id, account.database, account.hubURL, account.hubUserId, account.deviceId,
      settingsOnly ? nil : account.tokenRef,
      profile.id, profile.createdAt, String(profile.profileRevision), profile.target, profile.nativeScope,
      profile.peerProfile?.rawValue, profile.agentId, profile.authMode?.rawValue,
      profile.authHeaderName, profile.authReference, profile.b4Mode?.rawValue, profile.localServerId,
    ]
    let digest = SHA256.hash(data: try JSONEncoder().encode(binding))
    let prefix = settingsOnly ? "secret:protocol-settings." : "secret:protocol-enrollment."
    guard let ref = SecretRef(rawValue: prefix + Data(digest).base64EncodedString())
    else { throw Self.projectionAdmissionFailure }
    return ref
  }

  func recoveryProfile(connectionId: String, threadId: String?) async throws -> StagedProtocolProfile {
    guard !closing else { throw Self.projectionAdmissionFailure }
    let key = Data(connectionId.utf8)
    if let existing = stagedProtocolProfiles[key] { return existing }
    let admission = try captureProjectionAdmission()
    guard let profile = try db.connection(id: connectionId),
      try validatedProtocolTarget(profile).utf8.elementsEqual(profile.target.utf8)
    else { throw Self.projectionAdmissionFailure }
    func checkEnrollment() throws {
      if let threadId {
        _ = try db.protocolRecoveryFence(profile: profile, threadId: threadId, admission: admission)
      } else {
        // Before the first thread, creation checks the exact owner in its own transaction.
        try db.checkProtocolSettings(admission)
      }
    }
    try checkEnrollment()
    let seal = try enrollmentReference(profile)
    guard try await context.secretStore.readHere(seal) == "protocol-enrolled-v1", !closing else {
      throw Self.projectionAdmissionFailure
    }
    try checkEnrollment()
    let restored = StagedProtocolProfile(profile: profile, admission: admission)
    stagedProtocolProfiles[key] = restored
    return restored
  }

  func prepareStagedProtocolProjection(
    connectionId: String, threadId: String, epoch: ProtocolProjectionEpoch,
    coverage: ProtocolProjectionCoverage
  ) throws -> StagedProtocolProjection {
    guard !closing, let staged = stagedProtocolProfiles[Data(connectionId.utf8)] else {
      throw Self.projectionAdmissionFailure
    }
    let precondition = try db.prepareProtocolProjection(
      profile: staged.profile, threadId: threadId, epoch: epoch, coverage: coverage,
      admission: staged.admission)
    return StagedProtocolProjection(
      precondition: precondition, session: ObjectIdentifier(self), admission: staged.admission)
  }

  /// Takes already correlated projection images. The caller keeps the original cursor on any
  /// refusal. The runtime adapter factory and generic event ingestion remain gated.
  func applyStagedProtocolProjection(
    _ prepared: StagedProtocolProjection, position: ProtocolProjectionPosition,
    segments: [ProtocolProjectionSegment]
  ) async throws -> ProtocolProjectionCommit {
    guard !closing, prepared.session == ObjectIdentifier(self) else { throw Self.projectionAdmissionFailure }
    let state = prepared.precondition
    let commit = try db.applyProtocolProjection(
      ProtocolProjectionBatch(precondition: state, position: position, segments: segments),
      admission: prepared.admission)
    if !commit.changedItemIds.isEmpty {
      // The database commit has returned. A viewer reads the persisted presentation through its
      // normal refresh path. A concurrent account switch or deletion suppresses the notification.
      do {
        try await context.eventLog.publishProtocolProjection(
          database: db, state: state, admission: prepared.admission)
      } catch {
        logger.warning("Could not notify viewers of a committed protocol projection")
      }
    }
    return commit
  }

  func captureProjectionAdmission() throws -> ProtocolProjectionAdmission {
    guard !closing, let current = context.currentProtocolAccount, let account = current(),
      account.active, !account.id.isEmpty, !account.deviceId.isEmpty,
      account.database.utf8.elementsEqual(db.endpoint.database.utf8)
    else { throw Self.projectionAdmissionFailure }
    let requireAccount: @Sendable () throws -> Void = {
      guard let now = current(), now.active,
        Self.projectionAccountIdentity(now) == Self.projectionAccountIdentity(account)
      else { throw Self.projectionAdmissionFailure }
    }

    do {
      let link = try db.hubLink()
      let membership: ProtocolNativeMembership?
      if let link {
        let native = try ProtocolNativeMembership(
          canonicalHubBase: link.url, deviceID: link.deviceId, linkJoinedAt: link.joinedAt)
        let accountBase = try HubURL.canonical(account.hubURL)
        guard link.deviceId.utf8.elementsEqual(account.deviceId.utf8),
          account.tokenRef?.utf8.elementsEqual(link.tokenRef.utf8) == true,
          native.canonicalHubBase.utf8.elementsEqual(accountBase.utf8)
        else { throw Self.projectionAdmissionFailure }
        membership = native
      } else {
        guard account.deviceId == "local", db.deviceId == "local" else {
          throw Self.projectionAdmissionFailure
        }
        membership = nil
      }
      let snapshot = try db.captureProtocolVerification(accountID: account.id, expectedMembership: membership)
      if let link {
        guard snapshot.wasObservedWithCredential(link.tokenRef),
          snapshot.observation?.binding.hubUserID.utf8.elementsEqual(account.hubUserId.utf8) == true
        else { throw Self.projectionAdmissionFailure }
      }
      try requireAccount()
      return ProtocolProjectionAdmission(
        snapshot: snapshot, tokenRef: link?.tokenRef, requireAccount: requireAccount)
    } catch {
      throw Self.projectionAdmissionFailure
    }
  }

  private static func projectionAccountIdentity(_ account: AccountRow) -> [Data?] {
    [account.id, account.database, account.deviceId, account.hubURL, account.hubUserId, account.tokenRef]
      .map { $0.map { Data($0.utf8) } }
  }

  func validatedProtocolTarget(_ profile: Connection) throws -> String {
    guard profile.kind == .agentProtocol, profile.enabled, profile.profileRevision >= 0,
      let peer = profile.peerProfile, let agent = profile.agentId, !agent.isEmpty,
      let scope = profile.nativeScope,
      !profile.id.isEmpty, !profile.id.utf8.contains(0), !agent.utf8.contains(0)
    else { throw Self.projectionAdmissionFailure }
    let reference = profile.authReference.flatMap(SecretRef.init(rawValue:))
    let referenceValid =
      reference.map {
        !$0.rawValue.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      } ?? false
    do {
      switch (profile.authMode, profile.authHeaderName, profile.authReference) {
      case (.some(.none), nil, nil):
        break
      case (.some(.bearer), nil, .some) where referenceValid:
        break
      case (.some(.header), .some(let name), .some) where referenceValid:
        try AgentProtocolClient.validateHeaderName(name)
      default:
        throw Self.projectionAdmissionFailure
      }
      let base = try AgentProtocolClient.normalize(profile.target).absoluteString
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.withoutEscapingSlashes]
      let encoded = try encoder.encode(["agent-protocol-v1", peer.rawValue, base])
      guard encoded.elementsEqual(scope.utf8) else { throw Self.projectionAdmissionFailure }
      return base
    } catch {
      throw Self.projectionAdmissionFailure
    }
  }

  private static let projectionAdmissionFailure = WorkspaceError(
    .unsupportedCapability, "The Agent Protocol profile is not admitted in this account scope.")
}
