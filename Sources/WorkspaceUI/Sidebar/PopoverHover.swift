import Foundation

/// Which row's popover is open in one window, from the pointer's events and the time. A value type:
/// every event returns nothing and changes `shown`; `deadline` says when to call `tick` next.
struct PopoverHover: Equatable {
  static let openDelay: TimeInterval = 0.5
  static let closeDelay: TimeInterval = 0.15

  /// What `tick` does once its time comes. Opening waits only while nothing is shown, and closing
  /// only while something is, so there is never more than one.
  private enum Pending: Equatable {
    case open(String, at: Date)
    case close(at: Date)
  }

  /// The thread whose popover is open.
  private(set) var shown: String?
  private var pending: Pending?
  /// The row the pointer is on. It stays set through a dismiss, so the row under the pointer opens
  /// nothing until the pointer has left it and entered again.
  private var pointerRow: String?
  private var pointerInPopover = false
  /// The rows whose thread needed the owner when the rows last changed.
  private var needingOwner: Set<String> = []

  /// When `tick` next has something to do, if it does.
  var deadline: Date? {
    switch pending {
    case .open(_, let at), .close(let at): at
    case nil: nil
    }
  }

  /// The pointer entered or left a row. `selected` is the window's selected thread.
  mutating func rowHover(_ threadId: String, inside: Bool, selected: String?, now: Date) {
    if inside {
      enterRow(threadId, selected: selected, now: now)
    } else if pointerRow == threadId {
      let wasOver = pointerIsOver
      pointerRow = nil
      if shown == nil { pending = nil }
      closeIfLeft(wasOver: wasOver, now: now)
    }
  }

  /// The pointer entered or left the popover.
  mutating func popoverHover(inside: Bool, now: Date) {
    // A popover that has closed may still send its last events.
    guard shown != nil else { return }
    let wasOver = pointerIsOver
    pointerInPopover = inside
    if inside {
      pending = nil
    } else {
      closeIfLeft(wasOver: wasOver, now: now)
    }
  }

  /// A row was clicked, the list scrolled, a menu opened, or the window stopped being key.
  mutating func dismiss() {
    shown = nil
    pending = nil
    pointerInPopover = false
  }

  /// VoiceOver's "Show details": opens the row's popover, or closes it if it is the one open.
  mutating func toggle(_ threadId: String, selected: String?) {
    if shown == threadId {
      dismiss()
    } else if threadId != selected {
      shown = threadId
      pending = nil
      // The popover moves away from a pointer that was in it, whose leave must not close it.
      pointerInPopover = false
    }
  }

  /// The rows the list draws now, the selection, and which of the rows need the owner: closes a popover
  /// whose row is gone or selected, and one whose thread has stopped needing the owner. Its answers are
  /// done with, and what it would offer next must not take the place of the button just pressed.
  mutating func rowsChanged(_ threadIds: Set<String>, selected: String?, needingOwner: Set<String>) {
    func mayShow(_ threadId: String) -> Bool {
      threadIds.contains(threadId) && threadId != selected
    }
    if let shown, !mayShow(shown) || (self.needingOwner.contains(shown) && !needingOwner.contains(shown)) {
      dismiss()
    }
    self.needingOwner = needingOwner
    if case .open(let threadId, _) = pending, !mayShow(threadId) { pending = nil }
    // A row that is gone may never send its leave.
    if let row = pointerRow, !threadIds.contains(row) { pointerRow = nil }
  }

  /// Time passed: opens a rested row's popover, closes one the pointer has left.
  mutating func tick(now: Date) {
    guard let deadline, now >= deadline else { return }
    switch pending {
    case .open(let threadId, _):
      shown = threadId
      pending = nil
    case .close:
      dismiss()
    case nil:
      break
    }
  }

  /// Whether the pointer is on the shown row or in its popover.
  private var pointerIsOver: Bool {
    shown != nil && (pointerRow == shown || pointerInPopover)
  }

  private mutating func enterRow(_ threadId: String, selected: String?, now: Date) {
    guard pointerRow != threadId else { return }
    let wasOver = pointerIsOver
    pointerRow = threadId
    // The popover never covers the list, so a pointer on a row is not in it, even if the popover's
    // own leave comes later.
    pointerInPopover = false
    if threadId == selected {
      if shown == nil || shown == threadId {
        dismiss()
      } else {
        closeIfLeft(wasOver: wasOver, now: now)
      }
    } else if shown != nil {
      shown = threadId
      pending = nil
    } else {
      pending = .open(threadId, at: now.addingTimeInterval(Self.openDelay))
    }
  }

  /// Starts the close delay if the pointer has just left the shown row and its popover. One that was
  /// on neither (a popover opened by "Show details") starts nothing.
  private mutating func closeIfLeft(wasOver: Bool, now: Date) {
    if wasOver, !pointerIsOver {
      pending = .close(at: now.addingTimeInterval(Self.closeDelay))
    }
  }
}
