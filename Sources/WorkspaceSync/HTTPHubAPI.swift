import Foundation
import WorkspaceProtocol

/// `HubAPI` over `URLSession`. The token closure runs for every request, so the secret stays in the
/// caller's `SecretStore` and is never held here; a `nil` token sends no `Authorization` header, and
/// the hub answers 401, which is the right outcome for a device that is not enrolled. `enroll` and the
/// sign-in calls authenticate with a code or a credential and never ask for the token; `enroll` sends a
/// bearer only when handed one to merge. Nothing here logs a request or an answer, so no token or
/// WebAuthn payload can reach a log.
public final class HTTPHubAPI: HubAPI {
  private let baseURL: URL
  private let token: @Sendable () async throws -> String?
  private let session: URLSession
  private let client: HubSyncClient
  private let hostedOrigin: URL?

  public init(
    baseURL: URL, token: @escaping @Sendable () async throws -> String?, session: URLSession = .shared,
    client: HubSyncClient = .coordinator, hostedOrigin: URL? = nil
  ) {
    self.baseURL = baseURL
    self.token = token
    self.hostedOrigin = hostedOrigin ?? (baseURL == HubURL.hostedBeta ? baseURL : nil)
    self.session =
      self.hostedOrigin != nil && session === URLSession.shared ? Self.hostedSession : session
    self.client = client
  }

  public func enroll(_ request: EnrollRequest) async throws -> EnrollResponse {
    try await enroll(request, replacingToken: nil)
  }

  public func enroll(_ request: EnrollRequest, replacingToken token: String?) async throws -> EnrollResponse {
    if hostedOrigin != nil {
      let facts = try await readiness()
      guard facts.reportsActiveProtocolTwo, facts.maintenance == nil else { throw Self.hostedUnavailable }
    }
    return try await send(.post, "v1/enroll", body: request, authenticated: false, bearer: token)
  }

  public func readiness() async throws -> HubReadiness {
    let facts: HubReadiness = try await send(.get, "readyz", authenticated: false, confinedStatus: 200)
    guard facts.hasSupportedMinimum, facts.minClientProtocol <= client.advertisedVersion else {
      throw HubError(
        kind: "request_error", code: "protocol_invalid",
        message: "The hub's protocol minimum is not supported.", status: 200)
    }
    return facts
  }

  public func me() async throws -> MeResponse {
    try await send(.get, "v1/me", confinedStatus: 200)
  }

  public func push(_ changes: [SyncChange]) async throws -> PushResponse {
    try await send(.post, "v1/changes", body: PushBody(changes: changes))
  }

  public func pull(after: Int, limit: Int, wait: Int) async throws -> PullResponse {
    try await send(
      .get, "v1/changes",
      query: [
        URLQueryItem(name: "after", value: String(after)),
        URLQueryItem(name: "limit", value: String(limit)),
        URLQueryItem(name: "wait", value: String(wait)),
      ],
      timeout: TimeInterval(max(wait, 0) + 5))
  }

  public func snapshot() async throws -> SnapshotResponse {
    // One document holding the whole mirror, so it gets a longer timeout than a page.
    try await send(.get, "v1/snapshot", timeout: 120)
  }

  /// The default timeout is the one a long-polling `pull` has.
  public func transcript(threadId: String, after: (sequence: Int, id: String)?) async throws -> TranscriptPage
  {
    // Everything else in an id is escaped; these would name another route.
    guard !threadId.isEmpty, threadId != ".", threadId != "..", !threadId.contains("/") else {
      throw HubError(
        kind: "request_error", code: "invalid_request", message: "That is not a thread id.", status: 0)
    }
    let query =
      after.map {
        [
          URLQueryItem(name: "afterSequence", value: String($0.sequence)),
          URLQueryItem(name: "afterId", value: $0.id),
        ]
      } ?? []
    return try await send(.get, "v1/threads/\(threadId)/transcript", query: query)
  }

  public func devices() async throws -> [DeviceInfo] {
    let response: DevicesResponse = try await send(.get, "v1/devices")
    return response.devices
  }

  public func pairedPhone(pairingId: String) async throws -> String? {
    let answer: PairingReceipt = try await send(
      .post, "v1/pairing-codes/status", body: ["pairingId": pairingId], confinedStatus: 200)
    return answer.deviceName
  }

