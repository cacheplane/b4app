import SwiftUI
import WorkspaceProtocol

/// The words and order of the Background view, pure so the tests read them without a view.
enum BackgroundTasksContent {
  struct Sections: Equatable {
    var running: [WorkspaceProtocol.BackgroundTask]
    var ended: [WorkspaceProtocol.BackgroundTask]
  }

  /// Open rows by `(startedAt, id)`; the rest newest `endedAt` first, ties by `id`.
  static func sections(_ tasks: [WorkspaceProtocol.BackgroundTask]) -> Sections {
    let running = tasks.filter(\.isOpen).sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
    let ended = tasks.filter { !$0.isOpen }.sorted {
      let a = $0.endedAt ?? $0.updatedAt
      let b = $1.endedAt ?? $1.updatedAt
      return a != b ? a > b : $0.id < $1.id
    }
    return Sections(running: running, ended: ended)
  }

  static func detail(running: Int) -> String? { running > 0 ? "\(running) running" : nil }

  static func header(running: Int) -> String {
    detail(running: running).map { "Background · \($0)" } ?? "Background"
  }

  static func subtitle(threadTitle: String, running: Int) -> String {
    let title = threadTitle.isEmpty ? "Untitled" : threadTitle
    return detail(running: running).map { "\(title) · \($0)" } ?? title
  }

  static func stopAllTitle(count: Int) -> String {
    "Stop \(count) background task\(count == 1 ? "" : "s")?"
  }

  static let empty = "Nothing is running in the background."

  /// How many 128 pt tiles, 8 pt apart, fit in `width`; at least one.
  static func columns(width: CGFloat) -> Int {
    max(1, Int(((width + LLA.Metrics.tileGap) / (LLA.Metrics.tileMin + LLA.Metrics.tileGap)).rounded(.down)))
  }
}

/// "Stop all" with its confirmation; shown only while a row is running (a stopping row's Stop is
/// already asked for).
struct StopAllButton: View {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread

  /// The running rows when the alert opened; nil while it is closed.
  @State private var asking: Int?

  private var running: Int {
    guard model.detail?.thread.id == thread.id else { return 0 }
    return model.detail?.backgroundTasks.filter { $0.state == .running }.count ?? 0
  }

  var body: some View {
    if running > 0 || asking != nil {
      Button("Stop all") { asking = running }
        .disabled(!model.canStopBackgroundTasks(in: thread))
        .accessibilityIdentifier("background-stop-all")
        .alert(
          BackgroundTasksContent.stopAllTitle(count: asking ?? running),
          isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })
        ) {
          Button("Stop all", role: .destructive) {
            let id = thread.id
            Task { await model.stopAllBackgroundTasks(threadId: id) }
          }
          Button("Cancel", role: .cancel) {}
        }
    }
  }
}

/// The thread's background tasks as a grid of tiles: the running ones, then "Ended".
struct BackgroundTasksView: View {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread?
  /// Whether the view is in front of the owner; the host decides.
  var isOnScreen: Bool
  var columns: Int? = nil
  var margin: CGFloat = LLA.Metrics.sideMargin
  /// An accessibility identifier for the scroll view while there are tiles (the empty state keeps its own).
  var scrollIdentifier: String? = nil
  /// Drawn first, full width, above the tiles or the empty text, and scrolled with them: the iPhone's
  /// page puts the app's notices here, since a top safe-area inset kept its bar from drawing the title
  /// (as the list found, `SidebarView`). Nil on the Mac.
  var header: AnyView? = nil

  #if os(iOS)
    /// The tiles' long-press menus.
    @State private var menus = TouchMenus()
  #endif

  private struct SeenKey: Equatable {
    var threadId: String?
    var failed: Int
    var onScreen: Bool
    var showsItsDetail: Bool
  }

  /// Whether the open detail is this view's thread: until it is, the view draws nothing of it.
  private var showsItsDetail: Bool {
    guard let thread else { return false }
    return model.detail?.thread.id == thread.id
  }

  private var tasks: [WorkspaceProtocol.BackgroundTask] {
    showsItsDetail ? model.detail?.backgroundTasks ?? [] : []
  }

  /// The grid's columns: the host's count when it gives one, else as many 128 pt tiles as the view's own
  /// width holds inside its margins. The width is the view's, not the scrolled content's: a Mac set to
  /// always show scroll bars takes about 15 pt from the content, and an adaptive grid would then drop
  /// the 300 pt panel to one column.
  private func gridItems(width: CGFloat) -> [GridItem] {
    let count = columns ?? BackgroundTasksContent.columns(width: width - 2 * margin)
    return Array(repeating: GridItem(.flexible(), spacing: LLA.Metrics.tileGap), count: count)
  }

  private func grid(
    _ sections: BackgroundTasksContent.Sections, in thread: ConversationThread, columns: [GridItem]
  ) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        header
        VStack(alignment: .leading, spacing: LLA.Metrics.tileGap) {
          if let note = model.backgroundTaskNotes[thread.id] {
            Text(note).llaSmallMuted()
          }
          if !sections.running.isEmpty {
            LazyVGrid(columns: columns, spacing: LLA.Metrics.tileGap) {
              tiles(sections.running, in: thread)
            }
          }
          if !sections.ended.isEmpty {
            Text("Ended").font(LLAFont.smallStrong).foregroundStyle(LLA.Color.muted)
              .padding(.top, LLA.Space.s)
              .accessibilityIdentifier("background-ended")
              .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: LLA.Metrics.tileGap) {
              tiles(sections.ended, in: thread)
            }
          }
        }
        .padding(margin)
      }
    }
    .accessibilityIdentifier(scrollIdentifier ?? "background-tasks")
  }

  var body: some View {
    let sections = BackgroundTasksContent.sections(tasks)
    Group {
      if let thread, !tasks.isEmpty {
        GeometryReader { proxy in
          grid(sections, in: thread, columns: gridItems(width: proxy.size.width))
        }
      } else {
        VStack(spacing: 0) {
          header
          Text(BackgroundTasksContent.empty).llaSmallMuted().multilineTextAlignment(.center)
            .padding(margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("background-empty")
        }
      }
    }
    .task(
      id: SeenKey(
        threadId: thread?.id, failed: thread?.activity?.failedTasks ?? 0, onScreen: isOnScreen,
        showsItsDetail: showsItsDetail)
    ) {
      // Seen only once the thread's own rows are drawn, never over the previous detail.
      guard isOnScreen, showsItsDetail, let thread, (thread.activity?.failedTasks ?? 0) > 0 else {
        return
      }
      await model.markTasksSeen(threadId: thread.id)
    }
  }

  @ViewBuilder private func tiles(
    _ rows: [WorkspaceProtocol.BackgroundTask], in thread: ConversationThread
  ) -> some View {
    ForEach(rows, id: \.id) { row in
      tile(row, in: thread)
    }
  }

  private func tile(_ row: WorkspaceProtocol.BackgroundTask, in thread: ConversationThread) -> some View {
    var tile = BackgroundTaskTile(
      task: row, canStop: model.canStopBackgroundTasks(in: thread),
      stop: { Task { await model.stopBackgroundTask(id: row.id) } },
      showInTranscript: row.displayItemId == nil ? nil : { model.revealInTranscript(row) })
    #if os(iOS)
      tile.menus = menus
    #endif
    return tile
  }
}
