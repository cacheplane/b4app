import Foundation

/// The words of a new thread's page, and, when they are about the owner's work, what makes them true.
struct Greeting: Equatable {
  struct Claim: Equatable {
    enum Kind { case waiting, question, failed, finished, working, quiet }
    var kind: Kind
    /// The threads it speaks of.
    var threadIds: Set<String> = []
    /// It says how many there are.
    var isCounted = false
    /// When the words are too old to be true ("just landed").
    var until: Date?
  }

  var text: String
  /// Nil for the clock's, which are always true.
  var claim: Claim?

  /// Whether the words still hold. Of work that is not known, only the clock's do.
  func isTrue(of work: WorkNow?, at now: Date = .now) -> Bool {
    guard let claim else { return true }
    guard let work, claim.until.map({ now < $0 }) ?? true else { return false }
    if claim.kind == .quiet { return work.isQuiet }
    let items = work.items(claim.kind)
    if claim.isCounted { return items.count == claim.threadIds.count }
    return items.contains { claim.threadIds.contains($0.threadId) }
  }
}

extension WorkNow {
  fileprivate func items(_ kind: Greeting.Claim.Kind) -> [Item] {
    switch kind {
    case .waiting: waiting
    case .question: waiting.filter(\.asks)
    case .failed: failed
    case .finished: finished
    case .working: working
    case .quiet: []
    }
  }
}

/// Picks what a new thread's page says each time it opens: news of the owner's work that it has not told yet, then a
/// particular day's own words, then about one time in three the work, and otherwise the hour's set, shuffled and used
/// up before any comes again. Never the same twice running. What it has said is kept only while the app runs.
@MainActor final class Greeter {
  /// The hours a set is for, ending before `to`, which is past midnight when it is less than `from`.
  struct Hours {
    var from: Int
    var to: Int
    var words: [String]

    func contains(_ hour: Int) -> Bool { from < to ? (from..<to).contains(hour) : hour >= from || hour < to }
  }

  struct Day {
    /// The calendar's: Sunday is 1.
    var weekdays: Set<Int>
    var hours: Range<Int>
    var words: String
  }

  /// The plain one first. At most 18 characters each, to be whole in the iPhone's title.
  static let clock: [Hours] = [
    Hours(
      from: 5, to: 7,
      words: ["Early start", "Up with the birds", "Quiet hours", "First one up", "A clean slate"]),
    Hours(
      from: 7, to: 12,
      words: [
        "Good morning", "What’s first?", "Fresh start", "Where to begin?", "Coffee first?", "Big plans?",
      ]),
    Hours(
      from: 12, to: 16,
      words: ["What’s next?", "Good afternoon", "Back at it", "Second wind?", "On a roll?", "What else?"]),
    Hours(
      from: 16, to: 18,
      words: ["Wrapping up?", "Home stretch", "One more thing", "Loose ends?", "A quick one?"]),
    Hours(
      from: 18, to: 22,
      words: [
        "Good evening", "After hours", "Evening shift", "Side project?", "Something fun?",
        "One for tomorrow?",
      ]),
    Hours(
      from: 22, to: 5,
      words: ["Still up?", "Night owl", "Midnight oil", "Can’t sleep?", "One last idea?", "The quiet shift"]),
  ]

  static let days: [Day] = [
    Day(weekdays: [2], hours: 7..<12, words: "Fresh week"),
    Day(weekdays: [6], hours: 16..<18, words: "Friday finish?"),
    Day(weekdays: [6], hours: 18..<22, words: "Happy Friday"),
    Day(weekdays: [7, 1], hours: 7..<16, words: "Weekend project?"),
    Day(weekdays: [1], hours: 18..<22, words: "Ready for Monday?"),
  ]

  /// The most characters that words about the work may have, a project's name included.
  static let longest = 22

  private struct News: Hashable {
    var kind: Greeting.Claim.Kind
    var threadId: String
    var turnId: String?
    /// When a thread that waits last moved on: one that asks again in the same turn has more to say.
    var at: Date?
  }

