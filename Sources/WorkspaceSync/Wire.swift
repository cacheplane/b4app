import Foundation
import WorkspaceProtocol

/// A change as uploaded: the shape of `Change` in `Hub/API.md`. The wire carries no device id; the hub
/// attributes every change to the authenticated device.
///
/// `value` keeps JSON `null` and an absent key apart: an `update` that clears a column carries
/// `value: .null` (present), while a `delete` carries `nil` (absent). The hub treats both as "set the
/// column to NULL" for an update, and the Mac's trigger records a cleared column as JSON null, so a
/// plain `Optional` decode (which folds `null` into `nil`) would lose information. The decoder below
/// decodes a present `null` as `.null`; the encoder omits `nil` and writes `.null` as `null`.
public struct SyncChange: Codable, Sendable, Equatable {
  public var deviceSeq: Int
  public var wall: Int
  public var table: String
  public var rowId: String
  public var op: String
  public var column: String?
  public var value: JSONValue?
  /// The hybrid logical clock the device stamped on the change. Omitted from the wire when `nil`, in
  /// which case the hub stamps `wall` with counter `0000` and the pushing device's id.
  public var hlc: String?

  public init(
    deviceSeq: Int, wall: Int, table: String, rowId: String, op: String, column: String? = nil,
    value: JSONValue? = nil, hlc: String? = nil
  ) {
    self.deviceSeq = deviceSeq
    self.wall = wall
    self.table = table
    self.rowId = rowId
    self.op = op
    self.column = column
    self.value = value
    self.hlc = hlc
  }

  private enum CodingKeys: String, CodingKey {
    case deviceSeq, wall, table, rowId, op, column, value, hlc
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    deviceSeq = try container.decode(Int.self, forKey: .deviceSeq)
    wall = try container.decode(Int.self, forKey: .wall)
    table = try container.decode(String.self, forKey: .table)
    rowId = try container.decode(String.self, forKey: .rowId)
    op = try container.decode(String.self, forKey: .op)
    column = try container.decodeIfPresent(String.self, forKey: .column)
    value = try container.decodePresentValue(forKey: .value)
    hlc = try container.decodeIfPresent(String.self, forKey: .hlc)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(deviceSeq, forKey: .deviceSeq)
    try container.encode(wall, forKey: .wall)
    try container.encode(table, forKey: .table)
    try container.encode(rowId, forKey: .rowId)
    try container.encode(op, forKey: .op)
    try container.encodeIfPresent(column, forKey: .column)
    try container.encodeIfPresent(value, forKey: .value)
    try container.encodeIfPresent(hlc, forKey: .hlc)
  }
}

/// A change in the feed: a `SyncChange` plus its position in the org's feed and the device that wrote
/// it. `value` distinguishes JSON `null` (`.null`) from an absent key (`nil`), as on `SyncChange`.
///
/// `hlc` is the clock the hub kept. A feed that predates clocks omits it, and then it is derived the
/// way the hub derives it for a change pushed without one: `wall` (clamped at 0) as 12 hex digits,
/// counter `0000`, and the device id.
public struct StoredChange: Codable, Sendable, Equatable {
  public var hubSeq: Int
  public var deviceId: String
  public var deviceSeq: Int
  public var wall: Int
  public var table: String
  public var rowId: String
  public var op: String
  public var column: String?
  public var value: JSONValue?
  public var hlc: String

  public init(
    hubSeq: Int, deviceId: String, deviceSeq: Int, wall: Int, table: String, rowId: String, op: String,
    column: String? = nil, value: JSONValue? = nil, hlc: String? = nil
  ) {
    self.hubSeq = hubSeq
    self.deviceId = deviceId
    self.deviceSeq = deviceSeq
    self.wall = wall
    self.table = table
    self.rowId = rowId
    self.op = op
    self.column = column
    self.value = value
    self.hlc = hlc ?? Self.derivedClock(wall: wall, deviceId: deviceId)
  }

  /// `Hlc::derived` in the hub: the wall as a zero-counter clock of the device.
  static func derivedClock(wall: Int, deviceId: String) -> String {
    HLC(millis: UInt64(max(0, wall)), counter: 0, deviceId: deviceId).rawValue
  }

