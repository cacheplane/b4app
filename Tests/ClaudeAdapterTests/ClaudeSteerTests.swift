import Foundation
import Testing
import WorkspaceProtocol

@testable import ClaudeAdapter

/// A message the owner sends during a turn (`steer`): Claude Code's replay of it decides whether it joins
/// the running turn or opens a turn of its own (`docs/verification/2026-12-10-mid-turn-send-recordings.md`,
/// the spec's "Sending during a turn").
@Suite struct ClaudeSteerTests {
  private func frame(_ line: String) -> ClaudeStream.Frame { ClaudeStream.decodeFrame(line) }
  private func finishes(_ events: [AdapterEvent]) -> [AdapterEvent] {
    events.filter { $0.kind == .turnFinished }
  }
  private func isUserEcho(_ event: AdapterEvent, _ uuid: String) -> Bool {
    event.kind == .messageCompleted && event.payload["role"]?.stringValue == "user"
      && event.payload["item"]?["clientId"]?.stringValue == uuid
  }
  private func isInit(_ event: AdapterEvent) -> Bool {
    event.kind == .turnStateChanged && event.payload["nativeStatus"]?.stringValue == "init"
  }

  /// `fixture` fed to one tracker: the first owner message sent before line 0, the second steered before
  /// the line `steerAt` (0-based), through `last` when given.
  private func steered(_ fixture: String, steerAt: Int, through last: Int? = nil) -> Replayed {
    let lines = fixtureLines(fixture)
    let uuids = sentUuids(fixture)
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "session-1", generation: 1)
    var byLine: [[AdapterEvent]] = []
    for (index, line) in lines.enumerated() {
      if let last, index > last { break }
      if index == 0 { tracker.beginTurn(uuid: uuids[0]) }
      if index == steerAt { tracker.noteSteer(uuid: uuids[1]) }
      byLine.append(tracker.translate(ClaudeStream.decodeFrame(line)))
    }
    return Replayed(tracker: tracker, byLine: byLine)
  }

  /// Written while `sleep 6` ran (after line 11): replayed after its result (line 18) and taken into the
  /// running turn, which ends once.
  @Test func steerMidTurn() throws {
    let fixture = "steer-mid-turn"
    let uuids = sentUuids(fixture)
    try #require(uuids.count == 2)
    let run = steered(fixture, steerAt: 11)
    let finished = finishes(run.events)
    #expect(finished.map { $0.nativeIds["turnId"] } == [uuids[0]])
    #expect(finishes(run.byLine[42]).count == 1)
    let echoes = run.events.filter { isUserEcho($0, uuids[1]) }
    #expect(echoes.count == 1)
    let echo = try #require(echoes.first)
    #expect(run.byLine[17].contains { isUserEcho($0, uuids[1]) })
    #expect(echo.nativeIds["itemId"] == uuids[1])
    #expect(echo.nativeIds["turnId"] == uuids[0])
    #expect(echo.payload["type"]?.stringValue == "userMessage")
    #expect(echo.payload["item"]?["text"]?.stringValue == "Also say the word banana at the end.")
    let acks = run.events.filter { $0.kind == .turnAcknowledged }
    #expect(acks.map { $0.nativeIds["turnId"] } == [uuids[0]])
    #expect(!acks.contains { $0.payload["origin"] != nil })
    #expect(run.tracker.steeredUuids.isEmpty)
    #expect(run.tracker.activeTurnUuid == nil)
  }

  /// Written at the reply's first delta (after line 6): the first turn's result comes first, then an
  /// `init`, the replay (line 14) and the steered message's own result. A sent turn under its uuid.
  @Test func steerTurnEndsFirst() throws {
    let fixture = "steer-turn-ends-first"
    let uuids = sentUuids(fixture)
    try #require(uuids.count == 2)
    let run = steered(fixture, steerAt: 6)
    #expect(finishes(run.events).map { $0.nativeIds["turnId"] } == [uuids[0], uuids[1]])
    #expect(finishes(run.byLine[10]).map { $0.nativeIds["turnId"] } == [uuids[0]])
    #expect(finishes(run.byLine[21]).map { $0.nativeIds["turnId"] } == [uuids[1]])
    #expect(finishes(run.byLine[21]).first?.payload["origin"] == nil)
    // The `init` waits for the turn's owner.
    #expect(run.byLine[11].isEmpty)
    let replay = run.byLine[13]
    try #require(replay.count == 3)
    #expect(replay[0].kind == .turnAcknowledged)
    #expect(replay[0].nativeIds["turnId"] == uuids[1])
    #expect(replay[0].payload["userItemId"]?.stringValue == uuids[1])
    #expect(replay[0].payload["origin"] == nil)
    #expect(isInit(replay[1]) && replay[1].nativeIds["turnId"] == uuids[1])
    #expect(isUserEcho(replay[2], uuids[1]))
    #expect(replay[2].nativeIds["itemId"] == uuids[1])
    #expect(replay[2].nativeIds["turnId"] == uuids[1])
    #expect(!run.events.contains { $0.kind == .turnAcknowledged && $0.payload["origin"] != nil })
    for line in 13...21 {
      #expect(run.byLine[line].allSatisfy { $0.nativeIds["turnId"] == uuids[1] }, "line \(line)")
    }
    #expect(run.tracker.steeredUuids.isEmpty)
    #expect(run.tracker.activeTurnUuid == nil)
  }

  /// Stop's interrupt (`cancel_queued`) cancels a steer not yet replayed: its uuid is forgotten, and a
  /// replay of it afterwards claims nothing.
  @Test func aStopClearsSteeredUuids() throws {
    let fixture = "steer-turn-ends-first"
    let uuids = sentUuids(fixture)
    try #require(uuids.count == 2)
    var run = steered(fixture, steerAt: 6, through: 9)
    #expect(run.tracker.steeredUuids == [uuids[1]])
    run.tracker.forgetSteers()
    #expect(run.tracker.steeredUuids.isEmpty)
    let lines = fixtureLines(fixture)
    var later: [AdapterEvent] = []
    for line in lines[10...13] { later += run.tracker.translate(frame(line)) }
    #expect(!later.contains { isUserEcho($0, uuids[1]) })
    #expect(!later.contains { $0.payload["userItemId"] != nil })
  }

  /// A result whose `user_message_uuids` lists a steered uuid took the message: it is forgotten.
  @Test func aResultListingTheUuidForgetsIt() throws {
    var tracker = ClaudeTurnTracker(connectionId: "c1", sessionId: "s1", generation: 1)
    tracker.beginTurn(uuid: "first")
    tracker.noteSteer(uuid: "second")
    _ = tracker.translate(
      frame(
        #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"go"}]},"parent_tool_use_id":null,"uuid":"first","isReplay":true}"#
      ))
    let result = tracker.translate(
      frame(
        #"{"type":"result","subtype":"success","is_error":false,"num_turns":1,"session_id":"s1","user_message_uuid":"first","user_message_uuids":["first","second"]}"#
      ))
    #expect(finishes(result).count == 1)
    #expect(tracker.steeredUuids.isEmpty)
    let late = tracker.translate(
      frame(
        #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"also"}]},"parent_tool_use_id":null,"uuid":"second","isReplay":true}"#
      ))
    #expect(late.isEmpty)
  }

  @Test func aResultParsesItsUserMessageUuids() {
    guard
      case .result(let result) = frame(
        #"{"type":"result","subtype":"success","is_error":false,"user_message_uuid":"a","user_message_uuids":["a","b"]}"#
      )
    else {
      Issue.record("not a result")
      return
    }
    #expect(result.userMessageUuids == ["a", "b"])
  }
}