  public func revokeDevice(id: String, revision: String, stepUp: String?) async throws {
    let body = try JSONCoding.encoder.encode(["deviceId": id, "revision": revision])
    _ = try await perform(.post, "v1/devices/revoke", body: body, stepUp: stepUp, confinedStatus: 204)
  }

  public func mintPairingCode() async throws -> PairingCodeResponse {
    try await send(.post, "v1/pairing-codes", body: EmptyBody())
  }

  public func checkPairingCode(_ request: PairingCodeCheckRequest) async throws -> PairingCodeCheckResponse {
    try await send(.post, "v1/pairing-codes/check", body: request)
  }

  public func revokeSelf() async throws {
    _ = try await perform(.delete, "v1/devices/self")
  }

  /// Registers this phone's APNs token (hex) with the hub (D-122). `environment` is `sandbox` or
  /// `production`; `bundleId` is the app's own, so the hub needs no per-flavour setting. Only the iOS app
  /// calls this, so it is not on `HubAPI`. The hub answers 403 `forbidden` for a device that is not an
  /// iPhone. The token is a credential for pushes: callers must not log it.
  public func registerPushToken(_ token: String, environment: String, bundleId: String) async throws {
    let body = PushTokenBody(token: token, environment: environment, bundleId: bundleId)
    let encoded: Data
    do {
      encoded = try JSONCoding.encoder.encode(body)
    } catch {
      throw HubError(
        kind: "execution_error", code: "transport", message: "The request could not be encoded.", status: 0)
    }
    _ = try await perform(.post, "v1/devices/self/push-token", body: encoded)
  }

  // MARK: - Signing in

  public func authConfig() async throws -> AuthConfig {
    try await send(.get, "v1/auth/config", authenticated: false)
  }

  public func passkeyBegin() async throws -> PasskeyBeginResponse {
    try await send(.post, "v1/auth/passkey/begin", authenticated: false)
  }

  public func passkeyFinish(_ request: PasskeyFinishRequest) async throws -> AuthSession {
    try await send(.post, "v1/auth/passkey/finish", body: request, authenticated: false)
  }

  public func appleBegin(_ request: AppleBeginRequest) async throws -> AppleBeginResponse {
    try await send(.post, "v1/auth/apple/begin", body: request, authenticated: false)
  }

  public func appleNative(_ request: AppleNativeRequest) async throws -> AuthSession {
    try await send(.post, "v1/auth/apple/native", body: request, authenticated: false)
  }

  public func handoff(_ request: HandoffRequest) async throws -> AuthSession {
    try await send(.post, "v1/auth/handoff", body: request, authenticated: false)
  }

  // MARK: - The signed-in account

  public func setProfile(_ request: ProfileRequest) async throws -> MeResponse {
    try await send(.put, "v1/me/profile", body: request)
  }

  public func identities() async throws -> [Identity] {
    try await me().identities
  }

  public func addPasskeyBegin(stepUp: String?) async throws -> AddPasskeyBeginResponse {
    try await send(.post, "v1/me/passkeys/begin", stepUp: stepUp)
  }

  public func addPasskeyFinish(_ request: AddPasskeyFinishRequest) async throws -> Identity {
    try await send(.post, "v1/me/passkeys/finish", body: request)
  }

  public func removeIdentity(_ id: String, stepUp: String?) async throws {
    // An identity id is a UUID; anything that could change which route is called is refused here.
    let allowed = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
    guard !id.isEmpty, id.unicodeScalars.allSatisfy(allowed.contains) else {
      throw HubError(
        kind: "request_error", code: "invalid_request", message: "That is not an identity id.", status: 0)
    }
    _ = try await perform(.delete, "v1/me/identities/\(id)", stepUp: stepUp)
  }

  public func appleLinkBegin(_ request: AppleBeginRequest, stepUp: String?) async throws -> AppleBeginResponse
  {
    try await send(.post, "v1/me/apple", body: request, stepUp: stepUp)
  }

  public func appleLinkNative(_ request: AppleLinkNativeRequest) async throws -> Identity {
    try await send(.post, "v1/me/apple/native", body: request)
  }

  public func appleLinkHandoff(_ request: AppleLinkHandoffRequest) async throws -> Identity {
    try await send(.post, "v1/me/apple/handoff", body: request)
  }

  public func endSession() async throws {
    _ = try await perform(.delete, "v1/sessions/self")
  }

  public func deleteAccount(stepUp: String?) async throws {
    _ = try await perform(.delete, "v1/me", stepUp: stepUp)
  }