  private enum CodingKeys: String, CodingKey {
    case hubSeq, deviceId, deviceSeq, wall, table, rowId, op, column, value, hlc
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    hubSeq = try container.decode(Int.self, forKey: .hubSeq)
    deviceId = try container.decode(String.self, forKey: .deviceId)
    deviceSeq = try container.decode(Int.self, forKey: .deviceSeq)
    wall = try container.decode(Int.self, forKey: .wall)
    table = try container.decode(String.self, forKey: .table)
    rowId = try container.decode(String.self, forKey: .rowId)
    op = try container.decode(String.self, forKey: .op)
    column = try container.decodeIfPresent(String.self, forKey: .column)
    value = try container.decodePresentValue(forKey: .value)
    hlc =
      try container.decodeIfPresent(String.self, forKey: .hlc)
      ?? Self.derivedClock(wall: wall, deviceId: deviceId)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(hubSeq, forKey: .hubSeq)
    try container.encode(deviceId, forKey: .deviceId)
    try container.encode(deviceSeq, forKey: .deviceSeq)
    try container.encode(wall, forKey: .wall)
    try container.encode(table, forKey: .table)
    try container.encode(rowId, forKey: .rowId)
    try container.encode(op, forKey: .op)
    try container.encodeIfPresent(column, forKey: .column)
    try container.encodeIfPresent(value, forKey: .value)
    try container.encode(hlc, forKey: .hlc)
  }
}

extension KeyedDecodingContainer {
  /// `nil` when the key is absent, `.null` when it is present as JSON null, otherwise the value.
  fileprivate func decodePresentValue(forKey key: Key) throws -> JSONValue? {
    guard contains(key) else { return nil }
    return try decode(JSONValue.self, forKey: key)
  }
}

/// `POST /v1/enroll`'s body. `deviceId` and then `candidateDeviceIds` are the devices this client
/// already has at the hub, as in a sign-in's `DeviceSpec`: the first that is an unrevoked device of the
/// code's user on the same platform is reused, so a Mac or phone that rejoins with a code keeps its
/// device (and the rows it synced keep their owner). Both are left out when nil.
public struct EnrollRequest: Codable, Sendable, Equatable {
  public var code: String
  public var deviceName: String
  public var platform: String
  public var deviceId: String?
  public var candidateDeviceIds: [String]?

  public init(
    code: String, deviceName: String, platform: String, deviceId: String? = nil,
    candidateDeviceIds: [String]? = nil
  ) {
    self.code = code
    self.deviceName = deviceName
    self.platform = platform
    self.deviceId = deviceId
    self.candidateDeviceIds = candidateDeviceIds
  }

  /// Enroll with `code` as `device` describes this client, its known devices included.
  public init(code: String, device: DeviceSpec) {
    self.init(
      code: code, deviceName: device.deviceName, platform: device.platform, deviceId: device.deviceId,
      candidateDeviceIds: device.candidateDeviceIds)
  }
}

public struct OrgInfo: Codable, Sendable, Equatable {
  public var slug: String
  public var name: String

  public init(slug: String, name: String) {
    self.slug = slug
    self.name = name
  }
}

public struct UserInfo: Codable, Sendable, Equatable {
  public var username: String
  public var displayName: String

  public init(username: String, displayName: String) {
    self.username = username
    self.displayName = displayName
  }
}

/// A response that carries the device token; the caller stores it in a `SecretStore`. Its description
/// leaves the token out.
public struct EnrollResponse: Codable, Sendable, Equatable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var deviceId: String
  public var token: String
  public var org: OrgInfo
  public var user: UserInfo

  public init(deviceId: String, token: String, org: OrgInfo, user: UserInfo) {
    self.deviceId = deviceId
    self.token = token
    self.org = org
    self.user = user
  }

  public var description: String {
    "EnrollResponse(deviceId: \(deviceId), token: <redacted>, org: \(org.slug), user: \(user.username))"
  }
  public var debugDescription: String { description }
}

/// Sync versions correspond to the storage schema installed by the client.
public enum HubSyncClient: Sendable {
  case coordinator
  /// The wire profile of a phone with Mirror11 or earlier.
  case phoneMirror
  /// A phone whose Mirror12 schema retains the public protocol-2 fields.
  case phoneMirrorV2

