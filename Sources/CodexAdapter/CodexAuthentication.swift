import WorkspaceProtocol

/// One billing choice for the lifetime of a coordinator's Codex adapters. Credentials stay in Codex.
/// Local refers to the Codex login on this Mac, independent of B4 flavour or sync hub.
public enum CodexAuthentication: String, Sendable {
  case local, api

  public static func resolve(environment: [String: String]) throws -> Self {
    let choice = environment["B4APP_CODEX_AUTH"] ?? "local"
    guard let mode = Self(rawValue: choice) else {
      throw WorkspaceError(.authModeConflict, "Unknown B4APP_CODEX_AUTH. Choose local or api.")
    }
    return mode
  }

  var signInGuidance: String {
    switch self {
    case .local: "Sign in with ChatGPT in Codex."
    case .api:
      "API billing is selected. Use codex login --with-api-key on this Mac, then check the connection."
    }
  }

  func acceptsNotification(_ mode: String?) -> Bool {
    switch self {
    case .local: mode == "chatgpt"
    case .api: mode == "apikey"
    }
  }

  func account(from result: JSONValue) throws -> CodexAccount? {
    if result["account"]?.isNull == true {
      if self == .api { throw WorkspaceError(.authModeConflict, signInGuidance) }
      return nil
    }
    guard let account = CodexAccount(accountReadResult: result) else {
      throw WorkspaceError(.protocolInvalid, "Codex did not report its account type.")
    }
    guard account.type == (self == .api ? "apiKey" : "chatgpt") else {
      throw WorkspaceError(
        .authModeConflict, "Codex is using a different authentication mode. " + signInGuidance)
    }
    return account
  }
}
