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
  ///
  /// It holds only the model and the thread's id because it is a `navigationDestination`. While a push
  /// is under way SwiftUI compares the destination with its last value on every layout, and one it
  /// cannot find equal (a view that reads the environment, or holds the whole thread) it sends again,
  /// which lays the stack out again. That went round for seconds with the main queue, and so the end
  /// of the push, waiting: the app stood still. What the page reads belongs in `BackgroundPageContent`.
  struct BackgroundPage: View {
    let model: WorkspaceModel
    let threadId: String

    var body: some View {
      if let thread = model.threads.first(where: { $0.id == threadId }) {
        BackgroundPageContent(model: model, thread: thread)
      }
    }
  }

  private struct BackgroundPageContent: View {
    @Bindable var model: WorkspaceModel
    let thread: ConversationThread
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    /// The app's sync or account notice: the detail column's own inset is on the stack's root, which
    /// this page covers, so the page draws it again, first in its scrolling content (a top inset kept
    /// the bar from drawing its title and subtitle, as the list found).
    @Environment(\.workspaceStatusBanner) private var statusBanner

    /// The open rows the tiles draw (running and stopping), so the subtitle counts what the page shows.
    private var running: Int {
      guard let detail = model.detail, detail.thread.id == thread.id else { return 0 }
      return detail.backgroundTasks.filter(\.isOpen).count
    }

    var body: some View {
      BackgroundTasksView(
        model: model, thread: thread, isOnScreen: scenePhase == .active,
        columns: BackgroundPageLayout.columns(for: typeSize), margin: LLA.Metrics.margin,
        scrollIdentifier: "background-page",
        header: AnyView(
          VStack(spacing: 0) {
            statusBanner?()
            if let notice = model.threadNotice(for: thread) { HostNotice(message: notice) }
          })
      )
      .background(LLA.Color.bg)
      .navigationTitle("Background")
      // Inline, a departure from the spec's collapsing large title (D-310): pushed in the detail
      // column's own stack, whose root is inline, `.large` drew inline at rest on the Simulator anyway.
      .navigationBarTitleDisplayMode(.inline)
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

    static let glyph = Glyph.backgroundTasks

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
