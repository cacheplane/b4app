import Foundation

/// What `thread.brief` says a thread's latest turn is doing, for the two that answer it: the
/// coordinator from its store and the phone's mirror from its copy.
public enum BriefRules {
  /// The turn is running, or has ended while agents it started still run: when the transcript draws the
  /// turn's line as running.
  public static func isWorking(_ turn: Turn) -> Bool {
    switch turn.status {
    case .submitting, .running, .waitingForUser, .stopping: true
    case .reconciling: false
    case .terminal: turn.openWork > 0
    }
  }

  /// Of one turn's items, those in progress with everything under and above them by
  /// `parentNativeItemId`, in the order given.
  public static func stepsInProgress(_ items: [DisplayItem]) -> [DisplayItem] {
    var byNative: [String: DisplayItem] = [:]
    var children: [String: [DisplayItem]] = [:]
    for item in items {
      if let native = item.nativeItemId, byNative[native] == nil { byNative[native] = item }
      if let parent = item.payload["parentNativeItemId"]?.stringValue {
        children[parent, default: []].append(item)
      }
    }
    let open = items.filter { $0.payload["status"]?.stringValue == "inProgress" }
    // Each walk stops at an item it has already taken, so parents that name each other end it.
    var under: Set<String> = []
    var waiting = open
    while let item = waiting.popLast() {
      guard under.insert(item.id).inserted, let native = item.nativeItemId else { continue }
      waiting += children[native] ?? []
    }
    var above: Set<String> = []
    for item in open {
      var current: DisplayItem? = item
      while let step = current, above.insert(step.id).inserted {
        current = step.payload["parentNativeItemId"]?.stringValue.flatMap { byNative[$0] }
      }
    }
    return items.filter { under.contains($0.id) || above.contains($0.id) }
  }
}
