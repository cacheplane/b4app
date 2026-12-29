#if os(macOS)
  import AppKit
  import CodexTestSupport
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// Opt-in: the Mac's window over a real coordinator and a real runtime, from the field to the line. Real
  /// inference, so never in CI: `B4APP_LIVE_CODEX=1` (needs `codex login`) or `B4APP_LIVE_CLAUDE=1`.
  /// `B4APP_SNAPSHOT_DIR` keeps a picture of each stage.
  @Suite(.serialized) struct ThreadCardLiveTests {
    nonisolated private static let environment = ProcessInfo.processInfo.environment
    private static let ask = """
      Work in the current folder. First make a plan of exactly three steps with your plan or task tool: \
      "Look at the folder", "Write hello.txt", "Read it back". Then do them one at a time, marking each step \
      in progress before you start it and done after it: list the folder, write the word hello into hello.txt \
      with a shell command, and print the file with a shell command. Say one short sentence before each step. \
      End with one sentence that says what the file holds.
      """

    @Test(.enabled(if: environment["B4APP_LIVE_CODEX"] == "1"))
    func codexFromTheFieldToTheLine() async throws {
      try await journey(
        .codex, model: Self.environment["B4APP_LIVE_CODEX_MODEL"] ?? "gpt-6.2-sol",
        permission: CodexPermission.readOnly.rawValue)
    }

    @Test(.enabled(if: environment["B4APP_LIVE_CLAUDE"] == "1"))
    func claudeFromTheFieldToTheLine() async throws {
      try await journey(.claude, model: Self.environment["B4APP_LIVE_CLAUDE_MODEL"], permission: "default")
    }

    private func journey(_ kind: ConnectionKind, model name: String?, permission: String) async throws {
      let h = try await ModelHarness.start()
      let thread: ConversationThread
      do { thread = try await create(kind, in: h) } catch {
        await h.stop()
        throw error
      }
      // From here the runtime holds a thread of its own, which goes whatever fails next.
      func run() async throws {
        await h.model.setThreadRuntime(threadId: thread.id, model: name, permission: permission)
        await h.model.openThread(id: thread.id)
        try await drive(h.model, thread: thread.id, folder: h.workDir, name: kind.rawValue)
      }
      if kind == .codex {
        try await withCodexTestThread(thread.nativeThreadId, tearDown: { await h.stop() }) { try await run() }
      } else {
        do { try await run() } catch {
          await h.stop()
          throw error
        }
        await h.stop()
      }
    }

    /// The new thread, whose row has the runtime's own id from the start.
    private func create(_ kind: ConnectionKind, in h: ModelHarness) async throws -> ConversationThread {
      let model = h.model
      let connection = try #require(await model.addConnection(kind: kind, label: "Live", executablePath: nil))
      try await waitUntil("ready", timeout: .seconds(60)) {
        model.connection(id: connection.id)?.authStatus == .authenticated
      }
      await model.createThread(connectionId: connection.id, directory: h.workDir, title: "Live card")
      return try #require(model.threads.first { $0.title == "Live card" })
    }

    private func drive(_ model: WorkspaceModel, thread: String, folder: String, name: String) async throws {
      let screen = HostedScreen(MacShell(model: model), size: CGSize(width: 1200, height: 800))
      defer { screen.close() }
      var picture = 0
      func capture(_ what: String) async throws {
        guard let directory = Self.environment["B4APP_SNAPSHOT_DIR"] else { return }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        picture += 1
        try await screen.capture(to: "\(directory)/live-\(name)-\(picture)-\(what)")
      }
      try await screen.until("the field") { screen.has("composer") }
      model.composerText = Self.ask
      try await screen.until("Send") { screen.element("send")?.enabled == true }
      let send = try #require(screen.frame("send"))
      screen.click(at: CGPoint(x: send.midX, y: screen.window.host.bounds.height - send.midY))

      var said: [String] = []
      var answered = 0
      var mostSteps = 0
      let deadline = ContinuousClock.now + .seconds(420)
      while ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(100))
        screen.window.host.layoutSubtreeIfNeeded()
        let elements = screen.elements
        mostSteps = max(mostSteps, elements.filter { $0.identifier == "card-step" }.count)
        if let words = elements.first(where: { $0.identifier == "turn-card" })?.label, words != said.last {
          said.append(words)
          print("card:", words)
          try await capture("card")
        }
        if let allow = elements.first(where: { $0.identifier == "allow-once" && $0.enabled }),
          let at = allow.frame
        {
          answered += 1
          try await capture("asking")
          let request = model.detail?.requests.first { $0.state == .pending }?.id
          screen.click(at: CGPoint(x: at.midX, y: screen.window.host.bounds.height - at.midY))
          try await screen.until("the answer to arrive") {
            model.detail?.requests.contains { $0.id == request && $0.state == .pending } != true
          }
        }
        if let turn = model.detail?.turns.last, turn.status == .terminal, !DenseTranscript.hasOpenWork(turn) {
          break
        }
      }
      let turn = try #require(model.detail?.turns.last)
      #expect(turn.outcome == .completed)
      try await screen.until("the line") { screen.has("turn-line") && !screen.has("turn-card") }
      try await capture("line")
      print("line:", screen.label("turn-line") ?? "-", "| steps", mostSteps, "| answered", answered)
      #expect(answered > 0)
      // Claude Code has a tool for its plan. Codex's newer models may have none, and then the card says
      // "Working" and the line counts what was run.
      let planned = model.detail?.items.contains { $0.type == TaskList.itemType } == true
      if name == ConnectionKind.claude.rawValue { #expect(planned) }
      #expect(mostSteps == (planned ? 3 : 1))
      #expect(try String(contentsOfFile: folder + "/hello.txt", encoding: .utf8).contains("hello"))
      if planned { #expect(screen.label("turn-line")?.contains("3 steps") == true) }
      let line = try #require(screen.frame("turn-line"))
      screen.click(at: CGPoint(x: line.midX, y: screen.window.host.bounds.height - line.midY))
      try await screen.until("the steps") {
        let ids = screen.elements.map(\.identifier)
        return planned ? ids.filter { $0 == "plan-step" }.count == 3 : ids.contains("step-row")
      }
      try await Task.sleep(for: .milliseconds(600))
      try await capture("opened")
      for step in screen.elements where step.identifier == "plan-step" { print("step:", step.label ?? "-") }
      printTimes(of: model.detail?.items.filter { $0.turnId == turn.id } ?? [], in: turn)
    }

    /// When each piece of the turn was stamped, to hold its steps' times (`StepTimes`) against: seconds from the
    /// turn's start, what it is, how long it ran, and the step it is filed under. None of its words.
    private func printTimes(of items: [DisplayItem], in turn: Turn) {
      guard let start = Timestamp.date(from: turn.createdAt) else { return }
      func at(_ time: String?) -> String {
        time.flatMap(Timestamp.date(from:)).map { String(format: "%.1f", $0.timeIntervalSince(start)) } ?? "-"
      }
      for item in items {
        let step = item.planStep.map { "\($0.index + 1)" } ?? "-"
        print(
          "at:", at(item.createdAt), item.type, "to", at(item.payload["endedAt"]?.stringValue), "step", step)
      }
      print("at:", at(turn.updatedAt), "the turn's end")
    }
  }
#endif