  var advertisedVersion: Int {
    switch self {
    case .coordinator: HubReadiness.clientProtocolVersion
    case .phoneMirrorV2: 2
    case .phoneMirror: 1
    }
  }
}

/// Facts from the configured hub's public `/readyz`. Even active server facts confer no account,
/// owner, credential or execution authority; Coordinator must bind and durably verify those.
public struct HubReadiness: Codable, Sendable, Equatable {
  public static let clientProtocolVersion = 2
  public var ok: Bool
  public var migrations: String
  public var minClientProtocol: Int
  /// Missing from old hubs. Absence never supplies support for activation.
  public var supportedClientProtocol: Int?
  public var relay: String
  public var instances: String
  public var maintenance: String?

  public init(
    ok: Bool, migrations: String, minClientProtocol: Int, supportedClientProtocol: Int? = nil,
    relay: String, instances: String, maintenance: String? = nil
  ) {
    self.ok = ok
    self.migrations = migrations
    self.minClientProtocol = minClientProtocol
    self.supportedClientProtocol = supportedClientProtocol
    self.relay = relay
    self.instances = instances
    self.maintenance = maintenance
  }

  /// A minimum this client can speak, with no contradictory advertised support.
  var hasSupportedMinimum: Bool {
    (1...Self.clientProtocolVersion).contains(minClientProtocol)
      && supportedClientProtocol.map { $0 >= minClientProtocol } != false
  }

  /// Server fact only. A header2, legacy minimum, missing support or unhealthy answer is not active2.
  public var reportsActiveProtocolTwo: Bool {
    ok && migrations == "current" && relay == "ok" && instances == "ok"
      && minClientProtocol == Self.clientProtocolVersion
      && supportedClientProtocol.map { $0 >= Self.clientProtocolVersion } == true
      && (maintenance == nil || maintenance == "read_only")
  }
}

/// `GET /v1/me`: the device, its org and user, and the account's sign-in methods. The fields before
/// `onboarded` are the enrollment-era ones; `user.fullName`, `onboarded`, and `identities` came with
/// sign-in, and a hub without them answers a user who counts as onboarded and has no identities.
public struct MeResponse: Codable, Sendable, Equatable {
  public var deviceId: String
  /// The user's id (`users.id`), which never changes and is never reused; nil from a hub older than
  /// sign-in.
  public var userId: String?
  /// Stable authenticated organization id; absent on older hubs, never inferred from its label.
  public var orgId: String?
  public var deviceName: String
  public var platform: String
  public var org: OrgInfo
  public var user: UserInfo
  /// `user.fullName` on the wire: the name given at onboarding, `nil` until then.
  public var fullName: String?
  /// RFC 3339 in UTC with microseconds, exactly as the hub sent it.
  public var createdAt: String
  /// False until `PUT /v1/me/profile` has been called once.
  public var onboarded: Bool
  /// Every sign-in method of the user, oldest first.
  public var identities: [Identity]
  /// What the account may use, by key (`storage.retainedBytes`); a `null` value is no limit. Nil from a
  /// hub older than entitlements. A value that is neither an integer nor `null` is left out: neither
  /// this nor `usage` can fail the answer, which sync waits for.
  public var entitlements: [String: Int?]?
  /// What the account uses now. Nil from a hub older than metering, or when it cannot be read.
  public var usage: Usage?

  public struct Usage: Codable, Sendable, Equatable {
    public var storedBytes: Int
    /// When the hub last recounted `storedBytes`, exactly as it sent it; nil when it never has.
    public var recountedAt: String?

    public init(storedBytes: Int, recountedAt: String? = nil) {
      self.storedBytes = storedBytes
      self.recountedAt = recountedAt
    }
  }

  public init(
    deviceId: String, deviceName: String, platform: String, org: OrgInfo, user: UserInfo, createdAt: String,
    fullName: String? = nil, onboarded: Bool = true, identities: [Identity] = [], userId: String? = nil,
    orgId: String? = nil, entitlements: [String: Int?]? = nil, usage: Usage? = nil
  ) {
    self.deviceId = deviceId
    self.userId = userId
    self.orgId = orgId
    self.deviceName = deviceName
    self.platform = platform
    self.org = org
    self.user = user
    self.fullName = fullName
    self.createdAt = createdAt
    self.onboarded = onboarded
    self.identities = identities
    self.entitlements = entitlements
    self.usage = usage
  }

