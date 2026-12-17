import Foundation
import WorkspacePlatform
import WorkspaceProtocol

public enum CodexInspector {
  /// Oldest Codex CLI the app supports: 0.178.0 offers `request_user_input_async` in every mode, which
  /// the app's questions rest on (the Codex async questions design, 2026-12-16).
  public static let minimumVersion = "0.178.0"

  public static let installGuidance =
    "Install the Codex CLI with `npm install -g @openai/codex` or `brew install --cask codex`, or set an explicit executable path."

  /// Inspect the Codex executable without starting the app server or issuing inference.
  /// Account status (`account/read`) needs the app-server handshake; `CodexAdapter.inspectConnection` adds it.
  public static func inspect(
    explicitPath: String? = nil, environment env: [String: String] = ProcessInfo.processInfo.environment,
    versionTimeout: Duration = .seconds(8)
  ) async -> ConnectionInspection {
    guard let found = ExecutableLocator.find("codex", explicitPath: explicitPath, environment: env) else {
      let message =
        explicitPath.map { "No executable at \($0). \(installGuidance)" }
        ?? "Codex CLI not found. \(installGuidance)"
      return ConnectionInspection(
        status: .error, message: message,
        error: WorkspaceError(.missingExecutable, "Codex executable not found."))
    }
    let result: CommandResult
    do {
      result = try await CommandRunner.run(
        found.path, ["--version"], options: CommandOptions(timeout: versionTimeout, environment: env))
    } catch {
      return ConnectionInspection(
        status: .error, executablePath: found.path,
        message: "Could not run \(found.path): \(WorkspaceError.from(error).message)",
        error: WorkspaceError(.missingExecutable, "Codex executable failed to launch."))
    }
    // A run that did not answer in time says nothing about the version: a busy machine is not an
    // incompatible CLI.
    if result.timedOut {
      return ConnectionInspection(
        status: .error, executablePath: found.path,
        message: "`codex --version` did not answer within \(versionTimeout.components.seconds) s. Try again.",
        error: WorkspaceError(.endpointUnavailable, "Codex did not answer `--version` in time."))
    }
    guard result.succeeded, let version = Versions.parse(result.stdout) ?? Versions.parse(result.stderr)
    else {
      return ConnectionInspection(
        status: .incompatible, executablePath: found.path,
        message:
          "Unexpected output from `codex --version` (exit \(result.exitCode.map(String.init) ?? "none")).",
        error: WorkspaceError(.incompatibleVersion, "Could not determine Codex version."))
    }
    if Versions.compare(version, minimumVersion) < 0 {
      return ConnectionInspection(
        status: .incompatible, executablePath: found.path, version: version,
        message: "Codex \(version) is older than the tested minimum \(minimumVersion). Update the CLI.",
        error: WorkspaceError(.incompatibleVersion, "Codex \(version) < \(minimumVersion)"))
    }
    return ConnectionInspection(
      status: .ready, authStatus: .unknown, executablePath: found.path, version: version,
      message: "Executable available. Account status is read through the app server per connection.")
  }
}
