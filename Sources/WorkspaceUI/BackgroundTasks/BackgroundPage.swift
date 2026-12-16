import SwiftUI
import WorkspaceClient
import WorkspaceProtocol

/// How the Background page lays its tiles out.
enum BackgroundPageLayout {
  /// Two columns, one at the accessibility sizes, where a tile's text no longer fits half a phone.
  static func columns(for typeSize: DynamicTypeSize) -> Int {
    typeSize.isAccessibilitySize ? 1 : 2
  }
}

#if os(iOS)
  /// The Background page: the thread's task tiles, pushed in the thread's own navigation stack.
  /// Back, or the swipe from any tab, returns to the thread; the system draws the bar's glass.
  struct BackgroundPage: View {
    @Bindable var model: WorkspaceModel
    let thread: ConversationThread
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    /// The app's sync or account notice: the detail column's own inset is on the stack's root, which
    /// this page covers, so the page draws it again under its own bar.
    @Environment(\.workspaceStatusBanner) private var statusBanner

    private var running: Int {
      (model.detail?.thread.id == thread.id ? model.detail?.thread : nil).map {
        $0.activity?.runningTasks ?? 0
      } ?? thread.activity?.runningTasks ?? 0
    }

    var body: some View {
      BackgroundTasksView(
        model: model, thread: thread, isOnScreen: scenePhase == .active,
        columns: BackgroundPageLayout.columns(for: typeSize), margin: LLA.Metrics.margin,
        scrollIdentifier: "background-page"
      )
      .safeAreaInset(edge: .top, spacing: 0) {
        VStack(spacing: 0) {
          statusBanner?()
          if let notice = model.threadNotice(for: thread) { HostNotice(message: notice) }
        }
      }
      .background(LLA.Color.bg)
      .navigationTitle("Background")
      .navigationBarTitleDisplayMode(.large)
      .navigationSubtitle(BackgroundTasksContent.subtitle(threadTitle: thread.title, running: running))
      .toolbar {
        ToolbarItem(placement: .primaryAction) { StopAllButton(model: model, thread: thread) }
      }
    }
  }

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