  private enum CodingKeys: String, CodingKey {
    case deviceId, userId, orgId, deviceName, platform, org, user, createdAt, onboarded, identities
    case entitlements, usage
  }

  private enum UserKeys: String, CodingKey { case username, displayName, fullName }

  /// One entitlement's value: `.some(nil)` for `null`, nil for one that is not an integer.
  private struct Limit: Decodable {
    let value: Int??

    init(from decoder: Decoder) throws {
      let container = try decoder.singleValueContainer()
      if container.decodeNil() {
        value = .some(nil)
      } else if let limit = try? container.decode(Int.self) {
        value = .some(limit)
      } else {
        value = nil
      }
    }
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    deviceId = try container.decode(String.self, forKey: .deviceId)
    userId = try container.decodeIfPresent(String.self, forKey: .userId)
    orgId = try container.decodeIfPresent(String.self, forKey: .orgId)
    deviceName = try container.decode(String.self, forKey: .deviceName)
    platform = try container.decode(String.self, forKey: .platform)
    org = try container.decode(OrgInfo.self, forKey: .org)
    let userContainer = try container.nestedContainer(keyedBy: UserKeys.self, forKey: .user)
    user = UserInfo(
      username: try userContainer.decode(String.self, forKey: .username),
      displayName: try userContainer.decode(String.self, forKey: .displayName))
    fullName = try userContainer.decodeIfPresent(String.self, forKey: .fullName)
    createdAt = try container.decode(String.self, forKey: .createdAt)
    onboarded = try container.decodeIfPresent(Bool.self, forKey: .onboarded) ?? true
    identities = try container.decodeIfPresent([Identity].self, forKey: .identities) ?? []
    entitlements = (try? container.decodeIfPresent([String: Limit].self, forKey: .entitlements))?
      .compactMapValues(\.value)
    usage = try? container.decodeIfPresent(Usage.self, forKey: .usage)
  }

  /// Writes `fullName` as `null` when unset, as the hub does.
  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(deviceId, forKey: .deviceId)
    try container.encodeIfPresent(userId, forKey: .userId)
    try container.encodeIfPresent(orgId, forKey: .orgId)
    try container.encode(deviceName, forKey: .deviceName)
    try container.encode(platform, forKey: .platform)
    try container.encode(org, forKey: .org)
    var userContainer = container.nestedContainer(keyedBy: UserKeys.self, forKey: .user)
    try userContainer.encode(user.username, forKey: .username)
    try userContainer.encode(user.displayName, forKey: .displayName)
    try userContainer.encode(fullName, forKey: .fullName)
    try container.encode(createdAt, forKey: .createdAt)
    try container.encode(onboarded, forKey: .onboarded)
    try container.encode(identities, forKey: .identities)
    try container.encodeIfPresent(entitlements, forKey: .entitlements)
    try container.encodeIfPresent(usage, forKey: .usage)
  }
}

/// A change the hub refused: final, not recorded in the feed, and covered by `acceptedThrough`. `code`
/// is `column_not_writable`, `payload_too_large`, `invalid_clock`, or `invalid_row_id` (a `viewSettings`
/// change whose row id is not `view`).
public struct RejectedChange: Codable, Sendable, Equatable {
  public var deviceSeq: Int
  public var code: String

  public init(deviceSeq: Int, code: String) {
    self.deviceSeq = deviceSeq
    self.code = code
  }
}

public struct PushResponse: Codable, Sendable, Equatable {
  public var acceptedThrough: Int
  /// Empty when the hub refused nothing; the hub omits the key then, and so does the encoder.
  public var rejected: [RejectedChange]

  public init(acceptedThrough: Int, rejected: [RejectedChange] = []) {
    self.acceptedThrough = acceptedThrough
    self.rejected = rejected
  }

  private enum CodingKeys: String, CodingKey { case acceptedThrough, rejected }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    acceptedThrough = try container.decode(Int.self, forKey: .acceptedThrough)
    rejected = try container.decodeIfPresent([RejectedChange].self, forKey: .rejected) ?? []
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(acceptedThrough, forKey: .acceptedThrough)
    if !rejected.isEmpty { try container.encode(rejected, forKey: .rejected) }
  }
}

