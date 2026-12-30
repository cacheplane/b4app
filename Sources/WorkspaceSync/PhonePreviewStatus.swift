import Foundation
import Observation
import WorkspaceProtocol

/// One short-lived, read-only grant for one project. Independent of device enrollment,
/// the account mirror and the Mac relay. No persistence or refresh in the background.
@MainActor
@Observable
public final class PhonePreviewStatus {
  public struct Summary: Decodable, Sendable, Equatable {
    public enum State: String, Decodable, Sendable {
      case disabled, queued, building, submitting, unconfirmed, failed, ready, superseded, removing, removed
    }

    public let projectId: UUID
    public let generation: Int
    public let previewState: State
    public let observedAt: Date
    public let expiresAt: Date
  }

  /// Server bodies, credentials and transport errors must never be shown or logged.
  public enum Issue: Error, Sendable {
    case invalidCode, expired, unavailable, invalidResponse
  }

  public private(set) var summary: Summary?
  public private(set) var issue: Issue?
  public private(set) var checking = false

  private let endpoint: URL
  private let configuration: URLSessionConfiguration
  private let instant: () -> ContinuousClock.Instant
  @ObservationIgnored private var observed: ContinuousClock.Instant?
  @ObservationIgnored private var deadline: ContinuousClock.Instant?
  @ObservationIgnored private var grant: HostedCodeReference?
  @ObservationIgnored private var expiry: Task<Void, Never>?
  @ObservationIgnored private var sequence = 0
  @ObservationIgnored private var request: Task<Result<Summary, Issue>, Never>?

  public convenience init?(origin: String) {
    self.init(origin: origin, configuration: .ephemeral)
  }

  init?(
    origin: String, configuration: URLSessionConfiguration,
    instant: @escaping () -> ContinuousClock.Instant = { .now }
  ) {
    guard let url = HubURL.hostedOrigin(origin) else { return nil }
    self.instant = instant
    endpoint = url.appendingPathComponent("v1/phone/status")
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForResource = 15
    self.configuration = configuration
  }

  public func forget() {
    sequence += 1
    request?.cancel()
    request = nil
    expiry?.cancel()
    expiry = nil
    observed = nil
    deadline = nil
    grant?.erase()
    grant = nil
    checking = false
    summary = nil
    issue = nil
  }

  /// A device clock behind the service must never display an observation from the future.
  /// The continuous clock keeps aging the last observation even across sleep or a clock rollback.
  public func observationAge(at now: Date = .now) -> Int? {
    guard let summary, let observed else { return nil }
    let elapsed = observed.duration(to: instant()).components.seconds
    return max(0, Int(elapsed), Int(now.timeIntervalSince(summary.observedAt)))
  }

  public func expire(at now: Date = .now) {
    guard let summary, let deadline, summary.expiresAt <= now || instant() >= deadline else { return }
    forget()
    issue = .expired
  }

  /// Take and clear the secure field synchronously. Never capture its text in an async task.
  public func open(_ take: () -> String) async {
    forget()
    guard let reference = Self.reference(for: take()) else {
      issue = .invalidCode
      return
    }
    grant = reference
    await refresh()
  }

  private static func reference(for value: String) -> HostedCodeReference? {
    guard HostedPhoneCode.accepts(value) else { return nil }
    return HostedCodeReference(value, expiresAt: Date.now.addingTimeInterval(900))
  }

  public func refresh() async {
    expire()
    guard let grant, !checking else { return }
    guard !Task.isCancelled else { forget(); return }
    checking = true
    let current = sequence
    let task = Task { [endpoint, configuration] in
      await Self.fetch(endpoint, configuration: configuration, grant: grant)
    }
    request = task
    let result = await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    expire()
    // A cancelled request must never repopulate a forgotten or replaced grant.
    guard current == sequence else { return }
    guard !Task.isCancelled else { forget(); return }
    request = nil
    checking = false
    switch result {
    case .failure(let failure):
      if failure != .unavailable || summary == nil { forget() }
      issue = failure
    case .success(let next):
      let now = Date.now
      guard next.expiresAt > now else {
        forget()
        issue = .expired
        return
      }
      guard next.generation > 0, abs(next.observedAt.timeIntervalSince(now)) <= 60,
        next.expiresAt > next.observedAt, next.expiresAt.timeIntervalSince(next.observedAt) <= 900,
        summary.map({
          $0.projectId == next.projectId && $0.expiresAt == next.expiresAt
            && $0.observedAt <= next.observedAt && $0.generation <= next.generation
        }) ?? true
      else {
        forget()
        issue = .invalidResponse
        return
      }
      let received = instant()
      if next.observedAt != summary?.observedAt {
        observed = received - .seconds(max(0, now.timeIntervalSince(next.observedAt)))
      }
      if expiry == nil {
        // A slow device clock must never extend the service's remaining lifetime.
        let end = next.expiresAt
        let remaining = min(end.timeIntervalSince(now), end.timeIntervalSince(next.observedAt))
        let limit = received + .seconds(remaining)
        deadline = limit
        expiry = Task { [weak self] in
          try? await Task.sleep(until: limit, clock: .continuous)
          guard !Task.isCancelled, self?.sequence == current else { return }
          self?.expire(at: end)
        }
      }
      summary = next
      issue = nil
    }
  }

  private static func authorizedRequest(_ url: URL, grant: HostedCodeReference) -> URLRequest? {
    guard let code = grant.read() else { return nil }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
    request.httpShouldHandleCookies = false
    request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Bearer \(code)", forHTTPHeaderField: "Authorization")
    return request
  }

  private static func fetch(
    _ url: URL, configuration: URLSessionConfiguration, grant: HostedCodeReference
  ) async -> Result<Summary, Issue> {
    guard !Task.isCancelled, let request = authorizedRequest(url, grant: grant) else {
      return .failure(.expired)
    }
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    do {
      let (bytes, response) = try await session.bytes(
        for: request, delegate: HubIdentityRedirectRefusal.shared)
      guard let http = response as? HTTPURLResponse, http.url == url else {
        return .failure(.invalidResponse)
      }
      switch http.statusCode {
      case 401, 403, 404, 410: return .failure(.expired)
      case 429, 500...599: return .failure(.unavailable)
      case 200: break
      default: return .failure(.invalidResponse)
      }
      var data = Data()
      for try await byte in bytes {
        guard data.count < 1024 else { return .failure(.invalidResponse) }
        data.append(byte)
      }
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .secondsSince1970
      guard let value = try? decoder.decode(Summary.self, from: data) else {
        return .failure(.invalidResponse)
      }
      return .success(value)
    } catch {
      return .failure(.unavailable)
    }
  }
}
