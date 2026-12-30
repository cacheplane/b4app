import Foundation

public enum HubURL {
  /// Reserved for the private Mac beta's Session Manager port forward.
  package static let hostedBeta = URL(string: "http://127.0.0.1:18083")!

  /// Only these exact HTTPS origins may be baked into a private beta build.
  /// Never take the destination from a code, environment variable or account.
  public static func hostedOrigin(_ value: String) -> URL? {
    guard
      value == "https://hub.test.b4.run" || value == "https://preview.test.b4.run"
        || value.wholeMatch(of: #/https://[a-z0-9]{10}\.execute-api\.us-east-2\.amazonaws\.com/#) != nil
    else { return nil }
    return URL(string: value)
  }

  /// The Hub's operator-issued one-time code. Reject unrelated credentials before sending anything.
  package static func hostedInvite(_ input: String) -> String? {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard value.utf8.count == 8, value.utf8.allSatisfy({ $0 < 128 }) else { return nil }
    let code = value.uppercased()
    return code.wholeMatch(of: /[BCDFGHJKLMNPQRSTVWXZ23456789]{8}/) == nil ? nil : code
  }

  package static func hostedMacLabel() -> String { "Beta Mac \(UUID().uuidString.prefix(8))" }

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
