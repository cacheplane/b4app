import SwiftUI
import WorkspaceProtocol

/// One view of the Mac's right panel, for the selected thread or none. The column's top row draws its
/// `title`, its `detail` after " · " and its `actions` trailing (`InspectorTopRow`); the panel its `body`.
@MainActor protocol InspectorPane {
  var id: String { get }
  var title: String { get }
  var systemImage: String { get }
  func isAvailable(model: WorkspaceModel, thread: ConversationThread?) -> Bool
  /// A few words beside the title ("2 running"), or none.
  func detail(model: WorkspaceModel, thread: ConversationThread?) -> String?
  /// The detail where that does not fit beside the title ("2").
  func shortDetail(model: WorkspaceModel, thread: ConversationThread?) -> String?
  /// Trailing in the header.
  func actions(model: WorkspaceModel, thread: ConversationThread?) -> AnyView
  func body(model: WorkspaceModel, thread: ConversationThread?, isOnScreen: Bool) -> AnyView
}

/// The thread's background tasks (`BackgroundTasksView`), with "Stop all" in the header.
struct TasksPane: InspectorPane {
  let id = "tasks"
  let title = "Background"
  let systemImage = "play.circle"

  func isAvailable(model: WorkspaceModel, thread: ConversationThread?) -> Bool { true }

  func detail(model: WorkspaceModel, thread: ConversationThread?) -> String? {
    BackgroundTasksContent.detail(running: thread?.activity?.runningTasks ?? 0)
  }

  func shortDetail(model: WorkspaceModel, thread: ConversationThread?) -> String? {
    guard let running = thread?.activity?.runningTasks, running > 0 else { return nil }
    return String(running)
  }

  func actions(model: WorkspaceModel, thread: ConversationThread?) -> AnyView {
    guard let thread else { return AnyView(EmptyView()) }
    return AnyView(StopAllButton(model: model, thread: thread))
  }

  func body(model: WorkspaceModel, thread: ConversationThread?, isOnScreen: Bool) -> AnyView {
    AnyView(BackgroundTasksView(model: model, thread: thread, isOnScreen: isOnScreen))
  }
}

/// The panes the right panel offers, in the order its strip shows them.
enum InspectorPanes {
  @MainActor static let all: [any InspectorPane] = [TasksPane()]

  @MainActor static func available(
    model: WorkspaceModel, thread: ConversationThread?
  ) -> [any InspectorPane] {
    all.filter { $0.isAvailable(model: model, thread: thread) }
  }

  /// The pane to show for the stored `paneId`.
  @MainActor static func chosen(
    _ paneId: String, model: WorkspaceModel, thread: ConversationThread?
  ) -> any InspectorPane {
    let panes = available(model: model, thread: thread)
    return panes.first { $0.id == paneId } ?? panes.first ?? TasksPane()
  }
}