/// Whether the hub serves a thread's transcript (its `displayItems`) to this account's devices, and
/// whether it holds any of one. Everything else of a thread is always served.
public struct WindowEntry: Codable, Sendable, Equatable {
  public var threadId: String
  public var served: Bool
  public var hasTranscript: Bool

  public init(threadId: String, served: Bool, hasTranscript: Bool) {
    self.threadId = threadId
    self.served = served
    self.hasTranscript = hasTranscript
  }
}

public struct PullResponse: Codable, Sendable, Equatable {
  public var changes: [StoredChange]
  public var next: Int
  public var more: Bool
  /// The threads whose transcript began or stopped being served in this page's range, as they are now.
  /// The hub omits the key when there are none, and so does the encoder.
  public var window: [WindowEntry]

  public init(changes: [StoredChange], next: Int, more: Bool, window: [WindowEntry] = []) {
    self.changes = changes
    self.next = next
    self.more = more
    self.window = window
  }

  private enum CodingKeys: String, CodingKey { case changes, next, more, window }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    changes = try container.decode([StoredChange].self, forKey: .changes)
    next = try container.decode(Int.self, forKey: .next)
    more = try container.decode(Bool.self, forKey: .more)
    window = try container.decodeIfPresent([WindowEntry].self, forKey: .window) ?? []
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(changes, forKey: .changes)
    try container.encode(next, forKey: .next)
    try container.encode(more, forKey: .more)
    if !window.isEmpty { try container.encode(window, forKey: .window) }
  }
}

/// `GET /v1/threads/{id}/transcript`: a page of one thread's items as synthetic inserts, by `sequence`
/// and then id. It is the thread as it was when it was read and names no position in the feed.
public struct TranscriptPage: Codable, Sendable {
  public var changes: [StoredChange]
  public var more: Bool

  public init(changes: [StoredChange], more: Bool) {
    self.changes = changes
    self.more = more
  }
}

/// One per-row, per-column clock from `GET /v1/snapshot`, so the reader keeps merging by clock after it
/// restores.
public struct ColumnClock: Codable, Sendable, Equatable {
  public var table: String
  public var rowId: String
  public var column: String
  public var hlc: String

  public init(table: String, rowId: String, column: String, hlc: String) {
    self.table = table
    self.rowId = rowId
    self.column = column
    self.hlc = hlc
  }
}

/// `GET /v1/snapshot`: the user's whole mirror as synthetic inserts (`hubSeq` 0), the clocks of their
/// columns, and the cursor to pull from afterwards.
public struct SnapshotResponse: Codable, Sendable, Equatable {
  public var changes: [StoredChange]
  public var clocks: [ColumnClock]
  public var next: Int
  /// Every thread whose transcript the snapshot leaves out. Absent when there are none, as in a pull.
  public var window: [WindowEntry]

  public init(changes: [StoredChange], clocks: [ColumnClock], next: Int, window: [WindowEntry] = []) {
    self.changes = changes
    self.clocks = clocks
    self.next = next
    self.window = window
  }

  private enum CodingKeys: String, CodingKey { case changes, clocks, next, window }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    changes = try container.decode([StoredChange].self, forKey: .changes)
    clocks = try container.decode([ColumnClock].self, forKey: .clocks)
    next = try container.decode(Int.self, forKey: .next)
    window = try container.decodeIfPresent([WindowEntry].self, forKey: .window) ?? []
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(changes, forKey: .changes)
    try container.encode(clocks, forKey: .clocks)
    try container.encode(next, forKey: .next)
    if !window.isEmpty { try container.encode(window, forKey: .window) }
  }
}

public typealias DeviceInfo = AccountDevice

/// The `{"devices": [...]}` envelope of `GET /v1/devices`.
struct DevicesResponse: Codable, Sendable, Equatable {
  var devices: [DeviceInfo]
}

