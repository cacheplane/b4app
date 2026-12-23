import SwiftUI
import WorkspaceProtocol

extension View {
  /// A thread's organization actions, shared by every row and card that stands for a thread: the context
  /// menu (Rename, Pin, Mark as Unread, Archive, Delete), the rename alert and the delete confirmation.
  /// Archiving never stops a turn (spec 3.3).
  ///
  /// `hide` is a phone card's: "Hide card" leads its menu, and a swipe to the left shows Hide, or hides at
  /// once when it goes all the way. `swipes` is a plain row's, which on the phone has Pin, Archive and
  /// Delete to its left and Mark as Unread to its right. On the phone the menu's items are accessibility
  /// actions too, but for those a row's swipes already are.
  func threadRowActions(
    model: WorkspaceModel, thread: ConversationThread, hide: (() -> Void)? = nil, swipes: Bool = false
  ) -> some View {
    modifier(ThreadRowActions(model: model, thread: thread, hide: hide, swipes: swipes))
  }
}

private struct ThreadRowActions: ViewModifier {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread
  let hide: (() -> Void)?
  let swipes: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var renaming = false
  @State private var newTitle = ""
  @State private var deleting: ConversationThread?

  func body(content: Content) -> some View {
    content
      .contextMenu {
        if let hide {
          Button("Hide card", systemImage: "eye.slash", action: hide)
          Divider()
        }
        renameButton
        pinButton
        unreadButton
        archiveButton
        Divider()
        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = thread }
      }
      #if os(iOS)
        // Listed last to first, so given in reverse to read in the menu's order.
        .accessibilityActions {
          if !swipes {
            Button("Delete…") { deleting = thread }
            archiveButton
            unreadButton
            pinButton
          }
          renameButton
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: hide != nil) {
          if let hide {
            // Destructive, so the card goes on off the side as its row closes rather than sliding back
            // first: `hide` takes it out of the list at once. The tint covers the role's red. The system
            // closes a destructive action's row by sliding the others, so under Reduce Motion it is plain.
            Button(
              "Hide", systemImage: "eye.slash", role: reduceMotion ? nil : .destructive, action: hide
            )
            .tint(LLA.Color.muted)
            .accessibilityIdentifier("swipe-hide")
          } else if swipes {
            // Not `role: .destructive`, which would remove the row before the confirmation is answered.
            Button("Delete", systemImage: "trash") { deleting = thread }
            .tint(.red)
            .accessibilityIdentifier("swipe-delete")
            archiveButton.tint(LLA.Color.muted)
            pinButton.tint(LLA.Color.accent)
          }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
          if swipes { unreadButton.tint(LLA.Color.ink) }
        }
      #endif
      .deleteThreadAlert(model: model, thread: $deleting)
      .alert("Rename thread", isPresented: $renaming) {
        TextField("Title", text: $newTitle)
        Button("Rename") { Task { await model.updateThread(id: thread.id, title: newTitle) } }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("The title is local to this app; the runtime's own history is not changed.")
      }
  }

  private var renameButton: some View {
    Button("Rename…", systemImage: "pencil") {
      newTitle = thread.title
      renaming = true
    }
  }

  private var pinButton: some View {
    Button(thread.pinned ? "Unpin" : "Pin", systemImage: thread.pinned ? "pin.slash" : "pin") {
      Task { await model.updateThread(id: thread.id, pinned: !thread.pinned) }
    }
  }

  @ViewBuilder private var unreadButton: some View {
    if model.canMarkUnread(thread) {
      Button("Mark as Unread", systemImage: "circle.fill") {
        Task { await model.markUnread(id: thread.id) }
      }
    }
  }

  private var archiveButton: some View {
    Button(
      thread.archived ? "Unarchive" : "Archive",
      systemImage: thread.archived ? "tray.and.arrow.up" : "archivebox"
    ) {
      Task { await model.updateThread(id: thread.id, archived: !thread.archived) }
    }
  }
}
