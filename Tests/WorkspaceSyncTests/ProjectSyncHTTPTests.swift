import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceSync

struct ProjectSyncHTTPTests {
  @Test func listBackupsWithAnExclusiveCursor() async throws {
    let host = "project-\(UUID().uuidString.lowercased()).test"
    let session = StubProtocol.session()
    defer { session.invalidateAndCancel(); StubProtocol.unregister(host: host) }
    let recorder = Recorder()
    StubProtocol.register(host: host) { captured in
      recorder.add(captured)
      return .json(200, #"{"backups":[],"nextAfter":null}"#)
    }
    let api = HTTPHubAPI(
      baseURL: URL(string: "https://\(host)/dev")!, token: { "reader" }, session: session)
    let id = UUID()
    let page = try await api.projectBackups(after: id)
    #expect(page.backups.isEmpty)
    let request = try #require(recorder.all.first?.request)
    #expect(request.url?.path == "/dev/v1/projects/backups")
    #expect(request.url?.query == "after=\(id.uuidString.lowercased())")
    #expect(request.httpMethod == "GET")
  }

  @Test func historyAndRestoreUseConfinedUncachedReads() async throws {
    let host = "project-\(UUID().uuidString.lowercased()).test"
    let session = StubProtocol.session()
    defer { session.invalidateAndCancel(); StubProtocol.unregister(host: host) }
    let recorder = Recorder()
    let hash = String(repeating: "a", count: 64)
    StubProtocol.register(host: host) { captured in
      recorder.add(captured)
      if captured.request.url?.lastPathComponent == "history" {
        return .json(
          200,
          #"{"revisions":[{"generation":7,"treeSha256":"\#(hash)","fileCount":1,"byteCount":5,"createdAt":"2026-12-28T10:00:00Z","previewState":"disabled"}],"nextBefore":7}"#
        )
      }
      return .json(
        200,
        #"{"generation":7,"treeSha256":"\#(hash)","files":[{"path":"package.json","size":5,"sha256":"\#(hash)","executable":false}],"blobs":{"\#(hash)":"aGVsbG8="}}"#
      )
    }
    let sequence = TokenSequence(["reader", "rotated", "fresh", nil])
    let api = HTTPHubAPI(
      baseURL: URL(string: "https://\(host)/local/")!, token: { sequence.next() }, session: session)
    let id = UUID()
    let page = try await api.projectHistory(id, before: nil)
    #expect(page.revisions.map(\.generation) == [7])
    _ = try await api.projectHistory(id, before: page.nextBefore)
    let revision = try await api.projectRevision(id, generation: 7)
    #expect(revision.files.first?.path == "package.json")
    #expect(revision.blobs[hash] == Data("hello".utf8))
    await #expect(throws: HubError.self) { _ = try await api.projectRevision(id, generation: 7) }
    let sent = recorder.all
    let prefix = "https://\(host)/local/v1/projects/\(id.uuidString.lowercased())/"
    #expect(
      sent.map { $0.request.url?.absoluteString }
        == ["history", "history?before=7", "revisions/7"].map { prefix + $0 })
    #expect(
      sent.map { $0.request.value(forHTTPHeaderField: "Authorization") } == [
        "Bearer reader", "Bearer rotated", "Bearer fresh",
      ])
    #expect(
      sent.allSatisfy {
        $0.request.httpMethod == "GET" && $0.body.isEmpty
          && $0.request.value(forHTTPHeaderField: "Cache-Control") == "no-store"
      })
  }

  @Test func refusesOversizedMetadata() async throws {
    let host = "project-\(UUID().uuidString.lowercased()).test"
    let session = StubProtocol.session()
    defer { session.invalidateAndCancel(); StubProtocol.unregister(host: host) }
    let recorder = Recorder()
    StubProtocol.register(host: host) { captured in
      recorder.add(captured)
      return .json(200, #"{"revisions":[]}"# + String(repeating: " ", count: 128 * 1024))
    }
    let api = HTTPHubAPI(baseURL: URL(string: "https://\(host)")!, token: { "reader" }, session: session)
    await #expect(throws: HubError.self) { _ = try await api.projectHistory(UUID(), before: nil) }
    #expect(recorder.all.count == 1)
  }

  @Test func restoreNeverFollowsAnHTTPRedirect() async throws {
    let id = UUID()
    let peer = try await IdentityRedirectPeer.start(
      path: "v1/projects/\(id.uuidString.lowercased())/revisions/7")
    let session = URLSession(configuration: .ephemeral)
    let api = HTTPHubAPI(baseURL: peer.baseURL, token: { "reader" }, session: session)
    let refusal = await #expect(throws: HubError.self) {
      _ = try await api.projectRevision(id, generation: 7)
    }
    session.invalidateAndCancel()
    let result = await peer.stop()
    #expect(refusal?.status == 302)
    #expect(result.sourceVisits == 1 && result.sourceGETAndPathMatch)
    #expect(result.destinationVisits == 0)
    #expect(result.cleanupSucceeded)
  }

  @Test func rejectsProjectReceiptFromAnotherEndpoint() async throws {
    let host = "project-\(UUID().uuidString.lowercased()).test"
    let session = StubProtocol.session()
    defer { session.invalidateAndCancel(); StubProtocol.unregister(host: host) }
    StubProtocol.register(host: host) { _ in
      var reply = StubProtocol.Reply.json(
        200, #"{"generation":1,"treeSha256":"ignored","previewState":"disabled"}"#)
      reply.responseURL = URL(string: "https://\(host)/wrong")
      return reply
    }
    let api = HTTPHubAPI(
      baseURL: URL(string: "https://\(host)")!, token: { "fixture" }, session: session)
    await #expect(throws: HubError.self) { _ = try await api.projectStatus(UUID()) }
  }

  @Test func onlyCommitSendsSourceAndIdentityIsReadPerRequest() async throws {
    let host = "project-\(UUID().uuidString.lowercased()).test"
    let session = StubProtocol.session()
    defer { session.invalidateAndCancel(); StubProtocol.unregister(host: host) }
    let recorder = Recorder()
    let hash = String(repeating: "a", count: 64)
    StubProtocol.register(host: host) { captured in
      recorder.add(captured)
      if captured.request.url?.lastPathComponent == "plan" {
        return .json(200, #"{"missing":["\#(hash)"]}"#)
      }
      return .json(200, #"{"generation":1,"treeSha256":"\#(hash)","previewState":"disabled"}"#)
    }
    let sequence = TokenSequence(["first", "second", "third", "fourth", nil])
    let api = HTTPHubAPI(
      baseURL: URL(string: "https://\(host)/dev")!, token: { sequence.next() }, session: session)
    let id = UUID()
    let path = "/dev/v1/projects/\(id.uuidString.lowercased())/"
    var manifest = ProjectManifest(
      id: UUID(), generation: 0, tree: hash,
      files: [
        .init(path: "b4.config.ts", sha256: hash, size: 5, executable: false)
      ], preview: false)
    let response = try await api.planProject(id, manifest: manifest)
    #expect(response.missing == [hash])
    manifest.blobs = [hash: Data("hello".utf8)]
    _ = try await api.commitProject(id, manifest: manifest)
    _ = try await api.projectStatus(id)
    let pause = UUID()
    _ = try await api.pauseProject(id, requestID: pause)
    await #expect(throws: HubError.self) { _ = try await api.commitProject(id, manifest: manifest) }
    let sent = recorder.all
    try #require(sent.count == 4)
    #expect(
      sent.map { $0.request.value(forHTTPHeaderField: "Authorization") } == [
        "Bearer first", "Bearer second", "Bearer third", "Bearer fourth",
      ])
    #expect(sent.map { $0.request.url?.path } == ["plan", "commit", "status", "pause"].map { path + $0 })
    #expect(sent.map { $0.request.httpMethod } == ["POST", "POST", "GET", "POST"])
    #expect(sent.allSatisfy { $0.request.value(forHTTPHeaderField: "B4-Protocol") == "2" })
    let plan = try JSONCoding.decoder.decode(JSONValue.self, from: sent[0].body)
    #expect(plan["blobs"] == nil)
    #expect(plan["preview"] == false)
    #expect(plan["treeSha256"]?.stringValue == hash)
    let commit = try JSONCoding.decoder.decode(JSONValue.self, from: sent[1].body)
    #expect(commit["blobs"]?[hash] == "aGVsbG8=")
    #expect(commit["requestId"] == plan["requestId"])
    #expect(sent[2].body.isEmpty)
    let request = try JSONCoding.decoder.decode([String: String].self, from: sent[3].body)
    #expect(request == ["requestId": pause.uuidString.lowercased()])
  }
}
