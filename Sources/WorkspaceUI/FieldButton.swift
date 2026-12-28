import Foundation

/// The Mac thread's one round button: Send while there is text the agent could take, else Stop while there is
/// work to stop, else a Send that cannot be pressed.
enum FieldButton: Equatable {
  case send(enabled: Bool)
  case stop(enabled: Bool)

  struct Input: Equatable {
    var hasText = false
    /// The agent could take a message now: no turn runs, or one that a message joins, and nothing about the
    /// thread stops it.
    var takesMessage = true
    /// A command is on its way, for a moment. It dims Send and never turns it into Stop, which would stop
    /// the turn under a press meant to send.
    var busy = false
    /// A message from this field is on its way, whose turn is not known yet.
    var sending = false
    /// A turn is active, or agents still work.
    var works = false
    /// The runtime has named the turn, and it is neither stopping nor of unknown outcome.
    var canStop = false
  }

  static func of(_ input: Input) -> FieldButton {
    if input.hasText, input.takesMessage { return .send(enabled: !input.busy && !input.sending) }
    if input.sending { return .stop(enabled: false) }
    if input.works { return .stop(enabled: input.canStop) }
    return .send(enabled: false)
  }

  var isStop: Bool {
    if case .stop = self { return true }
    return false
  }
}

/// Keeps Stop from being pressed for a second after the button turned into it from Send, whatever emptied the
/// field: the second press of a double click, or one meant for the Send that was there.
struct StopHold {
  static let interval: TimeInterval = 1

  private var threadId: String?
  private var wasStop: Bool?
  private(set) var turnedAt: Date?

  /// Notes what the button is drawn as. Another thread's button starts afresh.
  mutating func note(_ button: FieldButton, threadId: String, now: Date) {
    if threadId != self.threadId {
      self.threadId = threadId
      wasStop = nil
      turnedAt = nil
    }
    if button.isStop, wasStop == false { turnedAt = now }
    if !button.isStop { turnedAt = nil }
    wasStop = button.isStop
  }

  var until: Date? { turnedAt?.addingTimeInterval(Self.interval) }

  func holds(now: Date) -> Bool { until.map { now < $0 } ?? false }
}

/// The view's hold, noted while it is drawn, in the same pass as the change it holds for (`AnswerHoldBox`).
final class StopHoldBox {
  private(set) var value = StopHold()

  func note(_ button: FieldButton, threadId: String) { value.note(button, threadId: threadId, now: .now) }
  var holds: Bool { value.holds(now: .now) }
}
