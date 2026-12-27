import Foundation
import WorkspaceProtocol

/// One request per send. A lost response, redirect, or oversized body leaves
/// the outcome unknown. Never pass URL, response, or decoding errors to a caller.
struct LangSmithCloud: DeploymentCloud {
  typealias Transport = @Sendable (URLRequest) async throws -> (Int, Data)
  private let transport: Transport
  private static let limit = 2 * 1024 * 1024

  init(transport: @escaping Transport = LangSmithCloud.transmit) {
    self.transport = transport
  }

  private final class RefuseRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(nil)
    }
  }

  static func transmit(_ request: URLRequest) async throws -> (Int, Data) {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 60
    config.timeoutIntervalForResource = 120
    config.httpShouldSetCookies = false
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let (bytes, response) = try await session.bytes(for: request, delegate: RefuseRedirect())
    guard let http = response as? HTTPURLResponse, http.url == request.url,
      http.expectedContentLength <= limit
    else { throw CloudFailure.unavailable }
    var data = Data()
    for try await byte in bytes {
      guard data.count < limit else { throw CloudFailure.unavailable }
      data.append(byte)
    }
    return (http.statusCode, data)
  }

  struct Response {
    let status: Int
    let data: Data
    var succeeded: Bool { (200..<300).contains(status) }

    func json() throws -> JSONValue {
      guard let value = try? JSONCoding.decoder.decode(JSONValue.self, from: data)
      else { throw CloudFailure.unavailable }
      return value
    }
  }

  func send(_ request: URLRequest, for destination: CloudDestination) async throws -> Response {
    try Task.checkCancellation()
    try destination.authorize()
    let result: (Int, Data)
    do {
      result = try await transport(request)
    } catch {
      try Task.checkCancellation()
      throw CloudFailure.unavailable
    }
    try Task.checkCancellation()
    guard result.1.count <= Self.limit, !(300...399).contains(result.0) else {
      throw CloudFailure.unavailable
    }
    return Response(status: result.0, data: result.1)
  }

  func request(_ method: String, _ url: URL, body: JSONValue?) throws -> URLRequest {
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.httpMethod = method
    if let body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      guard let data = try? JSONCoding.encoder.encode(body) else { throw CloudFailure.refused }
      request.httpBody = data
    }
    return request
  }

  func checkBindings(_ bindings: CloudBindings, _ destination: CloudDestination) throws {
    let values = [bindings.modelKey, bindings.owner, bindings.peer, destination.apiKey]
    guard Set(values).count == values.count, values.allSatisfy(Self.validCredential)
    else { throw CloudFailure.refused }
  }

  static func validCredential(_ token: String) -> Bool {
    (1...4096).contains(token.utf8.count) && token.utf8.allSatisfy { (33...126).contains($0) }
  }

  /// The upload goes directly to the signed object. No control headers or
  /// ambient credentials accompany it. URLSession supplies Host itself.
  func upload(_ archive: Data, grant: JSONValue, for destination: CloudDestination) async throws -> String {
    guard let object = grant["object_path"]?.stringValue, !object.isEmpty,
      object.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
        !$0.isEmpty && $0 != "." && $0 != ".."
      }),
      let raw = grant["upload_url"]?.stringValue,
      let url = URL(string: raw, encodingInvalidCharacters: false), url.scheme == "https",
      url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
      let host = url.host, host.wholeMatch(of: #/(?:[a-z0-9_-]+\.)*storage\.googleapis\.com/#) != nil,
      raw.hasPrefix("https://\(host)/"),
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
      query.contains(where: { $0.name == "X-Goog-Signature" && $0.value?.isEmpty == false }),
      let headers = grant["upload_headers"]?.objectValue
    else { throw CloudFailure.drift }
    let path = url.path(percentEncoded: false)
    if host == "storage.googleapis.com" {
      let parts = path.dropFirst().split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
      guard parts.count == 2, !parts[0].isEmpty, parts[1] == object else { throw CloudFailure.drift }
    } else if path != "/" + object {
      throw CloudFailure.drift
    }
    var put = URLRequest(url: url)
    put.httpMethod = "PUT"
    put.httpBody = archive
    put.setValue("application/gzip", forHTTPHeaderField: "Content-Type")
    var seen = Set<String>()
    for (key, header) in headers {
      guard let value = header.stringValue, seen.insert(key.lowercased()).inserted
      else { throw CloudFailure.drift }
      switch key.lowercased() {
      case "host" where value == host, "content-type" where value == "application/gzip":
        break
      case "x-goog-content-length-range":
        let range = value.split(separator: ",", omittingEmptySubsequences: false)
        guard range.count == 2, let lower = Int(range[0]), let upper = Int(range[1]),
          0 <= lower, lower <= archive.count, archive.count <= upper
        else { throw CloudFailure.drift }
        put.setValue(value, forHTTPHeaderField: "X-Goog-Content-Length-Range")
      default:
        throw CloudFailure.drift
      }
    }
    let response = try await send(put, for: destination)
    guard response.succeeded else { throw CloudFailure.unavailable }
    return object
  }
}
