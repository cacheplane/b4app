import Foundation
import SwiftUI
import Synchronization
import WorkspaceClient
import WorkspaceProtocol
import WorkspaceSync
import notify

@testable import WorkspaceUI

/// The Mac's side of an answer given from a card on the "states" screen, by `LAYOUT_ANSWER`: `accept` (the
/// default) replies and syncs the thread's rows a second later, `accept-on-signal` waits for the test
/// before syncing, `accept-only` replies and never syncs, `refuse` refuses, and `hold` never replies. Only
/// `refuse` answers a new thread's start.
@MainActor struct FakeMac {
  private let answer = ProcessInfo.processInfo.environment["LAYOUT_ANSWER"] ?? "accept"
  let answerSync = FixtureGate(isOpen: false)
  /// How many answers were relayed to it.
  let answers = AnswerCount()
  let sync: @MainActor ([StoredChange]) -> Void

  func answer(id: String, params: JSONValue, on socket: FakeHubLinkSocket) {
    answers.total += 1
    guard let requestId = (try? params.decode(RequestRespond.Params.self))?.requestId else { return }
    answers.last = requestId
    guard answer != "hold" else { return }
    guard answer != "refuse" else {
      socket.deliver(
        .reply(id: id, error: RelayWireError(.internalError, "The agent is not running.")))
      return
    }
    let threadId = requestId.replacing("state-approval-", with: "").replacing("-second", with: "").replacing(
      "-third", with: ""
    ).replacing(
      "state-question", with: "thread-2")
    let request = RuntimeRequest(
      id: requestId, nativeRequestId: "native-\(requestId)", threadId: threadId, adapterGeneration: 1,
      kind: .commandApproval, state: .resolved, payload: [:])
    socket.deliver(.reply(id: id, result: try! JSONValue(encoding: RequestRespond.Result(request: request))))
    guard answer == "accept" || answer == "accept-on-signal" else { return }
    Task {
      if answer == "accept-on-signal" {
        await answerSync.opened()
      } else {
        try? await Task.sleep(for: .seconds(1))
      }
      let turn = threadId.replacing("thread-", with: "state-turn-")
      let at = JSONValue.string(Timestamp.now())
      sync([
        Self.update("runtimeRequests", requestId, "state", "resolved", seq: 1300),
        Self.update("turns", turn, "status", "running", seq: 1301),
        Self.update("turns", turn, "updatedAt", at, seq: 1302),
      ])
    }
  }

  func start(id: String, on socket: FakeHubLinkSocket) {
    guard answer == "refuse" else { return }
    socket.deliver(.reply(id: id, error: RelayWireError(.internalError, "The agent is not running.")))
  }

  func rename(_ threadId: String, to title: String) {
    sync([Self.update("threads", threadId, "title", .string(title), seq: 1400)])
  }

  func delete(_ threadId: String) {
    sync([Self.update("threads", threadId, "userDeletedAt", .string(Timestamp.now()), seq: 1410)])
  }

  /// The thread's last turn moves, so its row does, and a brief of it is old.
  func touch(_ threadId: String) {
    Self.asks += 1
    let turn = threadId.replacing("thread-", with: "state-turn-")
    sync([Self.update("turns", turn, "updatedAt", .string(Timestamp.now()), seq: Self.asks)])
  }

  /// The turn ends, and what the thread asks still waits.
  func endTurn(of threadId: String) {
    let turn = threadId.replacing("thread-", with: "state-turn-")
    sync([
      Self.update("turns", turn, "status", "terminal", seq: 1440),
      Self.update("turns", turn, "outcome", "completed", seq: 1441),
      Self.update("turns", turn, "updatedAt", .string(Timestamp.now()), seq: 1442),
    ])
  }

  /// The approval is answered elsewhere, and the thread asks to run `next`, another request, at once.
  func replaceAsk(with next: StoredChange) {
    sync([Self.update("runtimeRequests", "state-approval-thread-1", "state", "resolved", seq: 1420), next])
  }

