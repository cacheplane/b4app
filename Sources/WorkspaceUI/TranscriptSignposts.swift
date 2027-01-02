import WorkspaceProtocol
import os

/// The transcript's marks for a recording in Instruments: when a thread is opened, read, changed by an event,
/// projected, drawn as a card and revealed, with sizes. A mark takes a name written in the source, numbers and
/// an event's kind, so nothing that was said, named or run can be put in one. The app keeps and sends none.
///
/// `project` is the rows being worked out, without their layout, and `reveal` is text handed to the view,
/// not a drawn frame.
enum TranscriptSignposts {
  private static let signposter = OSSignposter(subsystem: "com.cacheplane.b4app", category: "transcript")

  /// Starts an interval, which its `end` closes. Each has an id of its own, so two of one name can overlap.
  static func begin(_ name: StaticString, _ kind: EventKind? = nil) -> Interval {
    #if DEBUG
      probe?.hear(Probe.Mark(phase: .began, name: name.description, kind: kind))
    #endif
    let id = signposter.makeSignpostID()
    guard let kind else { return Interval(name, signposter.beginInterval(name, id: id)) }
    return Interval(name, signposter.beginInterval(name, id: id, "\(kind.rawValue, privacy: .public)"))
  }

  static func event(_ name: StaticString) {
    #if DEBUG
      probe?.hear(Probe.Mark(phase: .event, name: name.description))
    #endif
    signposter.emitEvent(name)
  }

  final class Interval {
    private let name: StaticString
    /// Nil once it has ended.
    private var state: OSSignpostIntervalState?

    fileprivate init(_ name: StaticString, _ state: OSSignpostIntervalState) {
      self.name = name
      self.state = state
    }

    /// Only the first call counts, so a `defer` can end what an early return left.
    func end(_ first: Int? = nil, _ second: Int? = nil) {
      guard let state else { return }
      self.state = nil
      #if DEBUG
        let values = [first, second].compactMap(\.self)
        probe?.hear(Probe.Mark(phase: .ended, name: name.description, values: values))
      #endif
      if let first, let second {
        signposter.endInterval(name, state, "\(first, privacy: .public) \(second, privacy: .public)")
      } else if let value = first ?? second {
        signposter.endInterval(name, state, "\(value, privacy: .public)")
      } else {
        signposter.endInterval(name, state)
      }
    }
  }

  #if DEBUG
    /// Hears the marks made under it, for the tests: the system keeps none that nobody is recording.
    final class Probe {
      struct Mark: Equatable {
        enum Phase { case began, ended, event }
        var phase: Phase
        var name: String
        var kind: EventKind? = nil
        var values: [Int] = []
      }

      private(set) var marks: [Mark] = []

      fileprivate func hear(_ mark: Mark) { marks.append(mark) }
    }

    /// A task's own, so suites that run beside one another do not hear each other.
    @TaskLocal static var probe: Probe?
  #endif
}