  private let random: (Range<Int>) -> Int
  private var last: String?
  private var told: Set<News> = []
  /// The start of the day each day's words were last said on.
  private var daysSaid: [String: Date] = [:]
  /// What is left of each set, by its first hour.
  private var left: [Int: [String]] = [:]

  init(random: @escaping (Range<Int>) -> Int = { Int.random(in: $0) }) { self.random = random }

  /// The first of the hour's set.
  static func plain(at now: Date, calendar: Calendar) -> Greeting {
    Greeting(text: hours(at: now, calendar).words[0])
  }

  /// What takes the place of words that are no longer true: the first of the hour's set, or the one after it.
  func settle(at now: Date, calendar: Calendar) -> Greeting {
    let set = Self.hours(at: now, calendar)
    let text = set.words.first { $0 != last } ?? set.words[0]
    left[set.from]?.removeAll { $0 == text }
    last = text
    return Greeting(text: text)
  }

  func next(at now: Date, calendar: Calendar, work: WorkNow?) -> Greeting {
    let greeting =
      work.flatMap { news(in: $0, at: now, calendar) } ?? day(at: now, calendar)
      ?? work.flatMap { random(0..<3) == 0 ? doing($0) : nil } ?? hour(at: now, calendar)
    last = greeting.text
    return greeting
  }

  /// With the account the work was of.
  func forget() {
    (last, told, daysSaid, left) = (nil, [], [:], [:])
  }

  // MARK: The clock

  private static func hours(at now: Date, _ calendar: Calendar) -> Hours {
    let hour = calendar.component(.hour, from: now)
    return clock.first { $0.contains(hour) } ?? clock[0]
  }

  private func hour(at now: Date, _ calendar: Calendar) -> Greeting {
    let set = Self.hours(at: now, calendar)
    var words = left[set.from] ?? []
    if words.isEmpty {
      words = set.words
      for index in words.indices.dropFirst().reversed() { words.swapAt(index, random(0..<index + 1)) }
      if words.last == last { words.swapAt(0, words.count - 1) }
    }
    // One left in the set may be what took a claim's place.
    if words.count > 1, words.last == last { words.swapAt(0, words.count - 1) }
    let text = words.removeLast()
    left[set.from] = words
    return Greeting(text: text)
  }

  private func day(at now: Date, _ calendar: Calendar) -> Greeting? {
    let (hour, weekday) = (calendar.component(.hour, from: now), calendar.component(.weekday, from: now))
    let today = calendar.startOfDay(for: now)
    guard let day = Self.days.first(where: { $0.weekdays.contains(weekday) && $0.hours.contains(hour) }),
      daysSaid[day.words] != today
    else { return nil }
    daysSaid[day.words] = today
    return Greeting(text: day.words)
  }

  // MARK: The work