  /// Another approval comes to thread-2 while its question waits, or in the same update in which that is answered.
  func askOverQuestion(_ next: StoredChange) { sync([next]) }

  /// The sequence of the last `ask` or `touch`: a change is applied only over older ones.
  private static var asks = 1500

  /// The approval gives its reason in three lines, or in one again.
  func ask(long: Bool) {
    let request = "state-approval-thread-1"
    Self.asks += 2
    sync([
      Self.update("runtimeRequests", request, "payload", Self.loginTests(long: long), seq: Self.asks),
      Self.update("runtimeRequests", request, "updatedAt", .string(Timestamp.now()), seq: Self.asks + 1),
    ])
  }

  /// What an approval to run the login tests asks, its reason one line on a card or three.
  static func loginTests(long: Bool) -> JSONValue {
    let reason =
      long
      ? "Run the login tests again, now that a session is kept across a restart, to see that nobody is "
        + "signed out by the update."
      : "Run the login tests."
    return [
      "answerable": true,
      "request": [
        "command": "swift test --filter LoginTests", "cwd": "/Users/dev/app", "reason": .string(reason),
      ],
    ]
  }

  private static func update(
    _ table: String, _ id: String, _ column: String, _ value: JSONValue, seq: Int
  ) -> StoredChange {
    StoredChange(
      hubSeq: seq, deviceId: "mac-1", deviceSeq: seq, wall: 1_790_000_000_000 + seq, table: table, rowId: id,
      op: "update", column: column, value: value)
  }
}

/// Let the test release a link greeting or an answer's synced rows, even if the signal arrives first.
@MainActor final class FixtureGate {
  private(set) var isOpen: Bool
  /// The fixture's state was set up, after the first greeting.
  var prepared = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  init(isOpen: Bool) { self.isOpen = isOpen }

  func open() {
    isOpen = true
    for waiter in waiting { waiter.resume() }
    waiting = []
  }

  func opened() async {
    if !isOpen { await withCheckedContinuation { waiting.append($0) } }
  }
}

/// How many answers to a request were relayed to the fake Mac, and the last one's request.
@MainActor @Observable final class AnswerCount {
  var total = 0
  var last = ""
}

/// How many times the model asked what a thread's requests are (`thread.brief`).
nonisolated final class BriefReads: Sendable {
  private let count = Mutex(0)
  var total: Int { count.withLock { $0 } }
  func add() { count.withLock { $0 += 1 } }
}

/// The mirror's transport, counting the briefs read through it. `LAYOUT_UPDATES_THREAD` sends every change of a
/// thread to another one that does not exist, so the mirror refuses it, naming that one. A change of `unanswered`
/// ends as with a server that is not there, which has a remedy. `LAYOUT_BRIEF_DELAY` is how many seconds a read of a
/// brief waits before the mirror hears of it.
nonisolated final class CountedTransport: LocalThreadTransport {
  /// A thread no server answers for.
  static let unanswered = "thread-unanswered"
  private let mirror: any LocalThreadTransport
  private let reads: BriefReads

  init(_ mirror: any LocalThreadTransport, reads: BriefReads) {
    self.mirror = mirror
    self.reads = reads
  }

  var incoming: AsyncStream<Data> { mirror.incoming }
  var unavailableReason: String? { mirror.unavailableReason }

  func send(_ line: Data) async throws {
    if line.range(of: Data("\"\(Self.unanswered)\"".utf8)) != nil {
      throw WorkspaceError(.endpointUnavailable, "The server at http://localhost:4123 did not answer.")
    }
    if line.range(of: Data("\"thread.brief\"".utf8)) != nil {
      reads.add()
      if let delay = ProcessInfo.processInfo.environment["LAYOUT_BRIEF_DELAY"].flatMap(Double.init) {
        // Apart from the others, which do not wait for it.
        Task { [mirror] in
          try await Task.sleep(for: .seconds(delay))
          try await mirror.send(line)
        }
        return
      }
    }
    try await mirror.send(misdirected(line))
  }

  private func misdirected(_ line: Data) -> Data {
    guard let id = ProcessInfo.processInfo.environment["LAYOUT_UPDATES_THREAD"],
      line.range(of: Data("\"thread.update\"".utf8)) != nil
    else { return line }
    return Data(
      String(decoding: line, as: UTF8.self)
        .replacingOccurrences(of: "\"threadId\":\"thread-1\"", with: "\"threadId\":\"\(id)\"").utf8)
  }

  func close() async { await mirror.close() }
  func prepareThread(id: String) async throws -> PreparedThread? { try await mirror.prepareThread(id: id) }
  func peekThread(id: String, scope: ThreadPeek) async throws -> ThreadRead.Result {
    try await mirror.peekThread(id: id, scope: scope)
  }
}

