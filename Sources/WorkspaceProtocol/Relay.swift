import Foundation

/// Create a thread and send its first turn in one step, from the phone through the relay or from the
/// Mac's own app. The caller mints `threadId` and the command's operationId is the turn's, so a retry
/// lands on the same thread and the same turn. `folder` is required for Codex and Claude unless the
/// thread has no folder; with a `environmentId` it must be one of the environment's folders, and
/// without one the folder's own environment is used, made when none owns it. A relayed start names
/// either an environment or, for a thread with no folder, the Mac by `deviceId`. `folder` is absent
/// for a B4 connection, whose thread is bound to its route. `model` and `permission` are the
/// thread's runtime choices, nil for the runtime's own; the thread is titled from the first line of
/// `text`.
public enum ThreadStart: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public var threadId: String
    public var environmentId: String?
    public var connectionId: String
    public var folder: String?
    public var text: String
    /// A `RuntimeModel.id`; nil lets the runtime pick its default.
    public var model: String?
    /// A `PermissionOption.id` of the connection's runtime; nil leaves the runtime's own configuration.
    public var permission: String?
    /// The Mac to start on when no environment names one. The hub routes by it; the Mac ignores it.
    public var deviceId: String?
    public init(
      threadId: String, environmentId: String? = nil, connectionId: String, folder: String? = nil,
      text: String,
      model: String? = nil, permission: String? = nil, deviceId: String? = nil
    ) {
      self.threadId = threadId
      self.environmentId = environmentId
      self.connectionId = connectionId
      self.folder = folder
      self.text = text
      self.model = model
      self.permission = permission
      self.deviceId = deviceId
    }
  }
  public struct Result: Codable, Sendable, Equatable {
    public var thread: ConversationThread
    public var turn: Turn
    public init(thread: ConversationThread, turn: Turn) {
      self.thread = thread
      self.turn = turn
    }
  }
  public static let method = Method.threadStart
}

/// Settle a send whose reply never came: `in_flight` while the Mac is still running it, `found` with
/// the turn once a turn has that operationId, otherwise `none`. Read-only, and only relayed.
public enum TurnLookup: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public var operationId: String
    public var threadId: String
    public init(operationId: String, threadId: String) {
      self.operationId = operationId
      self.threadId = threadId
    }
  }
  public enum State: String, Codable, Sendable, Equatable {
    case found
    case inFlight = "in_flight"
    case none
  }
  public struct Result: Codable, Sendable, Equatable {
    public var state: State
    public var turn: Turn?
    public init(state: State, turn: Turn? = nil) {
      self.state = state
      self.turn = turn
    }
  }
  public static let method = Method.turnLookup
}

/// Part of a thread's history as its Mac holds it: display items oldest first. `next` is the `before`
/// that asks for the following, older page; nil at the start of the thread.
public struct ThreadHistoryPage: Codable, Sendable, Equatable {
  public var items: [DisplayItem]
  public var next: Int?
  public init(items: [DisplayItem], next: Int? = nil) {
    self.items = items
    self.next = next
  }
}

/// Read a page of a thread's history from its Mac: what the phone's model asks its own transport, which
/// reads the page as `ThreadHistoryChunk`s and answers with the whole. Never sent to a Mac in this form.
/// `before` is the last page's `next`, nil for the newest page.
public enum ThreadHistory: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public var threadId: String
    public var before: Int?
    public init(threadId: String, before: Int? = nil) {
      self.threadId = threadId
      self.before = before
    }
  }
  public typealias Result = ThreadHistoryPage
  public static let method = Method.threadHistory
}

