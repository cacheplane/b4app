import SwiftUI
import WorkspaceProtocol

/// The thread being renamed, with its new title as it is typed, and the thread whose deletion is being
/// confirmed. On the Mac each row or card has its own; on the phone the list has one for all of them, given
/// in the environment, so an alert outlives the row it was opened from.
@MainActor @Observable final class ThreadAlerts {
  var renaming: ConversationThread?
  var newTitle = ""
  var deleting: ConversationThread?

  /// Closes what asks about a thread that is no longer among `threads`.
  func drop(missingFrom threads: [ConversationThread]) {
    func isGone(_ thread: ConversationThread?) -> Bool {
      guard let thread else { return false }
      return !threads.contains { $0.id == thread.id }
    }
    if isGone(renaming) { renaming = nil }
    if isGone(deleting) { deleting = nil }
  }
}

/// An answer in a row's menu. An open menu never changes, so `press` is what asks whether it can be sent.
struct RowAnswer {
  let button: CardButton
  let disabled: Bool
  let press: () -> Void
}

extension View {
  /// The rename alert and the delete confirmation for `alerts`.
  func threadAlerts(_ alerts: ThreadAlerts, model: WorkspaceModel) -> some View {
    modifier(ThreadAlertsModifier(alerts: alerts, model: model))
  }

  /// A thread's organization actions, shared by every row and card that stands for a thread: the context
  /// menu (Rename, Pin, Mark as Unread, Archive, Delete), the rename alert and the delete confirmation,
  /// which on the phone the list shows (`threadAlerts`). Archiving never stops a turn (spec 3.3).
  ///
  /// `hide` is a phone card's: "Hide card" leads its menu, and a swipe to the left shows Hide, or hides at
  /// once when it goes all the way. `swipes` is a plain row's, which on the phone has Pin, Archive and
  /// Delete to its left and Mark as Unread to its right. On the phone the menu's items are accessibility
  /// actions too, but for those a row's swipes already are. `answers` are a hidden card's, first in its
  /// row's menu, and `preview` is what a held row of the phone's shows above it.
  func threadRowActions(
    model: WorkspaceModel, thread: ConversationThread, hide: (() -> Void)? = nil, swipes: Bool = false,
    answers: [RowAnswer] = [], preview: SidebarPreview? = nil
  ) -> some View {
    modifier(
      ThreadRowActions(
        model: model, thread: thread, hide: hide, swipes: swipes, answers: answers, preview: preview))
  }
}

private struct ThreadAlertsModifier: ViewModifier {
  @Bindable var alerts: ThreadAlerts
  let model: WorkspaceModel

  func body(content: Content) -> some View {
    content
      .deleteThreadAlert(model: model, thread: $alerts.deleting)
      .alert(
        "Rename thread",
        isPresented: Binding(
          get: { alerts.renaming != nil }, set: { if !$0 { alerts.renaming = nil } }),
        presenting: alerts.renaming
      ) { thread in
        TextField("Title", text: $alerts.newTitle)
        Button("Rename") { Task { await model.updateThread(id: thread.id, title: alerts.newTitle) } }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("The title is local to this app; the runtime's own history is not changed.")
      }
  }
}

private struct ThreadRowActions: ViewModifier {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread
  let hide: (() -> Void)?
  let swipes: Bool
  let answers: [RowAnswer]
  let preview: SidebarPreview?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  #if os(iOS)
    @Environment(ThreadAlerts.self) private var alerts
  #else
    @State private var alerts = ThreadAlerts()
  #endif

  func body(content: Content) -> some View {
    held(content)
      #if os(iOS)
        // Listed last to first, so given in reverse to read in the menu's order.
        .accessibilityActions {
          if !swipes {
            Button("Delete…") { alerts.deleting = thread }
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
              "Hide", systemImage: Glyph.hideCard.symbol, role: reduceMotion ? nil : .destructive,
              action: hide
            )
            .tint(LLA.Color.muted)
            .accessibilityIdentifier("swipe-hide")
          } else if swipes {
            // Not `role: .destructive`, which would remove the row before the confirmation is answered.
            Button("Delete", systemImage: Glyph.delete.symbol) { alerts.deleting = thread }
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
      #if os(macOS)
        .threadAlerts(alerts, model: model)
      #endif
  }

  /// A row always has a preview and a card never one, so neither changes what it is.
  @ViewBuilder private func held(_ content: Content) -> some View {
    if let preview {
      content.contextMenu(menuItems: { menu }, preview: { preview })
    } else {
      content.contextMenu { menu }
    }
  }

  @ViewBuilder private var menu: some View {
    if let hide {
      Button("Hide card", systemImage: Glyph.hideCard.symbol, action: hide)
      Divider()
    }
    if !answers.isEmpty {
      ForEach(Array(answers.enumerated()), id: \.offset) { _, answer in
        Button(answer.button.title, action: answer.press).disabled(answer.disabled)
      }
      Divider()
    }
    renameButton
    pinButton
    unreadButton
    archiveButton
    Divider()
    Button("Delete…", systemImage: Glyph.delete.symbol, role: .destructive) { alerts.deleting = thread }
  }

  private var renameButton: some View {
    Button("Rename…", systemImage: Glyph.rename.symbol) {
      alerts.newTitle = thread.title
      alerts.renaming = thread
    }
  }

  private var pinButton: some View {
    Button(thread.pinned ? "Unpin" : "Pin", systemImage: (thread.pinned ? Glyph.unpin : .pin).symbol) {
      Task { await model.updateThread(id: thread.id, pinned: !thread.pinned) }
    }
  }

  @ViewBuilder private var unreadButton: some View {
    if model.canMarkUnread(thread) {
      Button("Mark as Unread", systemImage: Glyph.markUnread.symbol) {
        Task { await model.markUnread(id: thread.id) }
      }
    }
  }

  private var archiveButton: some View {
    Button(
      thread.archived ? "Unarchive" : "Archive",
      systemImage: (thread.archived ? Glyph.unarchive : .archive).symbol
    ) {
      Task { await model.updateThread(id: thread.id, archived: !thread.archived) }
    }
  }
}
