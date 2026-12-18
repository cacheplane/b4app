import Foundation
import Testing
import WorkspaceProtocol

@testable import CodexAdapter

struct CodexSessionDiscoveryTests {
  private func scan(_ mode: String, log: String = "") async throws -> NativeSessionPage {
    var env = ProcessInfo.processInfo.environment
    env["FAKE_CODEX_DISCOVERY"] = mode
    env["FAKE_CODEX_PARAMS"] = log
    let adapter = CodexAdapter(
      connectionId: "c", executablePath: fakeCodexPath(), environment: env, clientVersion: "test")
    do {
      let page = try await adapter.discoverSessions(expectedScope: "owner@example.com")
      await adapter.dispose()
      return page
    } catch {
      await adapter.dispose()
      throw error
    }
  }

  @Test func onlyIndexedRootMetadataSurvivesPaging() async throws {
    let log = NSTemporaryDirectory() + UUID().uuidString
    defer { try? FileManager.default.removeItem(atPath: log) }
    let page = try await scan("paged", log: log)
    #expect(page.items.map(\.nativeSessionId) == ["external_1", "external_2", "external_3"])
    #expect(page.items.map(\.busy) == [false, true, false])
    #expect(page.items.first?.name == "Project")
    #expect(page.items.first?.updatedAt == Timestamp.string(from: Date(timeIntervalSince1970: 1700000001)))
    #expect(page.skipped == 2)
    #expect(!page.limited)
    #expect(!String(describing: page).contains("SECRET_SENTINEL"))
    let records = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n").map {
      try JSONCoding.decoder.decode(JSONValue.self, from: Data($0.utf8))
    }
    let methods = records.compactMap { $0["method"]?.stringValue }
    #expect(
      methods.filter { $0 != "initialize" && $0 != "initialized" } == [
        "account/read", "thread/list", "thread/list", "account/read",
      ])
    let params = records.filter { $0["method"] == "thread/list" }.compactMap { $0["params"] }
    #expect(params.count == 2)
    #expect(
      params.allSatisfy { $0["useStateDbOnly"] == true && $0["archived"] == false && $0["limit"] == 50 })
    #expect(params.last?["cursor"] == "opaque")
  }

  @Test(arguments: ["badPage", "repeated", "badCursor", "lateFailure", "changed", "unsupported", "handshake"])
  func failsClosed(_ mode: String) async throws {
    let error = await #expect(throws: WorkspaceError.self) { try await scan(mode) }
    #expect(!String(describing: error).contains("SECRET_SENTINEL"))
    if mode == "changed" { #expect(error?.code == .identityChanged) }
    if mode == "unsupported" { #expect(error?.code == .unsupportedCapability) }
  }

  @Test func downgradedExecutableNeverStartsAnIndexReader() async throws {
    let log = NSTemporaryDirectory() + UUID().uuidString
    defer { try? FileManager.default.removeItem(atPath: log) }
    let error = await #expect(throws: WorkspaceError.self) { try await scan("old", log: log) }
    #expect(error?.code == .incompatibleVersion)
    #expect(!FileManager.default.fileExists(atPath: log))
  }

  @Test func differentFolderBytesAreAmbiguous() async throws {
    let page = try await scan("unicode")
    #expect(page.items.first?.ambiguous == true)
  }

  @Test func repeatedRowsKeepPositiveEvidence() async throws {
    let page = try await scan("conflicts")
    #expect(page.items.first?.busy == true)
    #expect(page.items.last?.ambiguous == true)
  }

  @Test func cancellationStopsAnUnresponsiveReader() async throws {
    let log = NSTemporaryDirectory() + UUID().uuidString
    defer { try? FileManager.default.removeItem(atPath: log) }
    let task = Task { try await scan("stall", log: log) }
    let deadline = ContinuousClock.now + .seconds(15)
    while (try? String(contentsOfFile: log, encoding: .utf8).contains("thread/list")) != true {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(20))
    }
    let start = ContinuousClock.now
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(start.duration(to: .now) < .seconds(4))
  }

  @Test func overflowStillChecksTheRestOfTheReceivedPage() async throws {
    let page = try await scan("overflow")
    #expect(page.items.count == 100 && page.limited)
    #expect(page.items.first { $0.nativeSessionId == "external_1" }?.busy == true)
    #expect(page.items.first { $0.nativeSessionId == "external_2" }?.ambiguous == true)
    #expect(!page.items.contains { $0.nativeSessionId == "external_101" })
  }

  @Test func limitsSparsePagesAndFullResults() async throws {
    let sparse = try await scan("sparse")
    #expect(sparse.limited && sparse.items.count == 4)
    let full = try await scan("full")
    #expect(full.limited && full.items.count == 100)
  }
}
