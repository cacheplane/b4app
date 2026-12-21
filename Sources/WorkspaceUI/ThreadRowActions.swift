import SwiftUI
import WorkspaceProtocol

extension View {
  /// A thread's organization actions, shared by every row that stands for a thread: the context menu
  /// (Rename, Pin, Mark as Unread, Archive, Delete), the rename alert and the delete confirmation.
  /// Archiving never stops a turn (spec 3.3).
  func threadRowActions(model: WorkspaceModel, thread: ConversationThread) -> some View {
    modifier(ThreadRowActions(model: model, thread: thread))
  }
}

private struct ThreadRowActions: ViewModifier {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread
  @State private var renaming = false
  @State private var newTitle = ""
  @State private var deleting: ConversationThread?

  func body(content: Content) -> some View {
    content
      .contextMenu {
        Button("Rename…", systemImage: "pencil") {
          newTitle = thread.title
          renaming = true
        }
        Button(thread.pinned ? "Unpin" : "Pin", systemImage: thread.pinned ? "pin.slash" : "pin") {
          Task { await model.updateThread(id: thread.id, pinned: !thread.pinned) }
        }
        if model.canMarkUnread(thread) {
          Button("Mark as Unread", systemImage: "circle.fill") {
            Task { await model.markUnread(id: thread.id) }
          }
        }
        Button(
          thread.archived ? "Unarchive" : "Archive",
          systemImage: thread.archived ? "tray.and.arrow.up" : "archivebox"
        ) {
          Task { await model.updateThread(id: thread.id, archived: !thread.archived) }
        }
        Divider()
        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = thread }
      }
      .deleteThreadAlert(model: model, thread: $deleting)
      .alert("Rename thread", isPresented: $renaming) {
        TextField("Title", text: $newTitle)
        Button("Rename") { Task { await model.updateThread(id: thread.id, title: newTitle) } }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("The title is local to this app; the runtime's own history is not changed.")
      }
  }
}
