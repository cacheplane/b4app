import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// What a new thread's page says: by the hour, and by what the owner's agents are doing.
@Suite @MainActor struct NewThreadGreetingTests {
  private static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    return calendar
  }()

  /// 2026-12-29, a Tuesday, unless another day is given.
  private static func at(_ hour: Int, _ minute: Int = 0, day: Int = 29) -> Date {
    calendar.date(
      from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
  }

  /// Gives the scripted numbers in turn, then `last` (kept in range) for ever.
  private final class Script {
    private var numbers: [Int]
    private let last: Int
    init(_ numbers: [Int], then last: Int) { (self.numbers, self.last) = (numbers, last) }
    func next(_ range: Range<Int>) -> Int {
      min(numbers.isEmpty ? last : numbers.removeFirst(), range.upperBound - 1)
    }
  }

  /// One whose every draw is `last`: with 2, "one in three" never comes.
  private static func greeter(_ numbers: [Int] = [], then last: Int = 2) -> Greeter {
    let script = Script(numbers, then: last)
    return Greeter { script.next($0) }
  }

  private static func item(
    _ id: String, _ project: String? = "hub", turn: String = "t1", asks: Bool = false, at: Date? = nil,
    progress: Double? = nil
  ) -> WorkNow.Item {
    WorkNow.Item(threadId: id, turnId: turn, project: project, asks: asks, at: at, progress: progress)
  }

  private static func say(_ greeter: Greeter, _ work: WorkNow?, at now: Date = at(13)) -> String {
    greeter.next(at: now, calendar: calendar, work: work).text
  }

  private static func isClock(_ text: String) -> Bool { Greeter.clock.contains { $0.words.contains(text) } }

  // MARK: The clock

  @Test(arguments: [
    (5, "Early start"), (6, "Early start"), (7, "Good morning"), (11, "Good morning"), (12, "What’s next?"),
    (16, "Wrapping up?"), (18, "Good evening"), (22, "Still up?"), (0, "Still up?"), (4, "Still up?"),
  ])
  func eachHourHasItsPlainGreeting(_ hour: Int, _ words: String) {
    #expect(Greeter.plain(at: Self.at(hour), calendar: Self.calendar) == Greeting(text: words))
  }

  @Test func aHalfHourZoneHasItsOwnHours() throws {
    var kolkata = Self.calendar
    kolkata.timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
    // 07:15 there.
    let now = Date(timeIntervalSince1970: 1_798_508_700)
    #expect(Greeter.plain(at: now, calendar: kolkata).text == "Good morning")
  }

  @Test func everyGreetingFitsThePhonesTitle() {
    let words = Greeter.clock.flatMap(\.words) + Greeter.days.map(\.words)
    #expect(words.count == 39)
    #expect(Set(words).count == words.count)
    #expect(words.allSatisfy { $0.count <= 18 && !$0.contains("'") })
  }

  @Test func aSetIsUsedUpBeforeAnyComesAgain() {
    for _ in 0..<20 {
      let greeter = Greeter { $0 == 0..<3 ? 2 : Int.random(in: $0) }
      let said = (0..<12).map { _ in Self.say(greeter, nil) }
      #expect(Set(said.prefix(6)).count == 6)
      #expect(Set(said.suffix(6)).count == 6)
      #expect(said[5] != said[6])
    }
  }

  @Test func aDaysOwnComesFirstAndOnce() {
    let greeter = Self.greeter()
    // Friday, the first of January and the eighth.
    #expect(Self.say(greeter, nil, at: Self.at(19, day: 32)) == "Happy Friday")
    #expect(Self.isClock(Self.say(greeter, nil, at: Self.at(20, day: 32))))
    #expect(Self.say(greeter, nil, at: Self.at(19, day: 39)) == "Happy Friday")
  }

  @Test(arguments: [
    (28, 8, "Fresh week"), (32, 17, "Friday finish?"), (33, 9, "Weekend project?"),
    (34, 15, "Weekend project?"),
    (34, 18, "Ready for Monday?"),
  ])
  func particularDays(_ day: Int, _ hour: Int, _ words: String) {
    #expect(Self.say(Self.greeter(), nil, at: Self.at(hour, day: day)) == words)
  }

  @Test func theWeekendsIsOnceADayAcrossItsHours() {
    let greeter = Self.greeter()
    #expect(Self.say(greeter, nil, at: Self.at(9, day: 33)) == "Weekend project?")
    #expect(Self.isClock(Self.say(greeter, nil, at: Self.at(13, day: 33))))
    #expect(Self.say(greeter, nil, at: Self.at(13, day: 34)) == "Weekend project?")
  }

  // MARK: News

  @Test func whatNeedsTheOwnerIsNewsOnce() {
    let greeter = Self.greeter(then: 0)
    // Draws of 0 would say the work, but a thread that waits is none of its kinds.
    let work = WorkNow(waiting: [Self.item("a")])
    #expect(Self.say(greeter, work) == "hub needs you")
    #expect(Self.isClock(Self.say(greeter, work)))
    #expect(Self.say(greeter, WorkNow(waiting: [Self.item("a", turn: "t2")])) == "hub needs you")
  }

  @Test func aQuestionCanBeSaidAsOne() {
    let asks = WorkNow(waiting: [Self.item("a", asks: true)])
    #expect(Self.say(Self.greeter(then: 0), asks) == "hub needs you")
    #expect(Self.say(Self.greeter(then: 1), asks) == "hub has a question")
    #expect(Self.say(Self.greeter(then: 1), WorkNow(waiting: [Self.item("a")])) == "hub needs you")
  }

  @Test func newsComesMostPressingFirst() {
    let greeter = Self.greeter(then: 0)
    let work = WorkNow(
      waiting: [Self.item("a")], failed: [Self.item("b", "b4app")], finished: [Self.item("c", "website")])
    #expect(
      (0..<3).map { _ in Self.say(greeter, work) } == [
        "hub needs you", "b4app hit a snag", "Fresh from website",
      ])
  }

  @Test func severalProjectsAreCounted() {
    let three = [Self.item("a"), Self.item("b"), Self.item("c", "b4app")]
    #expect(Self.say(Self.greeter(), WorkNow(waiting: three)) == "3 need you")
    #expect(Self.say(Self.greeter(), WorkNow(failed: three)) == "3 hit a snag")
    #expect(Self.say(Self.greeter(), WorkNow(waiting: [Self.item("a", nil)])) == "One needs you")
    #expect(Self.say(Self.greeter(), WorkNow(failed: [Self.item("a", nil)])) == "One hit a snag")
    #expect(
      Self.say(Self.greeter(then: 0), WorkNow(waiting: [Self.item("a"), Self.item("b")])) == "hub needs you")
  }

  @Test func aNameTooLongIsNotSaid() {
    let long = String(repeating: "m", count: 30)
    #expect(Self.say(Self.greeter(), WorkNow(waiting: [Self.item("a", long)])) == "One needs you")
    // 12 and " needs you" are 22; the question's words are longer, so they are left out.
    let twelve = String(repeating: "m", count: 12)
    let asks = WorkNow(waiting: [Self.item("a", twelve, asks: true)])
    #expect(Self.say(Self.greeter(then: 1), asks) == "\(twelve) needs you")
  }

  @Test func whatFinishedSaysWhen() {
    func two(_ at: Date) -> WorkNow {
      WorkNow(finished: [Self.item("a", at: at), Self.item("b", "b4app", at: at)])
    }
    #expect(Self.say(Self.greeter(), two(Self.at(12, 40))) == "2 just landed")
    #expect(Self.say(Self.greeter(), two(Self.at(10))) == "2 finished")
    #expect(Self.say(Self.greeter(), two(Self.at(23, 10, day: 28)), at: Self.at(8)) == "2 finished overnight")
    #expect(Self.say(Self.greeter(), two(Self.at(21, 10, day: 28)), at: Self.at(8)) == "2 finished")
    #expect(Self.say(Self.greeter(), two(Self.at(23, 10, day: 28)), at: Self.at(13)) == "2 finished")
    #expect(Self.say(Self.greeter(then: 1), WorkNow(finished: [Self.item("a")])) == "hub wrapped one up")
    // "wrapped one up" is of one only.
    let both = WorkNow(finished: [Self.item("a"), Self.item("b")])
    #expect(Self.say(Self.greeter(then: 1), both) == "Fresh from hub")
  }

  /// Two loose threads one after the other, and any two items whose first words would be the same.
  @Test func newsIsNotInTheSameWordsTwiceRunning() {
    func said(_ work: (String) -> WorkNow) -> [String] {
      let greeter = Self.greeter()
      return ["a", "b", "c"].map { Self.say(greeter, work($0)) }
    }
    #expect(
      said { WorkNow(waiting: [Self.item($0, nil)]) } == ["One needs you", "One is waiting", "One needs you"])
    #expect(
      said { WorkNow(failed: [Self.item($0, nil)]) } == [
        "One hit a snag", "One ran into trouble", "One hit a snag",
      ])
    #expect(
      said { WorkNow(finished: [Self.item($0, nil)]) } == ["One finished", "One wrapped up", "One finished"])
    let two = { WorkNow(waiting: [Self.item($0), Self.item("z", "b4app", turn: $0)]) }
    #expect(said(two) == ["2 need you", "2 are waiting", "2 need you"])
  }

  /// A thread that asks again in the same turn moved on in between.
  @Test func asksAgainIsNews() {
    let greeter = Self.greeter(then: 0)
    let asked = Self.item("a", at: Self.at(12))
    #expect(Self.say(greeter, WorkNow(waiting: [asked])) == "hub needs you")
    #expect(Self.isClock(Self.say(greeter, WorkNow(waiting: [asked]))))
    #expect(Self.say(greeter, WorkNow(waiting: [Self.item("a", at: Self.at(12, 30))])) == "hub needs you")
  }

  /// "Just landed" is true for an hour, and "overnight" until noon.
  @Test func whenItFinishedStopsBeingSaid() {
    func next(_ end: Date, at now: Date) -> Greeting {
      let work = WorkNow(finished: [Self.item("a", nil, at: end)])
      let greeting = Self.greeter().next(at: now, calendar: Self.calendar, work: work)
      #expect(greeting.isTrue(of: work, at: now))
      #expect(greeting.claim?.until.map { greeting.isTrue(of: work, at: $0) } != true)
      return greeting
    }
    let landed = next(Self.at(12, 40), at: Self.at(13))
    #expect(landed.text == "One just landed" && landed.claim?.until == Self.at(13, 40))
    let night = next(Self.at(23, 10, day: 28), at: Self.at(8))
    #expect(night.text == "One finished overnight" && night.claim?.until == Self.at(12))
    #expect(next(Self.at(10), at: Self.at(13)).claim?.until == nil)
  }

  // MARK: The work

  @Test func theWorkIsSaidAboutOneTimeInThree() {
    let work = WorkNow(working: ["a", "b", "c"].map { Self.item($0) } + [Self.item("d", "b4app")])
    #expect(Self.say(Self.greeter([0]), work) == "4 agents on it")
    #expect(Self.isClock(Self.say(Self.greeter([1]), work)))
    #expect(Self.isClock(Self.say(Self.greeter([2]), work)))
    #expect(Self.say(Self.greeter([0, 0]), WorkNow(working: [Self.item("a")])) == "hub is on it")
    #expect(Self.say(Self.greeter([0, 1]), WorkNow(working: [Self.item("a")])) == "Busy in hub")
    #expect(Self.say(Self.greeter([0]), WorkNow(working: [Self.item("a", nil)])) == "One agent on it")
  }

  @Test func nearlyThereNeedsAPlanThreeQuartersDone() {
    func words(_ progress: Double?) -> Set<String> {
      let work = WorkNow(working: [Self.item("a", progress: progress)])
      return Set((0..<9).map { Self.say(Self.greeter([0, $0]), work) })
    }
    #expect(words(0.75).contains("hub, nearly there"))
    #expect(!words(0.5).contains("hub, nearly there"))
    #expect(!words(nil).contains("hub, nearly there"))
  }

  @Test func quietIsSaidOnlyWhenAllIsQuiet() {
    let quiet = Set((0..<9).map { Self.say(Self.greeter([0, $0]), WorkNow()) })
    #expect(quiet == ["All quiet", "All caught up", "A blank page"])
    #expect(!WorkNow(tasks: 1).isQuiet)
    let greeter = Self.greeter(then: 0)
    let unread = WorkNow(finished: [Self.item("a")])
    #expect(Self.say(greeter, unread) == "Fresh from hub")
    #expect((0..<20).allSatisfy { _ in Self.isClock(Self.say(greeter, unread)) })
  }

  @Test func theSameIsNeverSaidTwiceRunning() {
    let greeter = Greeter { Int.random(in: $0) }
    let work = WorkNow(working: [Self.item("a", nil)])
    let said = (0..<300).map { _ in Self.say(greeter, work) }
    #expect(zip(said, said.dropFirst()).allSatisfy { $0 != $1 })
    #expect(said.contains("One agent on it"))
  }

  /// The hour's own words take the place of a claim, but not words that were just said, and they count as said.
  @Test func thePlainWordsAreNotSaidTwiceRunning() {
    let greeter = Self.greeter()
    #expect(greeter.settle(at: Self.at(8), calendar: Self.calendar).text == "Good morning")
    #expect(greeter.settle(at: Self.at(8), calendar: Self.calendar).text == "What’s first?")
    for _ in 0..<20 {
      let greeter = Greeter()
      let settled = greeter.settle(at: Self.at(8), calendar: Self.calendar).text
      #expect(Self.say(greeter, nil, at: Self.at(8)) != settled)
    }
  }

  @Test func withNothingKnownThereIsOnlyTheClock() {
    let greeter = Self.greeter(then: 0)
    for _ in 0..<50 {
      #expect(greeter.next(at: Self.at(13), calendar: Self.calendar, work: nil).claim == nil)
    }
  }

  // MARK: Staying true

  @Test func aClaimEndsWithItsFact() {
    func next(_ work: WorkNow, _ numbers: [Int] = []) -> Greeting {
      Self.greeter(numbers).next(at: Self.at(13), calendar: Self.calendar, work: work)
    }
    let (a, b, c) = (Self.item("a"), Self.item("b"), Self.item("c", "b4app"))
    let named = next(WorkNow(waiting: [a, b]))
    #expect(named.text == "hub needs you")
    #expect(named.isTrue(of: WorkNow(waiting: [b, c])))
    #expect(!named.isTrue(of: WorkNow(waiting: [c])))
    #expect(!named.isTrue(of: nil))
    let counted = next(WorkNow(waiting: [a, c]))
    #expect(counted.text == "2 need you")
    #expect(counted.isTrue(of: WorkNow(waiting: [b, c])))
    #expect(!counted.isTrue(of: WorkNow(waiting: [c])))
    let quiet = next(WorkNow(), [0, 0])
    #expect(quiet.text == "All quiet" && quiet.isTrue(of: WorkNow()))
    #expect(!quiet.isTrue(of: WorkNow(working: [a])))
    #expect(Greeting(text: "Night owl").isTrue(of: nil))
  }

  /// "Has a question" is untrue once what is left is an approval.
  @Test func aQuestionAnsweredIsNoLongerOne() {
    let greeting = Self.greeter(then: 1).next(
      at: Self.at(13), calendar: Self.calendar, work: WorkNow(waiting: [Self.item("a", asks: true)]))
    #expect(greeting.text == "hub has a question")
    #expect(!greeting.isTrue(of: WorkNow(waiting: [Self.item("a")])))
  }

  // MARK: From the threads

  private static func work(
    _ threads: [ConversationThread], dismissed: Set<String> = [], offline: Set<String> = []
  ) -> WorkNow {
    WorkNow.of(threads, environments: ListFixture.environments, dismissed: dismissed) {
      offline.contains($0.id)
    }
  }

  @Test func theThreadsAreSortedByWhatTheListSays() {
    let now = Self.work(ListFixture.threads)
    #expect(now.waiting.map(\.threadId) == ["asks"] && now.waiting.first?.asks == true)
    #expect(now.waiting.first?.project == "b4app")
    #expect(now.failed.map(\.threadId) == ["failed"])
    #expect(now.finished.map(\.threadId) == ["unread"] && now.finished.first?.at != nil)
    #expect(Set(now.working.map(\.threadId)) == ["pinned", "busy"])
    #expect(Set(now.working.map(\.project)) == ["b4app", "Marketing site"])
  }

  @Test func aBackgroundTaskIsNotQuiet() {
    func thread(_ change: (inout ThreadActivity) -> Void) -> ConversationThread {
      var thread = ListFixture.thread(
        "q", "Quiet", environment: nil, turn: "t", status: .terminal, outcome: .completed, read: "t", at: 1)
      if var activity = thread.activity {
        change(&activity)
        thread.activity = activity
      }
      return thread
    }
    #expect(Self.work([thread { _ in }]).isQuiet)
    #expect(!Self.work([thread { $0.runningTasks = 1 }]).isQuiet)
    #expect(!Self.work([thread { $0.failedTasks = 1 }]).isQuiet)
  }

  @Test func aStoppedTurnAndAHiddenCardAreNotNews() {
    let stopped = ListFixture.thread(
      "s", "Stopped", environment: nil, turn: "t", status: .terminal, outcome: .cancelled, at: 1)
    #expect(Self.work([stopped]) == WorkNow(others: 1))
    let hidden = Self.work(ListFixture.threads, dismissed: ["asks", "failed"])
    #expect(hidden.waiting.isEmpty && hidden.failed.isEmpty && !hidden.isQuiet)
    var archived = ListFixture.threads[0]
    archived.archived = true
    #expect(Self.work([archived]) == WorkNow())
  }

  @Test func anOfflineMacsAgentsAreNotWorking() {
    let now = Self.work([ListFixture.threads[0]], offline: ["pinned"])
    #expect(now.working.isEmpty)
    #expect(!now.isQuiet)
  }

  #if os(macOS)
    // MARK: On the page

    private static func greets(_ screen: HostedScreen) -> String {
      screen.label("new-thread-greeting") ?? screen.value("new-thread-greeting") ?? ""
    }

    @Test func thePageSaysItsGreeting() async throws {
      let model = try await ListFixture.model()
      let screen = HostedScreen(
        NewThreadView(model: model, greeting: Greeting(text: "Night owl")),
        size: CGSize(width: 720, height: 480))
      defer { screen.close() }
      try await screen.until("the greeting") { screen.has("new-thread-greeting") }
      #expect(Self.greets(screen) == "New thread. Night owl")
      await model.disconnect()
    }

    @Test func aClaimNoLongerTrueGivesWay() async throws {
      let model = try await ListFixture.model()
      let greeting = Self.greeter(then: 0).next(at: Self.at(13), calendar: Self.calendar, work: model.workNow)
      #expect(greeting.text == "b4app needs you")
      let screen = HostedScreen(
        NewThreadView(model: model, greeting: greeting), size: CGSize(width: 720, height: 480))
      defer { screen.close() }
      try await screen.until("the greeting") { screen.has("new-thread-greeting") }
      #expect(Self.greets(screen) == "New thread. b4app needs you")
      let threads = model.threads
      model.threads = threads.filter { $0.id != "asks" }
      try await screen.until("the hour's own") { !Self.greets(screen).contains("b4app") }
      let words = Self.greets(screen)
      #expect(Greeter.clock.contains { "New thread. " + $0.words[0] == words }, "\(words)")
      #expect(model.greeter.next(at: .now, calendar: .current, work: nil).text != words.dropFirst(12))
      // It does not come back with the thread.
      model.threads = threads
      try await Task.sleep(for: .milliseconds(200))
      #expect(Self.greets(screen) == words)
      await model.disconnect()
    }

    /// By itself, with nothing else happening.
    @Test func whatIsNoLongerNewGivesWay() async throws {
      let model = try await ListFixture.model()
      let claim = Greeting.Claim(kind: .finished, threadIds: ["unread"], until: .now.addingTimeInterval(0.6))
      let screen = HostedScreen(
        NewThreadView(model: model, greeting: Greeting(text: "One just landed", claim: claim)),
        size: CGSize(width: 720, height: 480))
      defer { screen.close() }
      try await screen.until("the greeting") { Self.greets(screen) == "New thread. One just landed" }
      try await screen.until("the hour's own", timeout: .seconds(10)) {
        !Self.greets(screen).contains("landed")
      }
      await model.disconnect()
    }
  #endif

  /// A loose thread has no project to name.
  @Test func aThreadInNoFolderHasNoName() {
    let loose = ListFixture.thread("l", "Loose", environment: nil, turn: "t", status: .running, at: 1)
    #expect(Self.work([loose]).working.first?.project == nil)
  }
}