/// Read a page of a thread's history from its Mac, a slice at a time, because a page can be larger than
/// a relay frame. The page holds the newest items whose `sequence` is below `before` (the newest of all
/// when nil). `chunk` is base64 of the bytes of the page's JSON (a `ThreadHistoryPage`) from `offset`,
/// `total` is the length of them all, and `digest` names them. The first request of a page has no `digest`;
/// each later one sends the digest it was given, and the Mac answers from the same bytes while it holds
/// them, whatever the thread does meanwhile. An answer with another digest is from another version of the
/// page: its chunks do not join the earlier ones, and the read starts again at offset 0. Read-only, and
/// only relayed.
public enum ThreadHistoryChunk: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public var threadId: String
    public var before: Int?
    public var offset: Int
    /// The `digest` of the page being read; nil on its first request.
    public var digest: String?
    public init(threadId: String, before: Int?, offset: Int, digest: String? = nil) {
      self.threadId = threadId
      self.before = before
      self.offset = offset
      self.digest = digest
    }
  }
  public struct Result: Codable, Sendable, Equatable {
    public var total: Int
    public var offset: Int
    public var chunk: String
    /// Lowercase hex SHA-256 of the whole page's bytes.
    public var digest: String
    public init(total: Int, offset: Int, chunk: String, digest: String) {
      self.digest = digest
      self.total = total
      self.offset = offset
      self.chunk = chunk
    }
  }
  public static let method = Method.threadHistory
  /// The most page bytes in one reply. As base64, and with the envelope, they fit in the largest frame a
  /// host may send.
  public static let chunkBytes = 131_072
  /// The bytes of items a page holds, unless its one item is larger.
  public static let pageBytes = 196_608
}

// MARK: - Presence (M8c)

/// One Mac as the phone sees it, from the hub's `presence` frame. `lastSeenAt` is the last frame the hub
/// heard from it, already moved onto the phone's clock (the hub's time less the link's measured offset),
/// so the phone can compare it with its own `Date()`.
public struct HostPresence: Codable, Sendable, Equatable {
  public var deviceId: String
  public var name: String
  public var online: Bool
  public var lastSeenAt: String?

  public init(deviceId: String, name: String, online: Bool, lastSeenAt: String? = nil) {
    self.deviceId = deviceId
    self.name = name
    self.online = online
    self.lastSeenAt = lastSeenAt
  }
}

/// Presence as `events.snapshot` carries it, so a model that connects after the events were emitted
/// still knows them: the phone's link, and every Mac last reported while it was `connected`.
public struct PresenceSnapshot: Codable, Sendable, Equatable {
  public var link: HubLinkStatus.State
  public var hosts: [HostPresence]

  public init(link: HubLinkStatus.State, hosts: [HostPresence]) {
    self.link = link
    self.hosts = hosts
  }
}

extension AdapterEvent {
  /// `host.presence`. `payload.link` is the phone's own hub link (`connected`, `connecting`, or
  /// `offline`); `payload.host` is one Mac's presence, absent when the event only reports the link (or
  /// carries the whole set as `payload.hosts`). While the link is not `connected`, every host's presence
  /// is unknown.
  public static func hostPresence(_ host: HostPresence?, link: HubLinkStatus.State) throws -> AdapterEvent {
    var payload: [String: JSONValue] = ["link": .string(link.rawValue)]
    if let host { payload["host"] = try JSONValue(encoding: host) }
    return AdapterEvent(kind: .hostPresence, connectionId: "", payload: .object(payload))
  }

  /// `host.presence` for a whole presence frame: `payload.hosts` is every Mac of the user's the hub
  /// reported, so a Mac missing from it (revoked) is no longer known.
  public static func hostPresence(hosts: [HostPresence], link: HubLinkStatus.State) throws -> AdapterEvent {
    AdapterEvent(
      kind: .hostPresence, connectionId: "",
      payload: ["link": .string(link.rawValue), "hosts": try JSONValue(encoding: hosts)])
  }

  /// The whole set of Macs a `host.presence` event reports, when it reports one.
  public var presenceHosts: [HostPresence]? {
    guard kind == .hostPresence else { return nil }
    return try? payload["hosts"]?.decode([HostPresence].self)
  }

  /// The Mac a `host.presence` event is about, if any.
  public var presenceHost: HostPresence? {
    guard kind == .hostPresence else { return nil }
    return try? payload["host"]?.decode(HostPresence.self)
  }

