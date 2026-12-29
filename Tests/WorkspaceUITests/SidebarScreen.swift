#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing

  @testable import WorkspaceUI

  extension HostedScreen {
    /// The Mac's whole sidebar, `width` wide, in light, on a display with `scale` pixels to a point.
    static func sidebar(
      _ model: WorkspaceModel, width: CGFloat = LLA.Metrics.sidebarWidth, scale: CGFloat = 2
    ) async throws -> HostedScreen {
      try await waitForRecording()
      let screen = HostedScreen(
        SidebarView(model: model).frame(width: width).environment(SidebarPeek()),
        size: CGSize(width: width, height: 500), scale: scale)
      screen.window.appearance = NSAppearance(named: .aqua)
      let whole = ["new-thread-toolbar", "view-options", "sidebar-tile-needYou", "profile-button"]
      try await screen.until("the sidebar") { whole.allSatisfy(screen.has) }
      return screen
    }

    /// An element's frame from the hosted view's top-left corner.
    func place(_ id: String) throws -> CGRect {
      let frame = try #require(self.frame(id), "no \(id)")
      let window = window.window.frame
      return CGRect(
        x: frame.minX - window.minX, y: window.maxY - frame.maxY, width: frame.width, height: frame.height)
    }
  }
#endif
