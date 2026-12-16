import SwiftUI
import WorkspaceClient
import WorkspaceProtocol

#if os(iOS)
  /// The glass capsule that leads the thread's ⋯ menu in its navigation bar and opens the Background
  /// page. The system draws the glass; the label is the badge the Mac's toolbar button shows.
  struct BackgroundCapsule: View {
    @Bindable var model: WorkspaceModel
    let thread: ConversationThread

    static let glyph = "play.circle"

    private var badge: TaskBadge {
      let activity = model.threads.first { $0.id == thread.id }?.activity
      return TaskBadge.of(
        runningTasks: activity?.runningTasks ?? 0, failedTasks: activity?.failedTasks ?? 0)
    }

    /// What VoiceOver says after "Background tasks".
    static func accessibilityValue(_ badge: TaskBadge) -> String? {
      switch badge {
      case .running(let count): "\(count) running"
      case .failed: "A task failed"
      case .plain: nil
      }
    }

    var body: some View {
      let badge = badge
      Button {
        model.openBackgroundPage(threadId: thread.id)
      } label: {
        TaskBadgeLabel(badge: badge, glyph: Self.glyph)
      }
      .accessibilityLabel("Background tasks")
      .accessibilityValue(Self.accessibilityValue(badge) ?? "")
      .accessibilityIdentifier("background-capsule")
    }
  }
#endif