  /// The phone's hub link a `host.presence` event reports.
  public var presenceLink: HubLinkStatus.State? {
    guard kind == .hostPresence else { return nil }
    return payload["link"]?.stringValue.flatMap(HubLinkStatus.State.init(rawValue:))
  }
}

// MARK: - Pairing and settings (M8c)

/// Mint a code that pairs a phone and start watching for the phone to use it. The answer is the only
/// place the code appears: the coordinator does not log it, store it, or answer it again (the router
/// never caches this method's answer, even under an `operationId`). `url` is the hub's public URL, or
/// the URL this Mac joined with. Refused with `protocol_invalid` "Join a hub first" when the Mac has not
/// joined, and `rate_limited` (`details.retryAfterMs`) past ten codes an hour.
///
/// `link` is the pairing link to show as a QR code, `https://<site>/pair#c=<code>` (D-066), set only
/// when the Mac is joined to its flavour's own hub, which the site implies. On any other hub (an
/// operator's) it is absent: the phone enters the code and `url`'s host under "Use an enrollment code".
public enum HubPair: WorkspaceCommand {
  public typealias Params = EmptyParams
  public struct Result: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var url: String
    public var code: String
    public var expiresAt: String
    public var link: String?
    /// Local watch identity for overlapping sheets. Never sent to the phone.
    public var watchId: String?
    public init(url: String, code: String, expiresAt: String, link: String? = nil, watchId: String? = nil) {
      self.watchId = watchId
      self.url = url
      self.code = code
      self.expiresAt = expiresAt
      self.link = link
    }
    /// Never prints the code, or the link that holds it.
    public var description: String {
      "HubPair.Result(url: \(url), expiresAt: \(expiresAt), link: \(link == nil ? "none" : "<redacted>"))"
    }
    public var debugDescription: String { description }
  }
  public static let method = Method.hubPair
}

/// Where the latest `hub.pair` stands: `waiting` for the phone, `paired` once this code has
/// been redeemed by an iOS device (including a returning one), `expired` once the code's five minutes have passed, `none`
/// when no code has been minted since the coordinator started or since `hub leave`.
public enum HubPairStatus: WorkspaceCommand {
  public typealias Params = EmptyParams
  public struct Result: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
      case waiting, paired, expired, none

      /// A state this build does not know (a newer coordinator's) reads as `none`.
      public init(from decoder: Decoder) throws {
        self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .none
      }
    }
    public var state: State
    public var deviceName: String?
    public var watchId: String?
    public init(state: State, deviceName: String? = nil, watchId: String? = nil) {
      self.watchId = watchId
      self.state = state
      self.deviceName = deviceName
    }
  }
  public static let method = Method.hubPairStatus
}

/// The Mac's own preferences, kept in the coordinator's local `settings` table and never synced.
/// `keepAwake` is on until set off.
public enum SettingsRead: WorkspaceCommand {
  public typealias Params = EmptyParams
  public struct Result: Codable, Sendable, Equatable {
    public var keepAwake: Bool
    public init(keepAwake: Bool) {
      self.keepAwake = keepAwake
    }
  }
  public static let method = Method.settingsRead
}

/// Change a preference; a field left out is left alone. The answer is the settings as they now stand.
public enum SettingsUpdate: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public var keepAwake: Bool?
    public init(keepAwake: Bool? = nil) {
      self.keepAwake = keepAwake
    }
  }
  public typealias Result = SettingsRead.Result
  public static let method = Method.settingsUpdate
}

// MARK: - The pairing link (M8c; D-066)

