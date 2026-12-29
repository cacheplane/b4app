import WorkspaceProtocol

/// One billing choice for the lifetime of a coordinator's Codex adapters. Credentials stay in Codex.
/// B4 OAuth requires a separate OpenAI authorization. Never substitute Codex's own browser flow.
public enum CodexAuthentication: String, Sendable {
  case local, api, oauth

  public static func resolve(environment: [String: String], allowsLocal: Bool) throws -> Self {
    let choice = environment["B4APP_CODEX_AUTH"] ?? "local"
    guard let mode = Self(rawValue: choice) else {
      throw WorkspaceError(.authModeConflict, "Unknown B4APP_CODEX_AUTH. Choose local, api or oauth.")
    }
    guard mode != .local || allowsLocal else {
      throw WorkspaceError(
        .authModeConflict, "Local Codex sign-in is unavailable here. API billing requires explicit setup.")
    }
    try mode.requireAvailable()
    return mode
  }

  func requireAvailable() throws {
    guard self != .oauth else {
      throw WorkspaceError(.unsupportedCapability, "B4 OAuth for Codex is awaiting OpenAI authorization.")
    }
  }

  var signInGuidance: String {
    switch self {
    case .local: "Sign in with ChatGPT in Codex."
    case .api:
      "API billing is selected. Use codex login --with-api-key on this Mac, then check the connection."
    case .oauth: "B4 OAuth for Codex is unavailable."
    }
  }

  func acceptsNotification(_ mode: String?) -> Bool {
    switch self {
    case .local: mode == "chatgpt"
    case .api: mode == "apikey"
    case .oauth: false
    }
  }

  func account(from result: JSONValue) throws -> CodexAccount? {
    try requireAvailable()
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