  // MARK: - Step-up

  public func stepUpPasskeyBegin() async throws -> StepUpBeginResponse {
    try await send(.post, "v1/me/step-up/passkey/begin")
  }

  public func stepUpPasskeyFinish(_ request: StepUpFinishRequest) async throws -> StepUpResponse {
    try await send(.post, "v1/me/step-up/passkey/finish", body: request)
  }

  public func stepUpAppleBegin(_ request: AppleBeginRequest) async throws -> AppleBeginResponse {
    try await send(.post, "v1/me/step-up/apple", body: request)
  }

  public func stepUpAppleNative(_ request: StepUpAppleNativeRequest) async throws -> StepUpResponse {
    try await send(.post, "v1/me/step-up/apple/native", body: request)
  }

  public func stepUpAppleHandoff(_ request: AppleLinkHandoffRequest) async throws -> StepUpResponse {
    try await send(.post, "v1/me/step-up/apple/handoff", body: request)
  }

  public func stepUpCode(_ request: StepUpCodeRequest) async throws -> StepUpResponse {
    try await send(.post, "v1/me/step-up/code", body: request)
  }

  // MARK: - Plumbing

  private struct PushTokenBody: Encodable {
    var token: String
    var environment: String
    var bundleId: String
  }

  private struct PushBody: Encodable {
    var changes: [SyncChange]
  }

  private struct EmptyBody: Encodable {}

  private enum Method: String {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
  }

  private func send<Response: Decodable>(
    _ method: Method, _ path: String, query: [URLQueryItem] = [], timeout: TimeInterval = 30,
    authenticated: Bool = true, bearer: String? = nil, stepUp: String? = nil,
    confinedStatus: Int? = nil
  ) async throws -> Response {
    let (data, status) = try await perform(
      method, path, query: query, timeout: timeout, authenticated: authenticated, bearer: bearer,
      stepUp: stepUp, confinedStatus: confinedStatus)
    return try decode(data, status: status)
  }

  private func send<Response: Decodable, Body: Encodable>(
    _ method: Method, _ path: String, body: Body, authenticated: Bool = true, bearer: String? = nil,
    stepUp: String? = nil, confinedStatus: Int? = nil
  ) async throws -> Response {
    let encoded: Data
    do {
      encoded = try JSONCoding.encoder.encode(body)
    } catch {
      throw HubError(
        kind: "execution_error", code: "transport", message: "The request could not be encoded.", status: 0)
    }
    let (data, status) = try await perform(
      method, path, body: encoded, authenticated: authenticated, bearer: bearer, stepUp: stepUp,
      confinedStatus: confinedStatus)
    return try decode(data, status: status)
  }

  private func decode<Response: Decodable>(_ data: Data, status: Int) throws -> Response {
    do {
      return try JSONCoding.decoder.decode(Response.self, from: data)
    } catch {
      throw HubError(
        kind: "execution_error", code: "transport", message: "The hub's response could not be read.",
        status: status)
    }
  }

