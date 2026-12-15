import Foundation
import Testing

@testable import ClaudeAdapter

@Suite struct ClaudeBypassPolicyTests {
  private static let disable = #"{"permissions":{"disableBypassPermissionsMode":"disable"}}"#

  private struct Folders {
    let root = NSTemporaryDirectory() + "b4bypass-\(UUID().uuidString.prefix(8))"
    var managed: String { root + "/managed.json" }
    var home: String { root + "/home" }
    var config: String { root + "/config" }
    var work: String { root + "/work" }
    var environment: [String: String] { ["HOME": home, "CLAUDE_CONFIG_DIR": config] }

    func write(_ text: String, to path: String) throws {
      try FileManager.default.createDirectory(
        atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
      try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    func allows() -> Bool {
      ClaudeBypassPolicy.allowsBypass(
        workingDirectory: work, environment: environment, managedSettingsPath: managed)
    }
  }

  @Test func noSettingsFileAllowsBypass() {
    #expect(Folders().allows())
  }

  @Test(arguments: ["managed", "user", "project", "local"])
  func aDisableInAnyFileOmitsTheFlag(_ place: String) throws {
    let folders = Folders()
    let path =
      switch place {
      case "managed": folders.managed
      case "user": folders.config + "/settings.json"
      case "project": folders.work + "/.claude/settings.json"
      default: folders.work + "/.claude/settings.local.json"
      }
    try folders.write(Self.disable, to: path)
    #expect(!folders.allows())
  }

  @Test func otherValuesAndBrokenFilesDoNotDisable() throws {
    let folders = Folders()
    let path = folders.work + "/.claude/settings.json"
    for text in [
      #"{"permissions":{"disableBypassPermissionsMode":"enable"}}"#, "[1,2]", "not json",
      #"{"permissions":"disable"}"#,
    ] {
      try folders.write(text, to: path)
      #expect(folders.allows())
    }
  }

  @Test func theConfigDirWinsOverHome() throws {
    let folders = Folders()
    try folders.write(Self.disable, to: folders.home + "/.claude/settings.json")
    #expect(folders.allows())
    try folders.write(Self.disable, to: folders.config + "/settings.json")
    #expect(!folders.allows())
    var homeOnly = folders.environment
    homeOnly["CLAUDE_CONFIG_DIR"] = nil
    #expect(
      ClaudeBypassPolicy.allowsBypass(
        workingDirectory: folders.work, environment: homeOnly, managedSettingsPath: folders.managed)
        == false)
  }
}
