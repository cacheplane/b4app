import CoreFoundation
import Foundation

/// Hears the main run loop wake and wait, and gives each span between the two (`StallRule` says what one
/// is and is not). Only the apps start one, and it has no timer: between events it does nothing.
@MainActor final class MainThreadStalls {
  private let onSpan: (StallRule.Span) -> Void
  private let onWait: () -> Bool
  private var rule = StallRule()
  /// Both while it runs, none while it does not.
  private var observers: [CFRunLoopObserver] = []
  /// Time asleep is no stall, so the wall clock is one that stops with the device.
  private let origin = SuspendingClock.now

  /// `onWait` runs at every wait, after the span; true asks for one more turn of the loop at once. The first
  /// wait after `start` ends no span, and `onWait` runs at it all the same. The observers hold the meter
  /// weakly, so its owner keeps it; the meter holds both closures, so they hold its owner weakly.
  init(onSpan: @escaping (StallRule.Span) -> Void, onWait: @escaping () -> Bool = { false }) {
    self.onSpan = onSpan
    self.onWait = onWait
  }

  isolated deinit { stop() }

  /// Does nothing while it runs; starts again after `stop`.
  func start() {
    guard observers.isEmpty else { return }
    // First of all after the wake, and after Core Animation's own observer, of order 2,000,000, which
    // sends what the turn drew.
    observe(.afterWaiting, as: .woke, order: CFIndex.min)
    observe(.beforeWaiting, as: .waiting, order: 2_000_001)
  }

  /// Removes both observers and drops the span under way.
  func stop() {
    observers.forEach { CFRunLoopObserverInvalidate($0) }
    observers = []
    rule.drop()
  }

  private func observe(_ moment: CFRunLoopActivity, as activity: StallRule.Activity, order: CFIndex) {
    let observer = CFRunLoopObserverCreateWithHandler(nil, moment.rawValue, true, order) {
      [weak self] _, _ in
      MainActor.assumeIsolated { self?.note(activity) }
    }
    guard let observer else { return }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    observers.append(observer)
  }

  private func note(_ activity: StallRule.Activity) {
    let span = rule.note(activity, at: reading())
    guard activity == .waiting else { return }
    if let span { onSpan(span) }
    // `onSpan` may have stopped the meter.
    guard !observers.isEmpty, onWait() else { return }
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }

  private func reading() -> StallRule.Reading {
    StallRule.Reading(
      wall: origin.duration(to: SuspendingClock.now),
      cpu: .nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))))
  }
}