  private func url(_ path: String, query: [URLQueryItem]) throws -> URL {
    guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
      throw HubError(
        kind: "execution_error", code: "transport", message: "The hub URL is invalid.", status: 0)
    }
    var prefix = components.path
    while prefix.hasSuffix("/") { prefix.removeLast() }
    components.path = prefix + "/" + path
    components.queryItems = query.isEmpty ? nil : query
    // `URLQueryItem` leaves a `+` as it is, and the hub reads the query as a form, where it is a space.
    components.percentEncodedQuery = components.percentEncodedQuery?
      .replacingOccurrences(of: "+", with: "%2B")
    guard let url = components.url else {
      throw HubError(
        kind: "execution_error", code: "transport", message: "The hub URL is invalid.", status: 0)
    }
    return url
  }

  // Do not reuse the browser's cache, cookies or a network proxy for the private port forward.
  private static let hostedSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.connectionProxyDictionary = [:]
    configuration.urlCache = nil
    configuration.urlCredentialStorage = nil
    configuration.httpCookieStorage = nil
    return URLSession(configuration: configuration)
  }()

  private static let hostedUnavailable = HubError(
    kind: "execution_error", code: "transport",
    message: "Check the private beta connection and Hub readiness.", status: 0)

  /// Probe without credentials before every request, including background retries.
  /// The marker distinguishes services. Platform TLS or the operator's SSH authenticates the host.
  private func checkHostedOrigin() async throws {
    guard let hostedOrigin, baseURL.absoluteString == hostedOrigin.absoluteString,
      hostedOrigin == HubURL.hostedBeta || HubURL.hostedOrigin(hostedOrigin.absoluteString) != nil
    else { throw Self.hostedUnavailable }
    let endpoint = hostedOrigin.appendingPathComponent("hosted-beta")
    let request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
    do {
      let (body, response) = try await session.data(for: request, delegate: HubIdentityRedirectRefusal.shared)
      guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == endpoint,
        body == Data("b4-isolated-preview-v1".utf8) || body == Data("b4-isolated-preview-v1\n".utf8)
      else { throw Self.hostedUnavailable }
    } catch {
      try Task.checkCancellation()
      throw Self.hostedUnavailable
    }
  }

  /// The header a change that needs a step-up carries its grant in (`Hub/API.md`, *Step-up*).
  static let stepUpHeader = "B4-Step-Up"

  /// Sends one request and returns the body and status of a 2xx answer; any other answer throws.
  /// `stepUp` is a step-up grant, sent in `B4-Step-Up` when given.
  private func perform(
    _ method: Method, _ path: String, query: [URLQueryItem] = [], body: Data? = nil,
    timeout: TimeInterval = 30, authenticated: Bool = true, bearer: String? = nil, stepUp: String? = nil,
    confinedStatus: Int? = nil
  ) async throws -> (Data, Int) {
    var request = URLRequest(url: try url(path, query: query), timeoutInterval: timeout)
    request.httpMethod = method.rawValue
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(String(client.advertisedVersion), forHTTPHeaderField: "B4-Protocol")
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    // `bearer` is a token the caller holds and wants sent (a merge on enroll); otherwise an
    // authenticated call reads the stored one. An unauthenticated call with no `bearer` sends none.
    if let bearer {
      request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
    } else if authenticated, let token = try await token() {
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }
    if let stepUp { request.setValue(stepUp, forHTTPHeaderField: Self.stepUpHeader) }
    // The token lookup may wait indefinitely for a Keychain prompt. Check only after it returns.
    let hosted = hostedOrigin != nil
    if hosted { try await checkHostedOrigin() }

    let data: Data
    let response: URLResponse
    do {
      if path.hasPrefix("v1/projects/") {
        let limit = path.contains("/revisions/") ? 15 * 1024 * 1024 : 128 * 1024
        (data, response) = try await projectResponse(request, limit: limit)
      } else if hosted || confinedStatus != nil {
        (data, response) = try await session.data(for: request, delegate: HubIdentityRedirectRefusal.shared)
      } else {
        (data, response) = try await session.data(for: request)
      }
    } catch let error as URLError where error.code == .cancelled {
      throw CancellationError()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw HubError(
        kind: "execution_error", code: "transport",
        message: (error as? URLError)?.localizedDescription
          ?? "The hub could not be reached.", status: 0)
    }
    guard let http = response as? HTTPURLResponse else {
      throw HubError(
        kind: "execution_error", code: "transport", message: "The hub's answer was not HTTP.", status: 0)
    }
    if hosted || confinedStatus != nil, http.url?.absoluteString != request.url?.absoluteString {
      throw HubError(
        kind: "execution_error", code: "wrong_endpoint",
        message: "The hub response came from a different endpoint.", status: http.statusCode)
    }
    if let confinedStatus, (200..<300).contains(http.statusCode), http.statusCode != confinedStatus {
      throw HubError(
        kind: "execution_error", code: "unexpected_status",
        message: "Expected HTTP \(confinedStatus) from the hub.", status: http.statusCode)
    }
    guard (200..<300).contains(http.statusCode) else {
      // A proxy or malformed upstream could reflect a one-time credential in an error body.
      if hosted && (path == "v1/enroll" || path.hasSuffix("/phone-status")) {
        throw HubError(
          kind: "request_error", code: "http_\(http.statusCode)",
          message: "The private Hub declined the code request.", status: http.statusCode)
      }
      throw Self.error(from: data, status: http.statusCode)
    }
    return (data, http.statusCode)
  }

  private static func error(from data: Data, status: Int) -> HubError {
    if let envelope = try? JSONCoding.decoder.decode(HubErrorBody.self, from: data) {
      return HubError(
        kind: envelope.error.kind, code: envelope.error.details?.code ?? "http_\(status)",
        message: envelope.error.message, status: status, retryAfterMs: envelope.error.details?.retryAfterMs,
        reason: envelope.error.details?.reason, methods: envelope.error.details?.methods)
    }
    return HubError(
      kind: status >= 500 ? "execution_error" : "request_error", code: "http_\(status)",
      message: "The hub answered HTTP \(status).", status: status)
  }
}