/// What `POST /v1/pairing-codes` answers: a single-use enrollment code for a phone, valid five minutes.
/// `hubURL` is the hub's public URL and is absent when the hub has none. The code is a credential: it
/// is never printed by `description`, and callers keep it no longer than the answer to their caller.
public struct PairingCodeResponse: Codable, Sendable, Equatable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var code: String
  public var expiresAt: String
  public var hubURL: String?

  public var pairingId: String?

  public init(code: String, expiresAt: String, hubURL: String? = nil, pairingId: String? = nil) {
    self.pairingId = pairingId
    self.code = code
    self.expiresAt = expiresAt
    self.hubURL = hubURL
  }

  public var description: String { "PairingCodeResponse(expiresAt: \(expiresAt))" }
  public var debugDescription: String { description }
}

struct PairingReceipt: Decodable {
  var deviceName: String?
}

/// `POST /v1/pairing-codes/check`'s body: a pairing link's code, which the check never spends (D-170).
/// The code is a credential: never logged or described.
public struct PairingCodeCheckRequest: Codable, Sendable, Equatable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var code: String

  public init(code: String) { self.code = code }

  public var description: String { "PairingCodeCheckRequest(code: <redacted>)" }
  public var debugDescription: String { description }
}

/// What `POST /v1/pairing-codes/check` answers: whether the code is for this phone's own account (its
/// org), so pairing would only answer `merge_refused` (`same_account`).
public struct PairingCodeCheckResponse: Codable, Sendable, Equatable {
  public var sameAccount: Bool

  public init(sameAccount: Bool) { self.sameAccount = sameAccount }
}

/// B4's error envelope as the hub sends it: `{"error":{"kind","message","details":{"code"}}}`.
public struct HubErrorBody: Codable, Sendable, Equatable {
  public struct Details: Codable, Sendable, Equatable {
    public var code: String?
    /// A `rate_limited` answer's wait, in milliseconds.
    public var retryAfterMs: Int?
    /// Why: on `merge_refused`, `same_account`, `has_mac`, or `shared_org`; on a passkey sign-in's
    /// `credential_rejected`, `unknown_credential` when no account holds the passkey. Absent from an
    /// older hub, when the hub does not know, and on every other refusal.
    public var reason: String?
    /// On `step_up_required`, the kinds of sign-in method the account can confirm with (`passkey`,
    /// `apple`).
    public var methods: [String]?
  }

  public struct Body: Codable, Sendable, Equatable {
    public var kind: String
    public var message: String
    public var details: Details?
  }

  public var error: Body
}

/// A failure talking to the hub. `code` is the hub's `details.code` (`invalid_request`, `invalid_code`,
/// `unauthorized`, `resync_required`, `payload_too_large`, `shutting_down`, `maintenance`, ...) or
/// `transport` when the request never completed or its answer could not be read. `status` is the HTTP
/// status, or 0 when there was none. A `maintenance` 503 means the operator paused writes; it is
/// transient, so the outbox is kept and the push retried.
public struct HubError: Error, Sendable, Equatable, CustomStringConvertible {
  public var kind: String
  public var code: String
  public var message: String
  public var status: Int
  /// How long the hub asks the caller to wait, on a `rate_limited` or `storage_ceiling` answer.
  public var retryAfterMs: Int?
  /// `details.reason`: on a `merge_refused` answer `same_account`, `has_mac`, or `shared_org`; on a
  /// passkey sign-in's `credential_rejected`, `unknownCredential` or nothing.
  public var reason: String?
  /// `details.methods` of a `step_up_required` answer: what the account can confirm with.
  public var methods: [String]?

  /// The `credential_rejected` reason that says no account holds the asserted passkey.
  public static let unknownCredential = "unknown_credential"
  /// The code of a push refused (403) because the account is at its storage ceiling.
  public static let storageCeiling = "storage_ceiling"
  /// The code of any request refused (403) because an operator suspended the account.
  public static let accountSuspended = "account_suspended"

  public init(
    kind: String, code: String, message: String, status: Int, retryAfterMs: Int? = nil, reason: String? = nil,
    methods: [String]? = nil
  ) {
    self.kind = kind
    self.code = code
    self.message = message
    self.status = status
    self.retryAfterMs = retryAfterMs
    self.reason = reason
    self.methods = methods
  }

  public var description: String { "Hub error \(status) \(code): \(message)" }
}
