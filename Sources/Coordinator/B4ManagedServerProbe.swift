import Foundation
import WorkspaceProtocol

/// Process checks for a project the coordinator owns. Discovery and endpoint authentication
/// belong to the catalog client and never go through this probe.
enum B4ManagedServerProbe {
  case unreachable, notReady, ready

  enum Endpoint: String {
    case healthz, readyz

    /// Both responses and each component are closed objects in the pinned B4 schema.
    func accepts(_ reply: [String: JSONValue]) -> Bool {
      guard reply["status"] == .string("ready") else { return false }
      if self == .healthz { return reply.count == 1 }
      guard reply.count == 2, let checks = reply["checks"]?.objectValue else { return false }
      return checks.values.allSatisfy { value in
        guard let check = value.objectValue, check["status"] == .string("ready") else { return false }
        return check.count == 1 || (check.count == 2 && check["code"]?.stringValue != nil)
      }
    }
  }

  static func check(port: Int) async -> Self {
    guard (1...65535).contains(port), let base = URL(string: "http://127.0.0.1:\(port)") else {
      return .unreachable
    }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 2
    config.timeoutIntervalForResource = 2
    config.httpShouldSetCookies = false
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    guard await passes(.healthz, base: base, session: session) else { return .unreachable }
    guard await passes(.readyz, base: base, session: session) else { return .notReady }
    return .ready
  }

  /// Neither a redirect nor a cached answer establishes readiness of this process. Keep the
  /// response bounded and never include component names, server errors or bodies in diagnostics.
  private static func passes(_ endpoint: Endpoint, base: URL, session: URLSession) async -> Bool {
    let url = base.appendingPathComponent(endpoint.rawValue)
    do {
      let (bytes, response) = try await session.bytes(from: url, delegate: RefuseRedirect())
      guard let http = response as? HTTPURLResponse, http.url == url, http.statusCode == 200 else {
        return false
      }
      var body = Data()
      for try await byte in bytes {
        guard body.count < 64 * 1024 else { return false }
        body.append(byte)
      }
      return endpoint.accepts(try JSONDecoder().decode([String: JSONValue].self, from: body))
    } catch {
      return false
    }
  }

  private final class RefuseRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }
}
