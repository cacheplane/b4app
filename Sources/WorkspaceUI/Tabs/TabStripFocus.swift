import Foundation

/// Whether the iPhone's tab strip is in focus: bright while the owner uses it and for `linger` after
/// the last interaction, then at rest, dim and flat under the composer. A touch anywhere else rests
/// it at once. Kept by the strip's own view and never stored; the views only draw it.
struct TabStripFocus: Equatable, Sendable {
  /// How long the strip stays in focus after the last interaction.
  static let linger: Duration = .milliseconds(2500)

  private(set) var isFocused = true
  /// A finger is on the strip: it never rests under one.
  private(set) var isHeld = false
  /// Changes with every interaction, so a rest that waited on an earlier one is void.
  private(set) var interaction = 0

  /// The strip should rest once `linger` passes with no further interaction.
  var waits: Bool { isFocused && !isHeld }

  /// A momentary interaction: a tab switch, arriving on the thread, a tab starting to need the owner.
  mutating func wake() {
    isFocused = true
    interaction += 1
  }

  /// A finger came down on the strip.
  mutating func hold() {
    isHeld = true
    wake()
  }

  /// The finger left: the linger starts over.
  mutating func release() {
    isHeld = false
    wake()
  }

  /// The linger after `interaction` ran out. Does nothing when a later interaction replaced it.
  mutating func rest(after interaction: Int) {
    guard interaction == self.interaction, !isHeld else { return }
    isFocused = false
  }

  /// The owner turned to something else (a touch anywhere off the strip): it rests at once, and the
  /// linger that was running is void. A finger still on the strip keeps it in focus.
  mutating func turnAway() {
    guard !isHeld else { return }
    isFocused = false
    interaction += 1
  }

  /// A whole tab's opacity, over its own (a title that is not selected is already at 0.8): at rest the
  /// selected tab stays the brighter of the two, and a status mark dims with its tab, keeping its colour.
  static func opacity(active: Bool, focused: Bool) -> Double {
    if focused { return 1 }
    return active ? 0.65 : 0.55
  }
}

/// A finger that came down off the strip, read until it shows what it is. A tap, or a drag up or down,
/// means the owner turned to something else, and the strip rests. A sideways drag may be a swipe
/// between tabs (the pager's or the capsule's), whose landing brings the strip into focus: resting it
/// first made it dim and brighten within one swipe, so a sideways drag says nothing.
struct OffStripTouch: Equatable, Sendable {
  /// How far the finger moves before its direction counts.
  static let slop: Double = 10

  /// Nothing about this touch is decided yet.
  private(set) var isOpen = true

  /// The finger is (`dx`, `dy`) from where it came down. True when this move shows the owner turned
  /// away: the first move past the slop, and more up or down than sideways.
  mutating func moved(dx: Double, dy: Double) -> Bool {
    guard isOpen, max(abs(dx), abs(dy)) > Self.slop else { return false }
    isOpen = false
    return abs(dy) >= abs(dx)
  }

  /// As `moved`, for a drag down alone: one up or sideways decides the touch and says nothing.
  mutating func movedDown(dx: Double, dy: Double) -> Bool { moved(dx: dx, dy: dy) && dy > 0 }

  /// The finger lifted. True when it never moved past the slop: a tap, or a press, somewhere else.
  mutating func lifted() -> Bool {
    defer { isOpen = false }
    return isOpen
  }
}