/// The link a Mac shows as a QR code and the phone opens: `https://<site domain>/pair#c=<code>`
/// (D-066). The site domain implies the hub, so the link carries no URL, and the code after `#` never
/// reaches a web server's log. One implementation for both apps; the Mac builds it with
/// `make(siteDomain:code:)`, and the phone reads it with `parse(_:siteDomain:hubURL:legacyLoopback:)`,
/// which also reads M8c's `b4app://pair?hub=<URL>&code=<code>` during the transition, for a hub on the
/// phone's own machine only.
///
/// A parsed link is only an offer: the phone asks before it enrolls. The code is a credential, so a
/// `PairLink` is held in view state only, never logged, and prints without it.
public struct PairLink: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
  /// M8c's scheme and host, `b4app://pair`.
  public static let linkScheme = "b4app"
  public static let linkHost = "pair"
  /// The site's path the iPhone app claims (`applinks`), and the fragment's one key.
  public static let sitePath = "/pair"
  public static let codeKey = "c"
  /// The enrollment code's alphabet (no vowels, `Y`, `0`, or `1`), as the hub mints it.
  public static let codeAlphabet = Set("BCDFGHJKLMNPQRSTVWXZ23456789")
  public static let codeLength = 8

  /// The hub's base URL, as `HubURL.validate` returns it: the flavour's for a site link.
  public let hub: URL
  /// The one-time enrollment code, upper case.
  public let code: String

  public init(hub: URL, code: String) {
    self.hub = hub
    self.code = code
  }

  /// The hub's host, for the confirmation prompt.
  public var host: String { hub.host(percentEncoded: false) ?? hub.absoluteString }

  public var description: String { "PairLink(hub: \(hub.absoluteString), code: <redacted>)" }
  public var debugDescription: String { description }

  /// Everything but RFC 3986's unreserved characters is escaped, so the hub's `:`, `/`, `?`, `&`, `#`
  /// and `%` stay inside the one `hub` value.
  private static let unreserved: CharacterSet = {
    var set = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    set.insert(charactersIn: "-._~")
    return set
  }()

  private static func escaped(_ value: String) -> String {
    // Escaping with a fixed ASCII set cannot fail.
    value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
  }

  /// `https://<siteDomain>/pair#c=<code>`. The code is a credential: the caller must not log the
  /// result.
  public static func make(siteDomain: String, code: String) -> URL {
    let text = "https://\(siteDomain)\(sitePath)#\(codeKey)=\(escaped(code))"
    guard let link = URL(string: text) else {
      // Unreachable for a host name: the rest is fixed and the code is escaped to unreserved characters.
      preconditionFailure("a pairing link built from a site domain and an escaped code is always a URL")
    }
    return link
  }

  /// M8c's link for a hub's URL and a one-time code, which the local flavour still reads for a hub on
  /// the phone's own machine. The caller must not log the result.
  public static func makeLegacy(url: String, code: String) -> URL {
    let text = "\(linkScheme)://\(linkHost)?hub=\(escaped(url))&code=\(escaped(code))"
    guard let link = URL(string: text) else {
      // Unreachable: the prefix is fixed and both values are escaped to unreserved characters.
      preconditionFailure("a pairing link built from escaped parts is always a URL")
    }
    return link
  }

  /// A link shaped like a pairing link, whatever it carries and whichever site it names: an https URL
  /// whose path is `/pair`, or `<scheme>://pair` for one of `legacySchemes` (`b4app` unless a flavour
  /// adds its own). `parse` is the judge of which this phone may act on; other links (a
  /// `<scheme>://thread/<id>`, which is `ThreadLink`'s, a sign-in callback, any other page) are not these.
  public static func isPairLink(_ url: URL, legacySchemes: Set<String> = [linkScheme]) -> Bool {
    isLegacyPairLink(url, schemes: legacySchemes) || isSiteShaped(url)
  }

  /// `<scheme>://pair` for one of `schemes`, whatever it carries.
  public static func isLegacyPairLink(_ url: URL, schemes: Set<String> = [linkScheme]) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    return schemes.contains(scheme) && url.host(percentEncoded: false)?.lowercased() == linkHost
  }

  private static func isSiteShaped(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https",
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return false }
    return parts.path == sitePath || parts.path == sitePath + "/"
  }

  /// The offer a pairing link makes to a phone of the flavour whose site is `siteDomain` and whose hub
  /// is `hubURL`, or nil when it is not one this phone may act on.
  ///
  /// - A site link must be `https://<siteDomain>/pair` (or `/pair/`) exactly: no other host (another
  ///   flavour's site included), user, port, or query, and a fragment of one `c=<code>`. Its hub is
  ///   `hubURL`.
  /// - M8c's `b4app://pair?hub=&code=` (or the same under another of `legacySchemes`) is read only
  ///   when `legacyLoopback` is set (the local flavour) and its hub is `localhost`, `127.0.0.1`, or
  ///   `::1`.
  ///
  /// Nothing here makes a request.
  public static func parse(
    _ url: URL, siteDomain: String, hubURL: URL, legacyLoopback: Bool = false,
    legacySchemes: Set<String> = [linkScheme]
  )
    -> PairLink?
  {
    if isLegacyPairLink(url, schemes: legacySchemes) {
      guard legacyLoopback, let link = parseLegacy(url, schemes: legacySchemes), HubURL.isLoopback(link.hub)
      else { return nil }
      return link
    }
    return code(fromSiteLink: url, siteDomain: siteDomain).map { PairLink(hub: hubURL, code: $0) }
  }

  /// The code of `https://<siteDomain>/pair#c=<code>`, upper case, or nil.
  public static func code(fromSiteLink url: URL, siteDomain: String) -> String? {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.scheme?.lowercased() == "https",
      let host = parts.host?.lowercased(), host == siteDomain.lowercased(),
      parts.user == nil, parts.password == nil, parts.port == nil,
      parts.path == sitePath || parts.path == sitePath + "/",
      parts.percentEncodedQuery == nil,
      let fragment = parts.percentEncodedFragment
    else { return nil }
    let items = fragment.split(separator: "&", omittingEmptySubsequences: false)
    guard items.count == 1 else { return nil }
    let prefix = codeKey + "="
    guard items[0].hasPrefix(prefix), let value = items[0].dropFirst(prefix.count).removingPercentEncoding
    else { return nil }
    return validCode(value)
  }

  /// The offer M8c's `b4app://pair?hub=&code=` makes, or nil: another scheme or host, a user, port,
  /// or path on the link; a missing, repeated, or malformed hub or code; a hub that `HubURL.validate`
  /// refuses (https only, http for localhost, `127.0.0.1`, and `::1`) or that carries credentials.
  /// `parse` decides whether a phone may use it at all.
  public static func parseLegacy(_ url: URL, schemes: Set<String> = [linkScheme]) -> PairLink? {
    guard isLegacyPairLink(url, schemes: schemes),
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.user == nil, parts.password == nil, parts.port == nil, parts.path.isEmpty || parts.path == "/",
      parts.fragment == nil
    else { return nil }
    let items = parts.queryItems ?? []
    func only(_ name: String) -> String? {
      let values = items.filter { $0.name == name }
      guard values.count == 1, let value = values[0].value, !value.isEmpty else { return nil }
      return value
    }
    guard let hubText = only("hub"), let codeText = only("code"),
      let hub = try? HubURL.validate(hubText)
    else { return nil }
    guard let hubParts = URLComponents(url: hub, resolvingAgainstBaseURL: false),
      hubParts.user == nil, hubParts.password == nil
    else { return nil }
    return validCode(codeText).map { PairLink(hub: hub, code: $0) }
  }

  /// The code upper case when it is one the hub could have minted, else nil.
  private static func validCode(_ text: String) -> String? {
    // Checked before upper-casing, which can lengthen a string ("ß" becomes "SS"): exactly eight ASCII
    // scalars, whose upper case is then the same length.
    let scalars = text.unicodeScalars
    guard scalars.count == codeLength, scalars.allSatisfy(\.isASCII) else { return nil }
    let code = text.uppercased()
    guard code.count == codeLength, code.allSatisfy(codeAlphabet.contains) else { return nil }
    return code
  }
}
