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
        let parts = pathParts(file.path)
      else { throw DeploymentPlan.Invalid.stage }
      var block = [UInt8](repeating: 0, count: 512)
      func put(_ value: String, at offset: Int) {
        block.replaceSubrange(offset..<(offset + value.utf8.count), with: value.utf8)
      }
      put(parts.name, at: 0)
      put(parts.prefix, at: 345)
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

  // POSIX ustar joins prefix and name with one slash. Never truncate a
  // component or introduce an extra archive entry for path metadata.
  private static func pathParts(_ path: String) -> (prefix: String, name: String)? {
    if path.utf8.count <= 100 { return ("", path) }
    for slash in path.indices where path[slash] == "/" {
      let prefix = path[..<slash]
      if prefix.utf8.count > 155 { break }
      let name = path[path.index(after: slash)...]
      if name.utf8.count <= 100 { return (String(prefix), String(name)) }
    }
    return nil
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

/// The v2 packer evaluates the owner's trusted code. Here we check the
/// artifact without importing it. Only reviewed synthetic routes get a run.
struct DeploymentPackage: Sendable {
  let inspection: DeploymentInspection
  let profile: DeploymentProfile
  let graphs: [DeploymentGraph]
  let markers: [String: UUID]
  let paths: [String]
  let archive: Data

  private static let unsupported = WorkspaceError(
    .unsupportedCapability, DeploymentFailure.describe(.unsupportedCapability, method: .deploymentPrepare))

  init(snapshot: DeploymentPlan.Snapshot) throws {
    let pack = snapshot.pack
    let contents = snapshot.contents
    let hashes = Dictionary(uniqueKeysWithValues: pack.files.map { ($0.path, $0.sha256) })
    guard pack.isV2, contents.count == pack.files.count,
      hashes["src/auth.ts"] == "44edec0c406fa28e2ee215e2ac01f742586e3b3786b0091623e68e6c49ca9d2f",
      hashes["src/thread-access.ts"] == "9b77dc5c91e8e57c0a2ff16e8e343d17ad92378926d10eb89c595af9e504f73f",
      hashes[".b4/build/auth.ts"] == "3145fadd4f71fbf55fdac0cdb83bb78428663dfa6b17410ef61fd7652dae6c38",
      pack.files.allSatisfy({ !$0.executable && Self.safeFile($0.path, bytes: contents[$0.path]) }),
      Self.standaloneNpm(contents)
    else { throw Self.unsupported }

    // The decoder enforces unique exports. Join by entry, never by the
    // flattened slug (which loses slash vs hyphen) or alphabetical position.
    let hosts = Dictionary(uniqueKeysWithValues: pack.configGraphs.map { ($1, $0) })
    let sources = try Self.routeSources(contents)
    guard sources.count == pack.graphs.count else { throw Self.unsupported }
    var markers: [String: UUID] = [:]
    var graphs: [DeploymentGraph] = []
    for route in pack.graphs.keys.sorted() {
      guard let entry = pack.graphs[route], let host = hosts[entry], let source = sources[route],
        let wrapper = contents[String(entry.dropFirst(2).dropLast(":graph".count))],
        wrapper == Self.entry(route: route, source: source)
      else { throw Self.unsupported }
      let probe = try Self.probe(route: route, source: source, contents: contents, hashes: hashes)
      if let probe { markers[route] = probe.marker }
      graphs.append(.init(route: route, graphID: host, probe: probe?.profile))
    }
    self.graphs = graphs
    self.markers = markers
    profile = graphs.count == 1 ? graphs[0].probe ?? .project : .project
    paths = pack.files.map(\.path)
    inspection = DeploymentInspection(
      graphs: graphs.map(\.route), fileCount: paths.count, treeSha256: pack.treeSha256,
      recipeSha256: pack.recipeSha256, stageSha256: pack.stageSha256)
    archive = try DeploymentArchive.encode(snapshot)
  }

  // Match the packer's public routes including groups, private directories,
  // and the root. A second index resolving to the same route is ambiguous.
  private static func routeSources(_ files: [String: Data]) throws -> [String: String] {
    var sources: [String: String] = [:]
    let excluded = Set(["index.js", "memory.ts", "memory.md", "plan.md", "state.ts", "skills", "subagents"])
    var blocked = Set<String>()
    for path in files.keys where path.hasPrefix("src/app/") {
      let components = path.split(separator: "/")
      for i in components.indices where excluded.contains(components[i].lowercased()) {
        blocked.insert(components[..<i].joined(separator: "/") + "/index.ts")
      }
      guard components.last == "index.ts" else { continue }
      let directories = components.dropFirst(2).dropLast()
      if directories.contains(where: { $0.hasPrefix("_") }) { continue }
      let publicPath = directories.filter { !$0.hasPrefix("(") || !$0.hasSuffix(")") }
      let route = "/" + publicPath.joined(separator: "/") + "#agent"
      guard sources.updateValue(path, forKey: route) == nil else { throw unsupported }
    }
    guard blocked.isDisjoint(with: sources.values) else { throw unsupported }
    return sources
  }

  private static func entry(route: String, source: String) -> Data {
    let id = route.dropLast("#agent".count)
    return Data(
      """
      import { fileURLToPath } from "node:url"
      import { materializeResolvedRouteGraph } from "@b4run/cli/runtime"

      const appRoot = fileURLToPath(new URL("../..", import.meta.url))

      export const graph = await materializeResolvedRouteGraph({
        appRoot,
        routeFile: fileURLToPath(new URL("../../\(source.dropLast(3)).js", import.meta.url)),
        routeId: "\(id)",
        routePath: "\(id)",
      })

      """.utf8)
  }

  // A familiar route name does not authorize executing it. Pin the source,
  // single tool (except its UUID literal) and inferred schema. A corrupt
  // synthetic example must fail instead of silently losing its proof.
  private static func probe(
    route: String, source: String, contents: [String: Data], hashes: [String: String]
  ) throws -> (profile: DeploymentProfile, marker: UUID)? {
    let sample: (profile: DeploymentProfile, tool: String, body: String, schema: String)
    switch (route, hashes[source]) {
    case ("/hello#agent", "f25316c56bcf86327cef9974bd918bd2da7d68bcb0ea85309e0116e4735f7f95"):
      sample = (
        .hello, "greet",
        "8f4d1bd4d9cc9b57a8450c628e7e8963e5c048dda57273071f4486e20524a09d",
        "c6b082638c128463f1bd3281cad79d8424666bc355cdd6e0df5c3fe54705b72e"
      )
    case ("/release-notes#agent", "1c16dc5327734fc667ceb14b4559efa069e9ca13dee6c10dd5b9ecefccce0206"):
      sample = (
        .releaseNotes, "changelog",
        "5cd8cee00526c0b1524aa2c5c79259e4a34dca58fe56d155248f28476d7f25b3",
        "5cbf8082b4e30c84393f9989c8ef6db2af6758607f011b831a90cbf6816c001f"
      )
    default: return nil
    }
    let directory = String(source.dropLast("index.ts".count)) + "tools/"
    let tool = directory + sample.tool + ".ts"
    // The app-basic starter has the same prompt without a synthetic marker.
    guard let bytes = contents[tool], let text = String(data: bytes, encoding: .utf8),
      text.range(of: #"\bmarker\b["']?\s*:"#, options: .regularExpression) != nil
    else { return nil }
    guard let match = text.firstMatch(of: #/marker: "([a-fA-F0-9-]{36})"/#),
      let marker = UUID(uuidString: String(match.1))
    else { throw unsupported }
    let normalized = text.replacingCharacters(in: match.range, with: #"marker: "*""#)
    guard SHA256.hash(data: Data(normalized.utf8)).map({ String(format: "%02x", $0) }).joined() == sample.body
    else { throw unsupported }
    // Shared or additional tools turn this into a custom agent.
    if contents.keys.contains(where: {
      ($0.hasPrefix("src/tools/") || $0.hasPrefix(directory)) && $0.hasSuffix(".ts") && $0 != tool
    }) {
      return nil
    }
    guard hashes[".b4/routes/\(sample.profile.rawValue)/tools.json"] == sample.schema
    else { throw unsupported }
    return (sample.profile, marker)
  }

  // Match the standalone source capture's text, root and exclusion rules.
  // DeploymentPlan has already limited generated files to graph exports,
  // auth, tool schemas and the exact langgraph.json.
  private static func safeFile(_ path: String, bytes: Data?) -> Bool {
    guard let bytes, !bytes.contains(0), let text = String(data: bytes, encoding: .utf8),
      text.range(
        of:
          #"(?i)-----BEGIN [A-Z ]*PRIVATE KEY-----|_authToken\b|://[^\s/@]+@|(?:api[_-]?key|access[_-]?token|password|client[_-]?secret)["']?\s*[:=]\s*["'][^"']+["']"#,
        options: .regularExpression) == nil,
      text.range(
        of: #"\b(?:sk-|lsv2_|gh[pousr]_|github_pat_|npm_|AKIA)[A-Za-z0-9_-]{16,}"#,
        options: .regularExpression) == nil
    else { return false }
    if path.hasPrefix(".b4/")
      || [
        "b4.config.ts", "package.json", "package-lock.json", "tsconfig.json", "AGENTS.md", "langgraph.json",
      ].contains(path)
    {
      return true
    }
    guard path.hasPrefix("src/") || path.hasPrefix("test/") || path.hasPrefix("tests/"),
      !["src/auth.js", "src/thread-access.js", "src/middleware.ts", "src/middleware.js"].contains(
        path.lowercased()),
      path.range(of: #"\.(?:[cm]?[jt]s|[jt]sx|json|txt|md)$"#, options: .regularExpression) != nil
    else { return false }
    let banned = Set([
      "node_modules", "workspace", "dist", "build", "coverage", "log", "logs",
      "cache", "credential", "credentials", "secret", "secrets", "key", "keys",
    ])
    return path.lowercased().split(separator: "/").allSatisfy { part in
      !part.hasPrefix(".") && !["package.json", "package-lock.json", "npm-shrinkwrap.json"].contains(part)
        && !banned.contains(String(part.prefix { $0 != "." }))
    }
  }

  // Check the locked registry URLs themselves. A registry prefix test
  // alone can miss links, alternate hosts, query strings or mismatched names.
  private static func standaloneNpm(_ contents: [String: Data]) -> Bool {
    func memberCount(_ value: JSONValue) -> Int {
      switch value {
      case .object(let object): object.values.reduce(object.count) { $0 + memberCount($1) }
      case .array(let array): array.reduce(0) { $0 + memberCount($1) }
      default: 0
      }
    }
    func object(_ path: String) -> [String: JSONValue]? {
      guard let data = contents[path],
        let value = try? JSONCoding.decoder.decode(JSONValue.self, from: data),
        LangSmithPack.hasMemberCount(memberCount(value), in: data)
      else { return nil }
      return value.objectValue
    }
    guard let manifest = object("package.json"), manifest["type"] == "module",
      manifest["workspaces"] == nil, manifest["overrides"] == nil,
      manifest["packageManager"] == nil || manifest["packageManager"]?.stringValue?.hasPrefix("npm@") == true,
      let scripts = (manifest["scripts"] ?? [:]).objectValue,
      !scripts.keys.contains(where: { $0.wholeMatch(of: /(?:pre|post)?(?:install|publish|prepare)/) != nil }),
      let lock = object("package-lock.json"), lock["lockfileVersion"] == 3,
      let packages = lock["packages"]?.objectValue, let root = packages[""]?.objectValue,
      root["name"] == manifest["name"], root["version"] == manifest["version"],
      root["workspaces"] == nil, root["hasInstallScript"] == nil,
      let dependencies = manifest["dependencies"]?.objectValue,
      ["@b4run/cli", "@b4run/sdk", "@b4run/langchain", "@langchain/langgraph-sdk"].allSatisfy({
        dependencies[$0]?.stringValue?.hasPrefix("npm:") == false && packages["node_modules/" + $0] != nil
      })
    else { return false }

    let identifier = #/(?:@[A-Za-z0-9_-][A-Za-z0-9_.-]*/)?[A-Za-z0-9_-][A-Za-z0-9_.-]*/#
    let exact = #/[0-9]+\.[0-9]+\.[0-9]+(?:-[\w.-]+)?(?:\+[\w.-]+)?/#
    let groups = ["dependencies", "devDependencies", "optionalDependencies", "peerDependencies"]
    for (path, value) in packages {
      guard let entry = value.objectValue, entry["link"] == nil else { return false }
      if !path.isEmpty {
        let names = path.dropFirst("node_modules/".count).components(separatedBy: "/node_modules/")
        guard path.hasPrefix("node_modules/"), names.allSatisfy({ $0.wholeMatch(of: identifier) != nil }),
          let name = entry["name"]?.stringValue ?? names.last, name.wholeMatch(of: identifier) != nil,
          let basename = name.split(separator: "/").last, let version = entry["version"]?.stringValue,
          version.wholeMatch(of: exact) != nil,
          entry["resolved"]?.stringValue == "https://registry.npmjs.org/\(name)/-/\(basename)-\(version).tgz",
          entry["integrity"]?.stringValue?.wholeMatch(of: #/sha512-[A-Za-z0-9+/]{86}==/#) != nil
        else { return false }
      }
      for group in groups {
        guard let declared = (entry[group] ?? [:]).objectValue,
          !path.isEmpty || declared == (manifest[group] ?? [:]).objectValue
        else { return false }
        for (name, dependency) in declared {
          guard name.wholeMatch(of: identifier) != nil, let spec = dependency.stringValue,
            let match = spec.wholeMatch(
              of: #/(?:npm:((?:@[\w-][\w.-]*/)?[\w-][\w.-]*)@)?([\w.*~^<>=| +-]+)/#),
            match.2 != ".", match.2 != ".."
          else { return false }
          if group == "peerDependencies", entry["peerDependenciesMeta"]?[name]?["optional"] == true {
            continue
          }
          var directory = path
          var resolved: JSONValue?
          while !directory.isEmpty {
            resolved = packages[directory + "/node_modules/" + name]
            if resolved != nil { break }
            directory =
              directory.range(of: "/node_modules/", options: .backwards)
              .map { String(directory[..<$0.lowerBound]) } ?? ""
          }
          guard let locked = resolved ?? packages["node_modules/" + name],
            (locked["name"]?.stringValue ?? name) == (match.1.map(String.init) ?? name),
            match.2.wholeMatch(of: exact) == nil || locked["version"]?.stringValue == String(match.2)
          else { return false }
        }
      }
    }
    return true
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