/// The buttons the cards report (`\.cardButtonFrames`), and every time one came, went, or could be pressed
/// or no longer could: a look at the app from a test can take longer than the second a change holds the
/// answers.
@MainActor @Observable final class CardButtonProbe {
  struct Button: Identifiable {
    let threadId: String
    let title: String
    var frame: CGRect
    var enabled: Bool
    /// Since when it can be pressed, on the clock of the log; nil while it cannot.
    var aliveAt: TimeInterval?
    var id: String { "\(threadId) \(title)" }
  }

  private(set) var buttons: [Button] = []
  /// Whether an answer can be pressed on any card. Open and Review only open the thread.
  var answersLive: Bool { buttons.contains { $0.enabled && !["Open", "Review"].contains($0.title) } }
  /// How many times a button could no longer be pressed.
  @ObservationIgnored private(set) var holds = 0
  /// One line for each change: milliseconds, the thread's id, the state, and the button's title. A button a
  /// hold disables is disabled from when the hold began: it is laid out later in that pass, on a slow Mac much
  /// later, and the hold's second does not wait for it.
  private(set) var log: [String] = []
  /// When a button was last laid out more than 20 points lower than before, on the clock of the log: its card
  /// says something longer. That is as the change is drawn, before the card has grown or is on the screen.
  private(set) var loweredAt: TimeInterval?
  /// Where each button was laid out last, also once it is gone.
  @ObservationIgnored private var bottoms: [String: CGFloat] = [:]

  /// The thread whose card next holds the main thread, and for how many seconds: as what it draws is laid out,
  /// before anything of it is on the screen.
  var drawsLate: (threadId: String, by: TimeInterval)?
  /// When the main thread was stuck so in the very pass that began to hold the answers, on the clock of the log.
  private(set) var heldLateAt: TimeInterval?

  func note(threadId: String, title: String, frame: CGRect, enabled: Bool, heldSince: Date?) {
    let index = buttons.firstIndex { $0.threadId == threadId && $0.title == title }
    if let late = drawsLate, late.threadId == threadId {
      drawsLate = nil
      if !enabled, index.map({ buttons[$0].enabled }) == true {
        heldLateAt = ProcessInfo.processInfo.systemUptime
      }
      Thread.sleep(forTimeInterval: late.by)
    }
    guard !frame.isNull else {
      guard let index else { return }
      buttons.remove(at: index)
      return write(threadId, title, "gone", at: ProcessInfo.processInfo.systemUptime)
    }
    let last = index.map { buttons[$0] }
    var aliveAt = last?.aliveAt
    if last?.enabled != enabled {
      let now = ProcessInfo.processInfo.systemUptime
      var at = now
      // A hold from before the button came alive is over: a press or the link disabled it, just now.
      if !enabled, let aliveAt, let heldSince {
        let began = now - Date.now.timeIntervalSince(heldSince)
        if began > aliveAt { at = began }
      }
      write(threadId, title, enabled ? "enabled" : "disabled", at: at)
      aliveAt = enabled ? now : nil
      if !enabled { holds += 1 }
    }
    let button = Button(threadId: threadId, title: title, frame: frame, enabled: enabled, aliveAt: aliveAt)
    if let bottom = bottoms.updateValue(frame.maxY, forKey: button.id), frame.maxY > bottom + 20 {
      loweredAt = ProcessInfo.processInfo.systemUptime
    }
    if let index { buttons[index] = button } else { buttons.append(button) }
  }

