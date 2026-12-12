import Foundation

/// Process checks for a project the coordinator owns. Discovery and endpoint authentication
/// belong to the catalog client and never go through this probe.
enum B4ManagedServerProbe {
  case unreachable, notReady, ready

  private struct Status: Decodable {
    let status: String
  }

  private struct Readiness: Decodable {
    let status: String
    let checks: [String: Status]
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
    let health = await read(Status.self, at: base.appendingPathComponent("healthz"), session: session)
    guard health?.status == "ready" else { return .unreachable }
    let reply = await read(Readiness.self, at: base.appendingPathComponent("readyz"), session: session)
    guard let reply, reply.status == "ready", reply.checks.values.allSatisfy({ $0.status == "ready" }) else {
      return .notReady
    }
    return .ready
  }

  /// Neither a redirect nor a cached answer establishes readiness of this process. Keep the
  /// response bounded and never include component names, server errors or bodies in diagnostics.
  private static func read<T: Decodable>(
    _ type: T.Type, at url: URL, session: URLSession
  ) async -> T? {
    do {
      let (bytes, response) = try await session.bytes(from: url, delegate: RefuseRedirect())
      guard let http = response as? HTTPURLResponse, http.url == url, http.statusCode == 200 else {
        return nil
      }
      var body = Data()
      for try await byte in bytes {
        guard body.count < 64 * 1024 else { return nil }
        body.append(byte)
      }
      return try JSONDecoder().decode(type, from: body)
    } catch {
      return nil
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
