import Foundation

/// Compare the two local inputs selected on this Mac. Neither path leaves the local socket.
public enum DeploymentInspect: WorkspaceCommand {
  public struct Params: Codable, Sendable, Equatable {
    public let stage: String
    public let report: String

    public init(stage: String, report: String) {
      self.stage = stage
      self.report = report
    }
  }

  public typealias Result = DeploymentInspection
  public static let method = Method.deploymentInspect
}

/// Only the inventory summary crosses back to the app. The recipe digest is supplied
/// by the builder. Local file agreement provides no evidence about a hosted deployment.
public struct DeploymentInspection: Codable, Sendable, Equatable {
  public let graphs: [String]
  public let fileCount: Int
  public let treeSha256: String
  public let recipeSha256: String
  public let stageSha256: String
  public let verification: String

  public init(
    graphs: [String], fileCount: Int, treeSha256: String, recipeSha256: String, stageSha256: String
  ) {
    self.graphs = graphs
    self.fileCount = fileCount
    self.treeSha256 = treeSha256
    self.recipeSha256 = recipeSha256
    self.stageSha256 = stageSha256
    verification = "unverified"
  }
}

/// The project CLI's unverified report. A valid report still requires a trusted
/// review of the staged bytes before any transfer.
package struct LangSmithPack: Sendable {
  package struct File: Sendable, Encodable {
    package let path: String
    package let sha256: String
    package let size: Int
    package let executable: Bool

    package init(path: String, sha256: String, size: Int, executable: Bool) {
      self.path = path
      self.sha256 = sha256
      self.size = size
      self.executable = executable
    }
  }

  // Decode a closed shape. Never forward JSON diagnostics or arbitrary project
  // output, which may contain credentials, into a deployment receipt.
  package enum Invalid: Error { case report }

  private enum Schema: String {
    case v1 = "b4-langsmith-pack-v1"
    case v2 = "b4-langsmith-pack-v2"
  }

  package let isV2: Bool
  package let treeSha256: String
  package let recipeSha256: String
  package let stageSha256: String
  /// Canonical route IDs for inspection and replay.
  package let graphs: [String: String]
  /// Keys expected only in the staged langgraph.json.
  package let configGraphs: [String: String]
  package let files: [File]

  package init(json: Data) throws {
    guard
      let report = try? JSONCoding.decoder.decode(JSONValue.self, from: json).objectValue,
      report.count == 10,
      let schema = report["schema"]?.stringValue.flatMap(Schema.init(rawValue:)),
      report["target"] == "langsmith", report["nodeVersion"] == "24",
      report["verification"] == "unverified", report["auth"] == true,
      let tree = Self.hash(report["treeSha256"]),
      let recipe = Self.hash(report["recipeSha256"]),
      let stage = Self.hash(report["stageSha256"]),
      let routes = report["graphs"]?.objectValue, !routes.isEmpty,
      let entries = report["files"]?.arrayValue, entries.count <= 10_000,
      Self.hasMemberCount(report.count + routes.count + 4 * entries.count, in: json)
    else { throw Invalid.report }

    var files: [File] = []
    var total = 0
    for entry in entries {
      guard
        let fields = entry.objectValue, fields.count == 4,
        let path = fields["path"]?.stringValue, Self.validPath(path),
        (files.last?.path ?? "").utf8.lexicographicallyPrecedes(path.utf8),
        let sha256 = Self.hash(fields["sha256"]),
        let value = fields["size"]?.numberValue, let size = Int(exactly: value),
        (0...16_777_216).contains(size),
        let executable = fields["executable"]?.boolValue
      else { throw Invalid.report }
      total += size
      guard total <= 67_108_864 else { throw Invalid.report }
      files.append(File(path: path, sha256: sha256, size: size, executable: executable))
    }
    try Self.checkConflicts(files)

    let paths = Set(files.map(\.path))
    let required: Set<String> = [
      "package.json", "package-lock.json", "langgraph.json", ".b4/build/auth.ts",
    ]
    guard required.isSubset(of: paths) else { throw Invalid.report }
    var graphs: [String: String] = [:]
    var configGraphs: [String: String] = [:]
    var exports: Set<String> = []
    for (route, value) in routes {
      guard route.wholeMatch(of: #/\/(?:[A-Za-z0-9_-]+(?:\/[A-Za-z0-9_-]+)*)?#agent/#) != nil
      else { throw Invalid.report }
      let name = route.dropFirst().dropLast("#agent".count)
      let slug = name.isEmpty ? "index" : name.replacingOccurrences(of: "/", with: "-")
      let path = ".b4/build/\(slug).ts"
      guard path != ".b4/build/auth.ts", paths.contains(path), exports.insert(path).inserted,
        let entry = value.stringValue, entry == "./\(path):graph"
      else { throw Invalid.report }
      graphs[route] = entry

      // A slug loses the distinction between a slash and a hyphen. Escape
      // the canonical name itself, reserving _r for the root route.
      let key: String
      switch schema {
      case .v1:
        key = route
      case .v2:
        key =
          name.isEmpty
          ? "_r"
          : name.replacingOccurrences(of: "_", with: "_u")
            .replacingOccurrences(of: "/", with: "_s")
      }
      guard configGraphs.updateValue(entry, forKey: key) == nil else { throw Invalid.report }
    }
    self.isV2 = schema == .v2
    self.treeSha256 = tree
    self.recipeSha256 = recipe
    self.stageSha256 = stage
    self.graphs = graphs
    self.configGraphs = configGraphs
    self.files = files
  }

  // JSONDecoder can collapse duplicate keys. After decoding a closed shape,
  // count all member separators outside quoted strings, including nested keys.
  package static func hasMemberCount(_ expected: Int, in bytes: Data) -> Bool {
    // Only scan UTF-8 JSON. UTF-16 and UTF-32 can hide punctuation inside code units.
    guard !bytes.contains(0) else { return false }
    var members = 0
    var quoted = false
    var escaped = false
    for byte in bytes {
      if escaped {
        escaped = false
      } else if byte == 0x5C {
        escaped = true
      } else if byte == 0x22 {
        quoted.toggle()
      } else if !quoted && byte == 0x3A {
        members += 1
      }
    }
    return members == expected
  }

  private static func hash(_ value: JSONValue?) -> String? {
    guard let text = value?.stringValue, text.wholeMatch(of: /[0-9a-f]{64}/) != nil else {
      return nil
    }
    return text
  }

  package static func validPath(_ path: String) -> Bool {
    guard path.utf8.count <= 1024,
      path.wholeMatch(of: #/[A-Za-z0-9._ /\[\]()-]+/#) != nil
    else { return false }
    for part in path.split(separator: "/", omittingEmptySubsequences: false) {
      let folded = part.lowercased()
      if part.isEmpty || part.utf8.count > 255 || part.hasPrefix(" ")
        || part.hasSuffix(".") || part.hasSuffix(" ") || part.contains("  ")
        || folded.hasPrefix(".env") || folded == ".npmrc" || folded == ".git"
        || folded.wholeMatch(of: /(con|prn|aux|nul|com[1-9]|lpt[1-9])(\..*)?/) != nil
      {
        return false
      }
    }
    return true
  }

  // Group file and directory aliases by folded segments, bounding the
  // comparison to adjacent entries even for deeply nested projects.
  package static func checkConflicts(_ files: [File]) throws {
    let paths = files.map { $0.path.split(separator: "/") }
      .sorted { lhs, rhs in
        lhs.lexicographicallyPrecedes(rhs) { $0.lowercased() < $1.lowercased() }
      }
    for (previous, next) in zip(paths, paths.dropFirst()) {
      for (index, part) in previous.enumerated() {
        guard index < next.count else { throw Invalid.report }
        if part.lowercased() != next[index].lowercased() { break }
        guard part == next[index], index + 1 < previous.count else { throw Invalid.report }
      }
    }
  }
}
