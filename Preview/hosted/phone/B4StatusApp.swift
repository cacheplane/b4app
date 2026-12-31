import SwiftUI
import WorkspaceSync
import WorkspaceUI

@main
struct B4Status: App {
  private static let origin = Bundle.main.object(forInfoDictionaryKey: "B4HostedOrigin") as? String ?? ""
  @State private var status = PhonePreviewStatus(origin: B4Status.origin)

  var body: some Scene {
    WindowGroup {
      if let status {
        PreviewStatusView(status: status, origin: Self.origin)
      } else {
        LLAEmptyState(
          "Missing beta service",
          text: "Install the B4 Status build for your private beta. This build cannot read project status.")
      }
    }
  }
}