extension HTTPHubAPI: ProjectSyncAPI {
  package func projectUsage() async throws -> ProjectUsageSummary {
    let usage: ProjectUsageSummary = try await send(
      .get, "v1/projects/usage", bearer: try await writerToken(), confinedStatus: 200)
    // An absent limit is no limit; zero is a limit the hub can assign.
    guard
      [
        usage.projectCount, usage.projectLimit ?? 0, usage.storedBytes, usage.storageLimitBytes ?? 0,
        usage.queuedJobs, usage.inFlightJobs, usage.cleanupPending,
      ].allSatisfy({ $0 >= 0 })
    else { throw Self.hostedUnavailable }
    return usage
  }

  package func projectOffer(_ id: UUID) async throws -> ProjectPreviewOffer {
    guard hostedOrigin == baseURL, baseURL.absoluteString == "https://hub.test.b4.run"
    else { throw Self.hostedUnavailable }
    let answer: ProjectPreviewOffer = try await send(
      .get, "v1/projects/\(id.uuidString.lowercased())/preview-offer",
      bearer: try await writerToken(), confinedStatus: 200)
    _ = try answer.policy(for: id, at: Date())
    return answer
  }

  package func consentProject(_ id: UUID, offer: ProjectPreviewOffer) async throws {
    guard hostedOrigin == baseURL, baseURL.absoluteString == "https://hub.test.b4.run"
    else { throw Self.hostedUnavailable }
    _ = try offer.policy(for: id, at: Date())
    struct Consent: Encodable {
      let grantId: UUID
      let treeSha256: String
      let terms: String
      let maxSubmissions: Int
    }
    struct Answer: Decodable {
      let projectId: UUID
      let grantId: UUID
      let treeSha256: String
      let terms: String
      let maxSubmissions: Int
    }
    let result: Answer = try await send(
      .post, "v1/projects/\(id.uuidString.lowercased())/preview-consent",
      body: Consent(
        grantId: offer.grantId, treeSha256: offer.treeSha256, terms: offer.terms,
        maxSubmissions: offer.maxSubmissions), bearer: try await writerToken(), confinedStatus: 200)
    guard result.projectId == id, result.terms == offer.terms, result.treeSha256 == offer.treeSha256,
      result.grantId == offer.grantId, result.maxSubmissions == offer.maxSubmissions
    else { throw Self.hostedUnavailable }
  }

  package func consentProject(_ id: UUID, tree: String) async throws {
    guard let hostedOrigin, hostedOrigin == baseURL, HubURL.hostedOrigin(hostedOrigin.absoluteString) != nil,
      tree.wholeMatch(of: /[0-9a-f]{64}/) != nil
    else { throw Self.hostedUnavailable }
    struct Consent: Encodable {
      let terms: String
      let treeSha256: String
    }
    struct Answer: Decodable {
      let projectId: UUID
      let terms: String
      let treeSha256: String
    }
    let terms = "b4run-us-release-notes-v1"
    let result: Answer = try await send(
      .post, "v1/projects/\(id.uuidString.lowercased())/preview-consent",
      body: Consent(terms: terms, treeSha256: tree), bearer: try await writerToken(), confinedStatus: 200)
    guard result.projectId == id, result.terms == terms, result.treeSha256 == tree else {
      throw Self.hostedUnavailable
    }
  }

  package func hostedPhoneCode(_ id: UUID) async throws -> HostedPhoneCode {
    guard let hostedOrigin, HubURL.hostedOrigin(hostedOrigin.absoluteString) != nil else {
      throw Self.hostedUnavailable
    }
    let answer: HostedPhoneCode = try await send(
      .post, "v1/projects/\(id.uuidString.lowercased())/phone-status", body: EmptyBody(),
      bearer: try await writerToken(), confinedStatus: 200)
    guard answer.isValid(at: Date()) else { throw Self.hostedUnavailable }
    return answer
  }

