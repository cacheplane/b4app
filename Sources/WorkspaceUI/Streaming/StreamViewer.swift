import SwiftUI

/// One transcript that draws a `MessageStreamStore`: whether its window can be seen, and whether it
/// asks for less motion.
struct StreamViewer: Equatable {
  var isSeen: Bool
  var reduceMotion: Bool

  /// `preferred` while anyone sees the text and lets it move; otherwise it is shown as it arrives. A
  /// viewer is judged whole: one that is seen and another that allows motion do not add up to one.
  static func pacing(for viewers: some Sequence<StreamViewer>, preferred: RevealPacing) -> RevealPacing {
    viewers.contains { $0.isSeen && !$0.reduceMotion } ? preferred : .immediate
  }

  /// iOS: seen until the scene is in the background. An inactive one, under a system sheet or in the
  /// app switcher, is still on screen.
  static func isSeen(in phase: ScenePhase) -> Bool { phase != .background }
}
