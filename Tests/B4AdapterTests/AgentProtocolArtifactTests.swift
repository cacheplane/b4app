import CryptoKit
import Foundation
import Testing

@testable import B4Adapter

/// Compare the imported schema and corpus with the SDK pinned by the runtime integration suite.
@Suite struct AgentProtocolArtifactTests {
  @Test func schemaAndCorpusMatchTheRecordedSDKPack() throws {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures/agent-protocol")

    func digest(_ bytes: Data) -> AgentProtocol.Value {
      .string(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
    }

    let decoder = JSONDecoder()
    let bytes = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
    let manifest = try decoder.decode(AgentProtocol.Value.self, from: bytes)
    let name = "sdk-agent-protocol-artifact-manifest.json"
    let record = try Data(contentsOf: folder.appendingPathComponent(name))
    let pack = try decoder.decode(AgentProtocol.Value.self, from: record)
    #expect(manifest["artifactManifest"]?["filename"] == .string(name))
    #expect(manifest["artifactManifest"]?["sha256"] == digest(record))
    #expect(pack["status"] == .string("PUBLISHED_NPM"))
    let lockFile = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("B4Runtime/package-lock.json")
    let lock = try decoder.decode(AgentProtocol.Value.self, from: Data(contentsOf: lockFile))
    let sdk = try #require(lock["packages"]?["node_modules/@b4run/sdk"])
    #expect(sdk["version"] == pack["version"])
    #expect(sdk["integrity"] == pack["npmIntegrity"])
    #expect(sdk["resolved"] == pack["tarballUrl"])
    #expect(pack["package"] == .string("@b4run/sdk"))
    #expect(pack["package"] == manifest["package"]?["name"])
    #expect(pack["version"] == manifest["package"]?["version"])
    #expect(pack["packSourceCommit"] == manifest["package"]?["sourceRevision"])
    #expect(pack["tarballSha256"] == manifest["package"]?["sha256"])

    guard case .array(let files) = manifest["files"], case .array(let members) = pack["files"] else {
      Issue.record("Missing SDK member inventory")
      return
    }
    #expect(files.count == 2 && members.count == 2)
    for file in ["agent-protocol.schema.json", "agent-protocol.fixtures.json"] {
      let path = AgentProtocol.Value.string("package/dist/" + file)
      let entry = try #require(files.first { $0["path"] == .string(file) })
      let member = try #require(members.first { $0["path"] == path })
      let data = try Data(contentsOf: folder.appendingPathComponent(file))
      #expect(entry["packageMember"] == path)
      for item in [entry, member] {
        #expect(item["sha256"] == digest(data))
        #expect(item["bytes"] == .integer(Int64(data.count)))
      }
      let document = try decoder.decode(AgentProtocol.Value.self, from: data)
      #expect(document["manifest"] == manifest["source"])
      #expect(document["corrections"] == manifest["corrections"])
      #expect(document["nativeSource"] == manifest["nativeSource"])
    }
  }
}
