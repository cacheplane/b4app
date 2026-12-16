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

    private var badge: TaskBadge { model.taskBadge(forThread: thread.id) }

    var body: some View {
      let badge = badge
      Button {
        model.openBackgroundPage(threadId: thread.id)
      } label: {
        TaskBadgeLabel(badge: badge, glyph: Self.glyph)
      }
      .accessibilityLabel("Background tasks")
      .accessibilityValue(badge.accessibilityValue ?? "")
      .accessibilityIdentifier("background-capsule")
    }
  }
#endif