  private func write(_ threadId: String, _ title: String, _ state: String, at time: TimeInterval) {
    log.append("\(Int(time * 1000)) \(threadId) \(state) \(title)")
    if threadId == "thread-1", title == "Deny", state == "enabled" {
      notify_post("com.cacheplane.b4app.layout.deny-enabled")
    }
  }
}

/// The marks a test reads the cards' buttons by: a card is one element, so its buttons have none of their
/// own. Each is clear, stands over its button and takes no touch.
struct CardButtonMarks: View {
  let model: WorkspaceModel
  let probe: CardButtonProbe
  let briefs: BriefReads
  let answers: AnswerCount

  var body: some View {
    ZStack(alignment: .topLeading) {
      ForEach(probe.buttons) { button in
        let thread = model.threads.first { $0.id == button.threadId }?.title ?? button.threadId
        Color.clear
          .frame(width: button.frame.width, height: button.frame.height)
          .accessibilityElement()
          .accessibilityIdentifier("fixture.card-button")
          .accessibilityLabel("\(button.title), \(thread)")
          .accessibilityValue(button.enabled ? "enabled" : "disabled")
          .offset(x: button.frame.minX, y: button.frame.minY)
      }
      mark("fixture.card-button-log", probe.log.joined(separator: "\n"))
      mark("fixture.card-lowered", probe.loweredAt.map { "\(Int($0 * 1000))" } ?? "")
      mark("fixture.card-held-late", probe.heldLateAt.map { "\(Int($0 * 1000))" } ?? "")
      // Counted outside the view's state, so read again every tenth of a second.
      TimelineView(.periodic(from: .now, by: 0.1)) { _ in
        mark("fixture.brief-reads", "\(briefs.total)")
        mark("fixture.touch-lifted", LiftedTouch.shared.at.map { "\(Int($0 * 1000))" } ?? "")
      }
      mark("fixture.answers", "\(answers.total)")
      mark("fixture.answered", answers.last)
      mark("fixture.touch-after", LiftedTouch.shared.after)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .ignoresSafeArea()
    .allowsHitTesting(false)
    .onChange(of: open) { LiftedTouch.shared.drawn() }
  }

  /// What a test changes of the open thread and then touches (`LiftedTouch`).
  private var open: [String?] {
    [model.detail?.turns.last?.status.rawValue] + (model.detail?.requests.map(\.id) ?? [])
  }

  private func mark(_ identifier: String, _ value: String) -> some View {
    Color.clear.frame(width: 1, height: 1)
      .accessibilityElement()
      .accessibilityIdentifier(identifier)
      .accessibilityLabel(identifier)
      .accessibilityValue(value)
  }
}

extension View {
  /// Slow down just the card, leaving the row insertion and the answer hold at normal speed.
  @ViewBuilder func slowerCardGrowth() -> some View {
    if let seconds = ProcessInfo.processInfo.environment["LAYOUT_CARD_GROWTH"].flatMap(TimeInterval.init),
      seconds.isFinite, seconds > SidebarMotion.height
    {
      environment(\.cardGrowthDuration, seconds)
    } else {
      self
    }
  }

  /// Lets the phone's list catch up for `LAYOUT_CATCH_UP` seconds after Back, in place of the app's half second.
  @ViewBuilder func catchesUpForLonger() -> some View {
    if let time = ProcessInfo.processInfo.environment["LAYOUT_CATCH_UP"].flatMap(TimeInterval.init) {
      environment(\.listCatchUp, time)
    } else {
      self
    }
  }
}

extension CardMotionProbe {
  /// How many growths the cards have ever owed: a change of height that eases adds one, unless its card still
  /// owes the one before.
  static var owedGrowths: Int { OwedGrowths.total }
}
