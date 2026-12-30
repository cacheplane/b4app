import Foundation

public enum HubURL {
  /// Reserved for the private Mac beta's Session Manager port forward.
  package static let hostedBeta = URL(string: "http://127.0.0.1:18083")!

  private static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1"]

  /// Accepts `https://` anywhere and `http://` only for `localhost`, `127.0.0.1`, and `::1`. The
  /// returned URL has a lowercase scheme and host.
  public static func validate(_ string: String) throws -> URL {
    let invalid = WorkspaceError(.protocolInvalid, "The hub URL is not a valid URL.")
    let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased(),
      let rawHost = components.host?.lowercased()
    else { throw invalid }
    // URLComponents keeps the brackets of an IPv6 literal.
    let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    guard !host.isEmpty else { throw invalid }
    switch scheme {
    case "https": break
    case "http" where loopbackHosts.contains(host): break
    default:
      throw WorkspaceError(
        .protocolInvalid, "The hub URL must use https (http is allowed only for localhost).")
    }
    components.scheme = scheme
    components.host = rawHost
    guard let url = components.url else { throw invalid }
    return url
  }

  /// Whether `url`'s host is this machine (`localhost`, `127.0.0.1`, or `::1`).
  public static func isLoopback(_ url: URL) -> Bool {
    guard let host = url.host(percentEncoded: false)?.lowercased() else { return false }
    return loopbackHosts.contains(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))
  }

  /// `validate`'s URL as a string with no trailing `/`, so two spellings of one hub compare equal
  /// (`http://localhost:8080/` and `http://localhost:8080`).
  public static func canonical(_ string: String) throws -> String {
    var text = try validate(string).absoluteString
    while text.hasSuffix("/") { text.removeLast() }
    return text
  }
}
