import SwiftUI
import Synchronization
import UIKit

@testable import WorkspaceSync

/// Simulator-only driver. Neither this entry point nor its QR stand-in is linked by B4Status.
@main
struct StatusHarness: App {
  @State private var status: PhonePreviewStatus
  @State private var locked = false

  init() {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Fixture.self]
    _status = State(initialValue: PhonePreviewStatus(origin: Fixture.origin, configuration: configuration)!)
  }

  var body: some Scene {
    WindowGroup {
      PreviewStatusView(status: status, origin: Fixture.origin)
        .safeAreaInset(edge: .bottom) {
          Button(locked ? "Restore protected data" : "Simulate protected data loss") {
            locked.toggle()
            let event =
              locked
              ? UIApplication.protectedDataWillBecomeUnavailableNotification
              : UIApplication.protectedDataDidBecomeAvailableNotification
            NotificationCenter.default.post(name: event, object: nil)
          }
          .frame(maxWidth: .infinity)
          .background(.background)
          .accessibilityIdentifier("fixture.lock")
        }
    }
  }
}

/// Replace only the camera handoff. The actual secure field, validation, consent and client run.
struct QRScannerView: View {
  let deniedMessage: String
  let onScan: (String) -> Void
  @Environment(\.dismiss) private var dismiss

  static let isAvailable = true

  var body: some View {
    VStack(spacing: 30) {
      Button("Synthetic status QR") {
        onScan(Fixture.code)
        dismiss()
      }
      Button("Unrelated QR") {
        onScan("https://example.invalid/?code=" + Fixture.code)
        dismiss()
      }
    }
  }
}

/// Intercept every request on the dedicated ephemeral session. No service or account required.
private nonisolated final class Fixture: URLProtocol, @unchecked Sendable {
  static let origin = "https://hub.test.b4.run"
  static let code = "b4s_" + String(repeating: "a", count: 43)
  private static let first = Int(Date.now.timeIntervalSince1970)
  private static let count = Mutex(0)

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    guard let url = request.url, url.absoluteString == Self.origin + "/v1/phone/status",
      request.httpMethod == "GET",
      request.value(forHTTPHeaderField: "Authorization") == "Bearer " + Self.code
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let read = Self.count.withLock { count in
      count += 1
      return count
    }
    if read == 2 {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    let states = ["queued", "queued", "failed", "ready"]
    let revoked = read > states.count
    let response = HTTPURLResponse(
      url: url, statusCode: revoked ? 401 : 200, httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "application/json"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if !revoked {
      let now = Int(Date.now.timeIntervalSince1970)
      let payload = """
        {"projectId":"732cd1f3-21a5-44fc-bba8-d1caad4191da", "generation":\(read == 4 ? 3 : 2),
        "previewState":"\(states[read - 1])", "observedAt":\(now), "expiresAt":\(Self.first + 300)}
        """
      client?.urlProtocol(self, didLoad: Data(payload.utf8))
    }
    client?.urlProtocolDidFinishLoading(self)
  }
}
