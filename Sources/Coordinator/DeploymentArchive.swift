import CryptoKit
import Foundation
import WorkspaceProtocol
import zlib

/// A closed, regular-file-only ustar stream for the pilot profile. No subprocess,
/// inherited environment, platform metadata, directory traversal or second read.
enum DeploymentArchive {
  static func encode(_ snapshot: DeploymentPlan.Snapshot) throws -> Data {
    var tar = Data()
    for file in snapshot.pack.files {
      guard let bytes = snapshot.contents[file.path], bytes.count == file.size,
        SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == file.sha256,
        file.path.utf8.count <= 100
      else { throw DeploymentPlan.Invalid.stage }
      var block = [UInt8](repeating: 0, count: 512)
      func put(_ value: String, at offset: Int) {
        block.replaceSubrange(offset..<(offset + value.utf8.count), with: value.utf8)
      }
      put(file.path, at: 0)
      put(file.executable ? "0000755" : "0000644", at: 100)
      put("0000000", at: 108)
      put("0000000", at: 116)
      put(String(format: "%011o", bytes.count), at: 124)
      put("00000000000", at: 136)
      put("        ", at: 148)
      put("0", at: 156)
      put("ustar", at: 257)
      put("00", at: 263)
      let checksum = block.reduce(0) { $0 + Int($1) }
      put(String(format: "%06o", checksum) + "\0 ", at: 148)
      tar.append(contentsOf: block)
      tar.append(bytes)
      tar.append(Data(count: (512 - bytes.count % 512) % 512))
    }
    tar.append(Data(count: 1024))
    return try gzip(tar)
  }

  private static func gzip(_ tar: Data) throws -> Data {
    var stream = z_stream()
    guard
      deflateInit2_(
        &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION,
        Int32(MemoryLayout<z_stream>.size)) == Z_OK
    else { throw DeploymentPlan.Invalid.stage }
    defer { deflateEnd(&stream) }
    var result = Data(count: Int(deflateBound(&stream, uLong(tar.count))))
    let status = tar.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
      result.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
        stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
        stream.avail_in = uInt(input.count)
        stream.next_out = output.bindMemory(to: Bytef.self).baseAddress
        stream.avail_out = uInt(output.count)
        return deflate(&stream, Z_FINISH)
      }
    }
    guard status == Z_STREAM_END, stream.avail_in == 0 else { throw DeploymentPlan.Invalid.stage }
    result.count = Int(stream.total_out)
    return result
  }
}

/// Only a v2 agent with a qualified hosted probe can pass verification.
/// The owner remains responsible for trusting the project code.
struct DeploymentPackage: Sendable {
  let inspection: DeploymentInspection
  let profile: DeploymentProfile
  let marker: UUID
  let paths: [String]
  let archive: Data

  init(snapshot: DeploymentPlan.Snapshot) throws {
    let pack = snapshot.pack
    let contents = snapshot.contents
    guard pack.configGraphs.count == 1, let route = pack.configGraphs.keys.first,
      let profile = DeploymentProfile(rawValue: route)
    else {
      throw WorkspaceError(
        .unsupportedCapability, DeploymentFailure.describe(.unsupportedCapability, method: .deploymentPrepare)
      )
    }
    let tool = profile == .hello ? "greet" : "changelog"
    let toolPath = "src/app/\(route)/tools/\(tool).ts"
    let allowed: Set<String> = [
      ".b4/build/auth.ts", ".b4/build/\(route).ts", ".b4/routes/\(route)/tools.json", "b4.config.ts",
      "langgraph.json", "package.json", "package-lock.json", "src/app/\(route)/index.ts",
      toolPath, "src/auth.ts", "src/thread-access.ts", "tsconfig.json",
    ]
    // Pin the generated auth entry point and the two identity policies.
    // Comments mentioning a token or owner check are insufficient evidence.
    let policy: [String: String] = [
      "src/auth.ts": "44edec0c406fa28e2ee215e2ac01f742586e3b3786b0091623e68e6c49ca9d2f",
      "src/thread-access.ts": "9b77dc5c91e8e57c0a2ff16e8e343d17ad92378926d10eb89c595af9e504f73f",
      ".b4/build/auth.ts": "3145fadd4f71fbf55fdac0cdb83bb78428663dfa6b17410ef61fd7652dae6c38",
    ]
    guard pack.graphs == ["/\(route)#agent": "./.b4/build/\(route).ts:graph"],
      Set(contents.keys) == allowed, pack.files.allSatisfy({ !$0.executable }),
      let source = contents[toolPath].flatMap({ String(data: $0, encoding: .utf8) }),
      let match = source.firstMatch(of: #/marker\s*:\s*"([a-fA-F0-9-]{36})"/#),
      let marker = UUID(uuidString: String(match.1)),
      policy.allSatisfy({ path, digest in
        pack.files.contains(where: { $0.path == path && $0.sha256 == digest })
      }),
      let lock = contents["package-lock.json"],
      let parsed = try? JSONSerialization.jsonObject(with: lock) as? [String: Any],
      parsed["lockfileVersion"] as? Int == 3,
      let packages = parsed["packages"] as? [String: [String: Any]],
      packages[""] != nil, packages.count > 1,
      packages.allSatisfy({ key, value in
        if key.isEmpty { return true }
        guard let link = value["resolved"] as? String, let url = URL(string: link),
          url.scheme == "https", url.host == "registry.npmjs.org", url.user == nil, url.password == nil,
          url.port == nil, value["integrity"] is String
        else { return false }
        return true
      })
    else {
      throw WorkspaceError(
        .unsupportedCapability, DeploymentFailure.describe(.unsupportedCapability, method: .deploymentPrepare)
      )
    }
    self.profile = profile
    self.marker = marker
    paths = pack.files.map(\.path)
    inspection = DeploymentInspection(
      graphs: pack.graphs.keys.sorted(), fileCount: paths.count, treeSha256: pack.treeSha256,
      recipeSha256: pack.recipeSha256, stageSha256: pack.stageSha256)
    archive = try DeploymentArchive.encode(snapshot)
  }

  @concurrent static func load(_ params: DeploymentInspect.Params) async throws -> DeploymentPackage {
    guard
      [params.stage, params.report].allSatisfy({
        $0.hasPrefix("/") && $0.utf8.count <= 4096 && $0.rangeOfCharacter(from: .controlCharacters) == nil
      })
    else { throw WorkspaceError(.protocolInvalid, "Choose local package and report paths.") }
    do {
      let snapshot = try DeploymentPlan.capture(
        stage: URL(filePath: params.stage), report: URL(filePath: params.report))
      return try DeploymentPackage(snapshot: snapshot)
    } catch let error as WorkspaceError {
      throw error
    } catch {
      throw WorkspaceError(.protocolInvalid, "Review the original package and report again.")
    }
  }
}
