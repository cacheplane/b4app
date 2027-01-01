import Foundation
import Testing

@Suite struct PrivacyManifestTests {
  /// Apple's required-reason categories and the names that reach them.
  private static let categories: [String: String] = [
    "NSPrivacyAccessedAPICategoryUserDefaults": #"\bUserDefaults\b|@AppStorage\b"#,
    "NSPrivacyAccessedAPICategoryFileTimestamp":
      #"\b(creationDate|modificationDate|fileModificationDate|contentModificationDate|creationDateKey|contentModificationDateKey)\b|\bf?getattrlist(at|bulk)?\(|\b[fl]?stat(at)?\("#,
    "NSPrivacyAccessedAPICategorySystemBootTime": #"\bsystemUptime\b|\bmach_absolute_time\b"#,
    "NSPrivacyAccessedAPICategoryDiskSpace":
      #"\bvolume(Available|Total)Capacity|\bsystem(Free)?Size\b|\bf?statv?fs\("#,
    "NSPrivacyAccessedAPICategoryActiveKeyboards": #"\bactiveInputModes\b"#,
  ]

  private static func reached(by code: String) throws -> Set<String> {
    Set(try categories.filter { try !SourceScan.matches(of: $0.value, in: code).isEmpty }.keys)
  }

  /// The iPhone's two targets and every module of ours they import, directly or through another. `#if` is not
  /// read, so a Mac-only use in a shared module counts as the iPhone's: check who uses it before adding an entry.
  /// Each directory, with its code by file.
  private static func phoneSources() throws -> [String: [String: String]] {
    let importing = #"^\s*(?:@\w+(?:\([^)]*\))?\s+)?(?:public\s+)?import\s+(\w+)"#
    var sources: [String: [String: String]] = [:]
    var toRead = ["Apps/iOS/B4App", "Apps/iOSWidget"]
    while let directory = toRead.popLast() {
      guard sources[directory] == nil else { continue }
      let code = try SourceScan.code(in: directory)
      sources[directory] = code
      for file in code.values {
        toRead += try SourceScan.matches(of: importing, in: file).map { "Sources/\($0[1])" }.filter {
          FileManager.default.fileExists(atPath: SourceScan.root.appendingPathComponent($0).path)
        }
      }
    }
    return sources
  }

  @Test func theScanFollowsImportsAndStopsAtTheMac() throws {
    #expect(
      Set(try Self.phoneSources().keys) == [
        "Apps/iOS/B4App", "Apps/iOSWidget", "Sources/CodeHighlight", "Sources/StreamingMarkdown",
        "Sources/WorkspaceClient", "Sources/WorkspaceMirror", "Sources/WorkspaceProtocol",
        "Sources/WorkspaceSecrets", "Sources/WorkspaceSync", "Sources/WorkspaceUI",
      ])
  }

  /// The control: each category is recognised, and what needs no reason is not.
  @Test(
    arguments: [
      ("UserDefaults.standard", "NSPrivacyAccessedAPICategoryUserDefaults"),
      ("values.contentModificationDate", "NSPrivacyAccessedAPICategoryFileTimestamp"),
      ("fstatat(fd, name, &info, 0)", "NSPrivacyAccessedAPICategoryFileTimestamp"),
      ("ProcessInfo.processInfo.systemUptime", "NSPrivacyAccessedAPICategorySystemBootTime"),
      ("values.volumeAvailableCapacityForImportantUsage", "NSPrivacyAccessedAPICategoryDiskSpace"),
      ("fstatfs(fd, &volume)", "NSPrivacyAccessedAPICategoryDiskSpace"),
      ("UITextInputMode.activeInputModes", "NSPrivacyAccessedAPICategoryActiveKeyboards"),
      ("ContinuousClock.now", nil),
      ("clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)", nil),
      (#"@SceneStorage("collapsedEnvironments")"#, nil),
    ] as [(String, String?)])
  func eachCategoryIsRecognised(code: String, category: String?) throws {
    #expect(try Self.reached(by: code) == Set([category].compactMap { $0 }))
  }

  /// One entry for each API the iPhone's code reaches, and none for one it no longer does.
  @Test func theManifestDeclaresEachAPIThePhoneReaches() throws {
    let file = SourceScan.root.appendingPathComponent("Apps/iOS/B4App/PrivacyInfo.xcprivacy")
    let manifest = try #require(
      try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
    let entries = try #require(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
    var reasons: [String: [String]] = [:]
    for entry in entries {
      let type = try #require(entry["NSPrivacyAccessedAPIType"] as? String)
      reasons[type] = try #require(entry["NSPrivacyAccessedAPITypeReasons"] as? [String])
    }
    let reached = try Self.phoneSources().values.flatMap(\.values).reduce(into: Set<String>()) {
      $0.formUnion(try Self.reached(by: $1))
    }
    #expect(Set(reasons.keys) == reached)
    #expect(reasons == ["NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"]])
  }
}