/// `steer` through the adapter and the fake (`replay <fixture> steer <n>`: the recording's lines up to
/// `n`, then the steered message, which takes the recording's second owner message's place).
@Suite(.serialized) struct ClaudeSteerAdapterTests {
  private static let banana = "Also say the word banana at the end."

  private func isUserEcho(_ event: AdapterEvent, _ uuid: String) -> Bool {
    event.kind == .messageCompleted && event.payload["role"]?.stringValue == "user"
      && event.payload["item"]?["clientId"]?.stringValue == uuid
  }

  @Test func steerWritesTheFrameWithTheItemId() async throws {
    let rig = try Rig()
    #expect(rig.adapter.canSteer)
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let receipt = try await rig.turn(ref, "replay steer-turn-ends-first steer 6")
    let first = try #require(receipt.nativeTurnId)
    // The fake has reached line 6: the reply's first delta.
    try await rig.collector.waitFor { $0.kind == .messageDelta && $0.nativeIds["turnId"] == first }
    let itemId = UUID().uuidString.lowercased()
    try await rig.adapter.steer(
      ref, turn: ActiveTurnRef(nativeTurnId: first), text: Self.banana, itemId: itemId)
    let ack = try await rig.collector.waitFor {
      $0.kind == .turnAcknowledged && $0.nativeIds["turnId"] == itemId
    }
    #expect(ack.payload["userItemId"]?.stringValue == itemId)
    #expect(ack.payload["origin"] == nil)
    let echo = try await rig.collector.waitFor { isUserEcho($0, itemId) }
    #expect(echo.nativeIds["itemId"] == itemId)
    #expect(echo.nativeIds["turnId"] == itemId)
    try await rig.collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == itemId }
    let events = await rig.collector.events
    #expect(events.filter { $0.kind == .turnFinished }.map { $0.nativeIds["turnId"] } == [first, itemId])
    // The frame went out with the item id as its uuid.
    let written = try rig.logLines().filter { $0["user"]?.stringValue == Self.banana }
    #expect(written.map { $0["uuid"]?.stringValue } == [itemId])
    await rig.adapter.dispose()
  }

  @Test func aSteerTakenMidTurnIsAnItemOfIt() async throws {
    let rig = try Rig()
    let ref = try await rig.adapter.createSession(NewSessionInput(workingDirectory: rig.workDir))
    let receipt = try await rig.turn(ref, "replay steer-mid-turn steer 11")
    let first = try #require(receipt.nativeTurnId)
    // Line 11: the `sleep 6` tool use.
    try await rig.collector.waitFor { $0.kind == .toolStarted && $0.nativeIds["turnId"] == first }
    let itemId = UUID().uuidString.lowercased()
    try await rig.adapter.steer(
      ref, turn: ActiveTurnRef(nativeTurnId: first), text: Self.banana, itemId: itemId)
    let echo = try await rig.collector.waitFor { isUserEcho($0, itemId) }
    #expect(echo.nativeIds["turnId"] == first)
    #expect(echo.nativeIds["itemId"] == itemId)
    try await rig.collector.waitFor { $0.kind == .turnFinished && $0.nativeIds["turnId"] == first }
    let events = await rig.collector.events
    #expect(events.filter { $0.kind == .turnFinished }.count == 1)
    #expect(events.filter { $0.kind == .turnAcknowledged }.map { $0.nativeIds["turnId"] } == [first])
    await rig.adapter.dispose()
  }

  @Test func aSteerWithNoLiveSessionThrows() async throws {
    let rig = try Rig()
    let ref = NativeSessionRef(
      nativeSessionId: UUID().uuidString.lowercased(), nativeScope: "owner@example.com")
    await #expect(throws: WorkspaceError.self) {
      try await rig.adapter.steer(ref, turn: ActiveTurnRef(nativeTurnId: "t"), text: "hi", itemId: "i")
    }
    #expect(try rig.launches().isEmpty)
    await rig.adapter.dispose()
  }
}
