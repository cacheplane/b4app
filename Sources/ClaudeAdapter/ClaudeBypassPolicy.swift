import Foundation

/// Whether a launch may pass `--allow-dangerously-skip-permissions`: false when a settings file Claude
/// Code will load says `permissions.disableBypassPermissionsMode: "disable"`. The files are read because
/// the flag is a launch argument and only a running process can report its effective settings; a policy
/// the files do not show is still enforced by Claude Code itself (`bypass_disabled`).
enum ClaudeBypassPolicy {
  static let managedSettingsPath = "/Library/Application Support/ClaudeCode/managed-settings.json"

  static func allowsBypass(
    workingDirectory: String, environment: [String: String],
    managedSettingsPath: String = managedSettingsPath
  ) -> Bool {
    let userFolder: String
    if let config = environment["CLAUDE_CONFIG_DIR"], !config.isEmpty {
      userFolder = config
    } else {
      let home = environment["HOME"] ?? NSHomeDirectory()
      userFolder = (home as NSString).appendingPathComponent(".claude")
    }
    let project = (workingDirectory as NSString).appendingPathComponent(".claude")
    let files = [
      managedSettingsPath,
      (userFolder as NSString).appendingPathComponent("settings.json"),
      (project as NSString).appendingPathComponent("settings.json"),
      (project as NSString).appendingPathComponent("settings.local.json"),
    ]
    return !files.contains(where: disablesBypass)
  }

  private static func disablesBypass(file: String) -> Bool {
    guard let data = FileManager.default.contents(atPath: file),
      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let permissions = root["permissions"] as? [String: Any]
    else { return false }
    return permissions["disableBypassPermissionsMode"] as? String == "disable"
  }
}
