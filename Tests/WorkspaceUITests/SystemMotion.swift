#if os(macOS)
  import AppKit
  import ObjectiveC

  /// Reduce Motion as this process sees it. GitHub's Macs have it on (their image sets it), and then the app
  /// rightly moves nothing: a test of motion fails there, unless the machine is too slow for its frames to count.
  /// Setting the view's own environment is not enough: SwiftUI also asks the system, and takes the movement out of
  /// the transitions by itself.
  @MainActor enum SystemMotion {
    /// Off for this process from now on, whatever the Mac's setting, which is not touched.
    static func on() { _ = replaced }

    private static let replaced: Void = {
      let getter = #selector(getter: NSWorkspace.accessibilityDisplayShouldReduceMotion)
      guard let method = class_getInstanceMethod(NSWorkspace.self, getter) else { return }
      let off: @convention(block) (AnyObject) -> Bool = { _ in false }
      method_setImplementation(method, imp_implementationWithBlock(off))
      // SwiftUI keeps what the first view that asked was told, and asks again only when told of a change.
      NSWorkspace.shared.notificationCenter.post(
        name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
    }()
  }
#endif
