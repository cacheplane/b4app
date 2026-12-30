import Foundation
import Testing

@testable import WorkspaceSync

private struct StatusFixture: Sendable {
  let host =
    String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(10))
    + ".execute-api.us-east-2.amazonaws.com"
  let code = "b4s_" + String(repeating: "a", count: 43)
  let id = UUID()
  let now = Int(Date.now.timeIntervalSince1970)

  func reply(
    id: UUID? = nil, generation: Int = 2, state: String = "queued", observed: Int = 0, expiry: Int = 600
  ) -> StubProtocol.Reply {
    .json(
      200,
      """
      {"projectId":"\((id ?? self.id).uuidString)","generation":\(generation),"previewState":"\(state)",
       "observedAt":\(now + observed),"expiresAt":\(now + expiry)}
      """)
  }

  @MainActor func client(
    instant: @escaping () -> ContinuousClock.Instant = { .now }
  ) throws -> PhonePreviewStatus {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    return try #require(
      PhonePreviewStatus(origin: "https://\(host)", configuration: configuration, instant: instant))
  }
}

@MainActor
struct PhonePreviewStatusTests {
  @Test func sleepAndClockChangesCannotRenewTheObservationOrGrant() async throws {
    let f = StatusFixture()
    defer { StubProtocol.unregister(host: f.host) }
    let count = Counter()
    StubProtocol.register(host: f.host) { _ in
      count.increment()
      return f.reply(observed: 30, expiry: 150)
    }
    var instant = ContinuousClock.now
    let status = try f.client { instant }
    await status.open { f.code }
    let summary = try #require(status.summary)
    #expect(status.observationAge(at: summary.observedAt.addingTimeInterval(-30)) == 0)
    instant += .seconds(65)
    #expect(status.observationAge(at: summary.observedAt.addingTimeInterval(-500)) == 65)
    #expect(status.observationAge(at: summary.observedAt.addingTimeInterval(75)) == 75)
    instant += .seconds(55)
    // On resume the timer might not have run and the device clock can still be behind.
    await status.refresh()
    #expect(count.value == 1)
    #expect(status.summary == nil)
    #expect(status.observationAge() == nil)
    #expect(status.issue == .expired)
  }

  @Test func generationMayAdvanceButAnOfflineRetryCannotRenewExpiry() async throws {
    let f = StatusFixture()
    defer { StubProtocol.unregister(host: f.host) }
    var instant = ContinuousClock.now
    let status = try f.client { instant }
    StubProtocol.register(host: f.host) { _ in f.reply(state: "failed", observed: -40) }
    await status.open { f.code }
    try #require(status.summary?.previewState == .failed)
    instant += .seconds(10)
    StubProtocol.register(host: f.host) { _ in f.reply(generation: 3, state: "disabled", observed: 30) }
    await status.refresh()
    let next = try #require(status.summary)
    #expect(next.generation == 3)
    #expect(next.previewState == .disabled)
    #expect(status.observationAge(at: next.observedAt) == 0)
    instant += .seconds(70)
    await status.refresh()
    #expect(status.observationAge(at: next.observedAt) == 70)
    StubProtocol.register(host: f.host) { _ in .json(429, "") }
    await status.refresh()
    #expect(status.summary == next)
    #expect(status.observationAge(at: next.observedAt) == 70)
    #expect(status.issue == .unavailable)
    instant += .seconds(520)
    status.expire()
    #expect(status.issue == .expired)
    #expect(status.summary == nil)
  }

  @Test func hostedCodeAndOriginAreCheckedBeforeSendingAnything() async throws {
    let f = StatusFixture()
    defer { StubProtocol.unregister(host: f.host) }
    let recorder = Recorder()
    StubProtocol.register(host: f.host) { request in
      recorder.add(request)
      return f.reply()
    }
    for origin in ["https://hub.test.b4.run", "https://preview.test.b4.run"] {
      #expect(PhonePreviewStatus(origin: origin) != nil)
    }
    for origin in [
      "", "https://example.org", "http://\(f.host)", "https://\(f.host)/v1", "https://hub.test.b4.run/",
      "https://hub.test.b4.run.evil.example", "https://hub.test.b4.run?token=x",
    ] {
      #expect(PhonePreviewStatus(origin: origin) == nil)
    }
    let status = try f.client()
    for code in ["", "b4s_", "https://example.org/#\(f.code)", "\(f.code)\n", "BCDFGHJK"] {
      await status.open { code }
      #expect(status.issue == .invalidCode)
    }
    #expect(recorder.all.isEmpty)
    await status.open { f.code }
    let summary = try #require(status.summary)
    #expect(summary.projectId == f.id)
    #expect(summary.previewState == .queued)
    #expect(summary.observedAt.timeIntervalSince1970 == TimeInterval(f.now))
    #expect(recorder.all.count == 1)
    let request = try #require(recorder.all.first)
    #expect(request.request.url?.absoluteString == "https://\(f.host)/v1/phone/status")
    #expect(request.request.httpMethod == "GET")
    #expect(request.request.value(forHTTPHeaderField: "Authorization") == "Bearer \(f.code)")
    #expect(request.request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
    #expect(request.request.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(request.body.isEmpty)
  }