  /// Of a kind with something untold, which tells all there is of it.
  private func news(in work: WorkNow, at now: Date, _ calendar: Calendar) -> Greeting? {
    let kinds: [(Greeting.Claim.Kind, [WorkNow.Item])] = [
      (.waiting, work.waiting), (.failed, work.failed), (.finished, work.finished),
    ]
    let all = kinds.map { kind, items in
      items.map {
        News(
          kind: kind, threadId: $0.threadId, turnId: $0.turnId, at: kind == .waiting ? $0.at : nil)
      }
    }
    told.formIntersection(all.joined())
    guard let index = all.firstIndex(where: { !told.isSuperset(of: $0) }) else { return nil }
    told.formUnion(all[index])
    let (kind, items) = kinds[index]
    let count = items.count == 1 ? "One" : "\(items.count)"
    let counted = Greeting.Claim(kind: kind, threadIds: Set(items.map(\.threadId)), isCounted: true)
    var named = counted
    named.isCounted = false

    let project = Self.project(of: items)
    var pool: [Greeting] = []
    func name(_ words: (String) -> String, _ claim: Greeting.Claim) {
      if let project { pool.append(Greeting(text: words(project), claim: claim)) }
    }
    // The first that was not just said.
    let plain: [Greeting]
    func say(_ words: String...) -> [Greeting] {
      words.map { Greeting(text: "\(count) \($0)", claim: counted) }
    }
    switch kind {
    case .waiting:
      name({ "\($0) needs you" }, named)
      let asking = items.filter(\.asks)
      if !asking.isEmpty {
        name(
          { "\($0) has a question" },
          Greeting.Claim(kind: .question, threadIds: Set(asking.map(\.threadId))))
      }
      plain = items.count == 1 ? say("needs you", "is waiting") : say("need you", "are waiting")
    case .failed:
      name({ "\($0) hit a snag" }, named)
      plain = say("hit a snag", "ran into trouble")
    default:
      name({ "Fresh from \($0)" }, named)
      if items.count == 1 { name({ "\($0) wrapped one up" }, named) }
      var recent: [Greeting] = []
      if let (words, until) = Self.when(items.map(\.at), now: now, calendar) {
        var claim = counted
        claim.until = until
        recent = [Greeting(text: "\(count) \(words)", claim: claim)]
      }
      if items.count > 1 { pool += recent }
      plain = recent + say("finished", "wrapped up")
    }
    return pick(pool) ?? plain.first { $0.text != last } ?? plain[0]
  }

  /// The one project that all of them are in.
  private static func project(of items: [WorkNow.Item]) -> String? {
    guard let name = items.first?.project, items.allSatisfy({ $0.project == name }) else { return nil }
    return name
  }

  /// Words for when they all ended, if that says something, and until when it is so.
  private static func when(_ ends: [Date?], now: Date, _ calendar: Calendar) -> (String, until: Date)? {
    let ends = ends.compactMap(\.self)
    guard let first = ends.min() else { return nil }
    if now.timeIntervalSince(first) < 3600 { return ("just landed", first.addingTimeInterval(3600)) }
    let today = calendar.startOfDay(for: now)
    guard (5..<12).contains(calendar.component(.hour, from: now)),
      let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
      let evening = calendar.date(bySettingHour: 22, minute: 0, second: 0, of: yesterday),
      let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now)
    else { return nil }
    return first >= evening ? ("finished overnight", noon) : nil
  }

  /// What is under way, or that nothing is; nil when there is something to see to and nothing under way.
  private func doing(_ work: WorkNow) -> Greeting? {
    if work.isQuiet {
      return pick(
        ["All quiet", "All caught up", "A blank page"].map { Greeting(text: $0, claim: .init(kind: .quiet)) })
    }
    guard !work.working.isEmpty else { return nil }
    var pool: [Greeting] = []
    let named = Dictionary(grouping: work.working.filter { $0.project != nil }) { $0.project ?? "" }
    // The busiest, and of two as busy the first by name.
    if let (project, items) = named.min(by: { ($1.value.count, $0.key) < ($0.value.count, $1.key) }) {
      let claim = Greeting.Claim(kind: .working, threadIds: Set(items.map(\.threadId)))
      pool += ["\(project) is on it", "Busy in \(project)"].map { Greeting(text: $0, claim: claim) }
    }
    let all = Set(work.working.map(\.threadId))
    if all.count > 1 || named.isEmpty {
      pool.append(
        Greeting(
          text: all.count == 1 ? "One agent on it" : "\(all.count) agents on it",
          claim: .init(kind: .working, threadIds: all, isCounted: true)))
    }
    if let near = work.working.first(where: { ($0.progress ?? 0) >= 0.75 && $0.project != nil }),
      let project = near.project
    {
      pool.append(
        Greeting(text: "\(project), nearly there", claim: .init(kind: .working, threadIds: [near.threadId])))
    }
    return pick(pool)
  }

  /// One that fits and was not just said.
  private func pick(_ pool: [Greeting]) -> Greeting? {
    let pool = pool.filter { $0.text.count <= Self.longest && $0.text != last }
    return pool.isEmpty ? nil : pool[random(0..<pool.count)]
  }
}