  // Do not store authenticated snapshots in the shared URL cache. Check both the declared
  // length and the decompressed stream, including error bodies and chunked responses.
  private func projectResponse(_ input: URLRequest, limit: Int) async throws -> (Data, URLResponse) {
    var request = input
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.httpShouldHandleCookies = false
    request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
    let configuration = session.configuration
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    let transport = URLSession(configuration: configuration)
    defer { transport.invalidateAndCancel() }
    let (bytes, response) = try await transport.bytes(
      for: request, delegate: HubIdentityRedirectRefusal.shared)
    guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
    var data = Data()
    for try await byte in bytes {
      if data.count.isMultiple(of: 8192) { try Task.checkCancellation() }
      guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
      data.append(byte)
    }
    return (data, response)
  }

  package func projectBackups(after: UUID?) async throws -> ProjectBackupPage {
    let query = after.map { [URLQueryItem(name: "after", value: $0.uuidString.lowercased())] } ?? []
    return try await send(
      .get, "v1/projects/backups", query: query, bearer: try await writerToken(), confinedStatus: 200)
  }

  package func projectHistory(_ id: UUID, before: Int?) async throws -> ProjectHistoryPage {
    let query = before.map { [URLQueryItem(name: "before", value: String($0))] } ?? []
    return try await send(
      .get, "v1/projects/\(id.uuidString.lowercased())/history", query: query,
      bearer: try await writerToken(), confinedStatus: 200)
  }

  package func projectRevision(_ id: UUID, generation: Int) async throws -> ProjectRevision {
    try await send(
      .get, "v1/projects/\(id.uuidString.lowercased())/revisions/\(generation)", timeout: 120,
      bearer: try await writerToken(), confinedStatus: 200)
  }

  private func writerToken() async throws -> String {
    guard let value = try await token(), !value.isEmpty else {
      throw HubError(kind: "request_error", code: "unauthorized", message: "Sign in to the Hub.", status: 401)
    }
    try Task.checkCancellation()
    return value
  }

  // Confine every response to the original endpoint. A 307 must never replay a source upload.
  package func planProject(_ id: UUID, manifest: ProjectManifest) async throws -> ProjectMissing {
    try await send(
      .post, "v1/projects/\(id.uuidString.lowercased())/plan", body: manifest,
      bearer: try await writerToken(), confinedStatus: 200)
  }

  package func commitProject(_ id: UUID, manifest: ProjectManifest) async throws -> ProjectHead {
    try await send(
      .post, "v1/projects/\(id.uuidString.lowercased())/commit", body: manifest,
      bearer: try await writerToken(), confinedStatus: 200)
  }

  package func projectStatus(_ id: UUID) async throws -> ProjectHead {
    try await send(
      .get, "v1/projects/\(id.uuidString.lowercased())/status", bearer: try await writerToken(),
      confinedStatus: 200)
  }

  package func projectWriter(_ id: UUID) async throws -> ProjectWriter {
    try await send(
      .get, "v1/projects/\(id.uuidString.lowercased())/writer", bearer: try await writerToken(),
      confinedStatus: 200)
  }

  package func handoffProject(
    _ id: UUID, action: ProjectSyncHandoff.Action, request: ProjectTransfer
  ) async throws -> ProjectHead {
    try await send(
      .post, "v1/projects/\(id.uuidString.lowercased())/\(action.rawValue)", body: request,
      bearer: try await writerToken(), confinedStatus: 200)
  }

  package func pauseProject(_ id: UUID, requestID: UUID, writerGeneration: Int) async throws -> ProjectHead {
    guard writerGeneration != 0 else { return try await pauseProject(id, requestID: requestID) }
    struct Pause: Encodable { let requestId: UUID; let writerGeneration: Int }
    return try await send(
      .post, "v1/projects/\(id.uuidString.lowercased())/pause",
      body: Pause(requestId: requestID, writerGeneration: writerGeneration), bearer: try await writerToken(),
      confinedStatus: 200)
  }

  package func pauseProject(_ id: UUID, requestID: UUID) async throws -> ProjectHead {
    try await send(
      .post, "v1/projects/\(id.uuidString.lowercased())/pause",
      body: ["requestId": requestID.uuidString.lowercased()],
      bearer: try await writerToken(), confinedStatus: 200)
  }
}

/// Identity evidence cannot follow redirects, including to another path on the configured host.
/// Per-task delegation also applies when the caller supplies its own URLSession.
final class HubIdentityRedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
  static let shared = HubIdentityRedirectRefusal()

  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