  @Test func offlineRetainsOriginalObservationUntilExpiry() async throws {
    let f = StatusFixture()
    defer { StubProtocol.unregister(host: f.host) }
    let status = try f.client()
    StubProtocol.register(host: f.host) { _ in f.reply(observed: -30) }
    await status.open { f.code }
    let first = try #require(status.summary)
    StubProtocol.register(host: f.host) { _ in
      .init(status: 0, body: Data(), error: URLError(.notConnectedToInternet))
    }
    await status.refresh()
    #expect(status.summary == first)
    #expect(status.issue == .unavailable)
    StubProtocol.register(host: f.host) { _ in f.reply(state: "ready") }
    await status.refresh()
    #expect(status.summary?.previewState == .ready)
    #expect(status.issue == nil)
    StubProtocol.register(host: f.host) { _ in .json(503, "maintenance") }
    await status.refresh()
    #expect(status.summary?.previewState == .ready)
    #expect(status.issue == .unavailable)
    status.expire(at: first.expiresAt)
    await status.refresh()
    #expect(status.summary == nil)
    #expect(status.issue == .expired)
  }

  @Test(arguments: [401, 403, 404, 410])
  func revokedGrantClearsCodeAndSummary(_ response: Int) async throws {
    let f = StatusFixture()
    defer { StubProtocol.unregister(host: f.host) }
    let status = try f.client()
    StubProtocol.register(host: f.host) { _ in f.reply() }
    await status.open { f.code }
    try #require(status.summary != nil)
    let count = Counter()
    StubProtocol.register(host: f.host) { _ in
      count.increment()
      return .json(response, "private server error")
    }
    await status.refresh()
    await status.refresh()
    #expect(count.value == 1)
    #expect(status.summary == nil)
    #expect(status.issue == .expired)
  }

  @Test func invalidAndStaleRepliesCannotReplaceStatus() async throws {
    let f = StatusFixture()
    defer { StubProtocol.unregister(host: f.host) }
    let status = try f.client()
    var wrongURL = f.reply()
    wrongURL.responseURL = URL(string: "https://\(f.host)/v1/changes")
    for reply in [
      f.reply(id: UUID()), f.reply(generation: 1), f.reply(state: "unknown"),
      f.reply(observed: -10), f.reply(observed: 120), f.reply(expiry: 601), f.reply(expiry: 901),
      wrongURL, .json(302, ""), .json(200, "{}"), .json(200, String(repeating: "x", count: 1025)),
    ] {
      StubProtocol.register(host: f.host) { _ in f.reply() }
      await status.open { f.code }
      try #require(status.summary != nil)
      StubProtocol.register(host: f.host) { _ in reply }
      await status.refresh()
      #expect(status.summary == nil)
      #expect(status.issue == .invalidResponse)
    }
  }

  @Test func cancellationAndInvalidRepliesDiscardTheGrant() async throws {
    let f = StatusFixture()
    defer { StubProtocol.unregister(host: f.host) }
    let status = try f.client()
    let count = Counter()
    StubProtocol.register(host: f.host) { _ in
      count.increment()
      return f.reply()
    }
    await status.open { f.code }
    let cancelled = Task { await status.refresh() }
    cancelled.cancel()
    await cancelled.value
    #expect(status.summary == nil)
    await status.refresh()
    #expect(count.value == 1)
    StubProtocol.register(host: f.host) { _ in
      count.increment()
      return .json(200, "{}")
    }
    await status.open { f.code }
    #expect(status.issue == .invalidResponse)
    await status.refresh()
    #expect(count.value == 2)
  }

  @Test func forgetAndSwitchNeverReuseLastProjectOffline() async throws {
    let f = StatusFixture()
    defer { StubProtocol.unregister(host: f.host) }
    let status = try f.client()
    StubProtocol.register(host: f.host) { _ in f.reply(state: "disabled") }
    await status.open { f.code }
    #expect(status.summary?.previewState == .disabled)
    status.forget()
    await status.refresh()
    #expect(status.summary == nil)
    #expect(status.issue == nil)
    await status.open { f.code }
    StubProtocol.register(host: f.host) { _ in .json(503, "") }
    await status.open { "b4s_" + String(repeating: "b", count: 43) }
    #expect(status.summary == nil)
    #expect(status.issue == .unavailable)
  }
}
