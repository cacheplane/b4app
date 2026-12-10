import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import Coordinator

/// The Codex adapter's recordings, replayed by the fake runtime, through the coordinator's store.
@Suite struct CodexRuntimeTurnTests {
  struct Run {
    let h: Harness
    let thread: ConversationThread
    let turn: Turn

    static func start(_ text: String) async throws -> Run {
      let h = try await Harness.start()
      let connection = try await h.addCodex()
      let thread = try await h.newThread(connection)
      let turn = try await h.send(thread, text)
      return Run(h: h, thread: thread, turn: turn)
    }

    /// The successive distinct counts after the turn's own start (which publishes 0).
    func openWorkSeries() async -> [Int] {
      var series: [Int] = []
      for envelope in await h.events.events where envelope.event.kind == .turnStateChanged {
        guard envelope.event.turnId == turn.id,
          let count = envelope.event.payload["turn"]?["openWork"]?.numberValue.map(Int.init)
        else { continue }
        if series.last != count { series.append(count) }
      }
      return Array(series.drop { $0 == 0 })
    }

    /// Waits until the turn's open work has gone to one and back to zero.
    /// The indices, in `kinds`, of the turn's first event with open work 1 and of the first with 0 after it.
    func agentSpan(_ kinds: [AdapterEvent]) -> (opened: Int, closed: Int)? {
      func count(_ event: AdapterEvent) -> Int? {
        guard event.kind == .turnStateChanged, event.turnId == turn.id else { return nil }
        return event.payload["turn"]?["openWork"]?.numberValue.map(Int.init)
      }
      guard let opened = kinds.firstIndex(where: { count($0) == 1 }),
        let closed = kinds[opened...].firstIndex(where: { count($0) == 0 })
      else { return nil }
      return (opened, closed)
    }

    func untilAgentClosed() async {
      _ = await h.events.until { events in
        let counts = events.filter { $0.kind == .turnStateChanged && $0.turnId == turn.id }
          .compactMap { $0.payload["turn"]?["openWork"]?.numberValue }
        guard let opened = counts.firstIndex(of: 1) else { return false }
        return counts[opened...].contains(0)
      }
    }
  }

  @Test func notAwaitedRecordingThroughTheStore() async throws {
    let run = try await Run.start("replay subagent-not-awaited")
    _ = try await run.h.events.waitFor { $0.kind == .turnFinished && $0.turnId == run.turn.id }
    await run.untilAgentClosed()
    let read = try await run.h.read(run.thread)
    #expect(read.turns.count == 1)
    let turn = try #require(read.turns.first)
    #expect(turn.id == run.turn.id)
    #expect(turn.origin == nil)
    #expect(turn.status == .terminal)
    #expect(turn.openWork == 0)

    let agents = read.items.filter { $0.type == "subAgent" }
    #expect(agents.count == 1)
    let agent = try #require(agents.first)
    let child = try #require(agent.payload["agentThreadId"]?.stringValue)
    #expect(agent.nativeItemId == "agent:\(child)")
    #expect(agent.payload["title"]?.stringValue == "read_swift")
    #expect(agent.payload["status"]?.stringValue == "completed")
    #expect(agent.turnId == turn.id)

    let children = read.items.filter {
      $0.payload["parentNativeItemId"]?.stringValue == agent.nativeItemId
    }
    #expect(children.map(\.type) == ["agentMessage", "commandExecution", "agentMessage"])
    #expect(children.allSatisfy { $0.turnId == turn.id })

    let series = await run.openWorkSeries()
    #expect(series == [1, 0], "\(series)")
    // The turn finished while the agent was open.
    let kinds = await run.h.events.events.map(\.event)
    let finished = try #require(kinds.firstIndex { $0.kind == .turnFinished && $0.turnId == turn.id })
    let span = try #require(run.agentSpan(kinds))
    #expect(span.opened < finished)
    // The turn finished after the count went to 1 and before it went back to 0.
    #expect(finished < span.closed)
    await run.h.stop()
  }

  @Test func awaitedRecordingThroughTheStore() async throws {
    let run = try await Run.start("replay subagent-run")
    _ = try await run.h.events.waitFor { $0.kind == .turnFinished && $0.turnId == run.turn.id }
    await run.untilAgentClosed()
    let series = await run.openWorkSeries()
    #expect(series == [1, 0], "\(series)")
    let kinds = await run.h.events.events.map(\.event)
    let finished = try #require(kinds.firstIndex { $0.kind == .turnFinished && $0.turnId == run.turn.id })
    let span = try #require(run.agentSpan(kinds))
    #expect(span.opened < span.closed)
    #expect(span.closed < finished)
    let read = try await run.h.read(run.thread)
    let wait = try #require(read.items.first { $0.type == "collabAgentToolCall" })
    #expect(wait.payload["agent"] == nil)
    #expect(read.items.filter { $0.type == "subAgent" }.count == 1)
    await run.h.stop()
  }

  @Test func stopWithAgentOpenAndNoTurn() async throws {
    let run = try await Run.start("subagent")
    _ = try await run.h.events.waitFor { $0.kind == .turnFinished && $0.turnId == run.turn.id }
    let before = try await run.h.read(run.thread)
    #expect(before.turns.first?.openWork == 1)
    let listed = try await run.h.client.request(ThreadList.self, ThreadList.Params()).threads
    let summary = try #require(listed.first { $0.id == run.thread.id })
    #expect(Attention.state(of: summary) == .working)
    _ = try await run.h.coordinator.sessions.turnInterrupt(TurnInterrupt.Params(threadId: run.thread.id))
    await run.untilAgentClosed()
    let read = try await run.h.read(run.thread)
    let agent = try #require(read.items.first { $0.type == "subAgent" })
    #expect(agent.payload["status"]?.stringValue == "stopped")
    #expect(read.turns.first?.openWork == 0)
    #expect(read.turns.allSatisfy { $0.status == .terminal })
    await run.h.stop()
  }
}
