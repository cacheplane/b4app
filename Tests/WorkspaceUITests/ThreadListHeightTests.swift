#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The drawn heights of the Mac's sidebar, by state: a full-size row (approve, reply, failed,
  /// finished, working) is `ThreadRowMetrics.mac.height`, a quiet row is tiny, in every arrangement and
  /// in the archived block. Measured on the real list.
  @Suite(.serialized) @MainActor struct ThreadListHeightTests {
    private static let full = ThreadRowMetrics.mac.height
    private static let tiny = LLA.Metrics.threadRowTiny
    private static let gap = ThreadListView.gap
    private static let hair = LLA.Metrics.rowGap

    private static func quiet(_ id: String, at minute: Int, environment: String? = nil) -> ConversationThread
    {
      ListFixture.thread(
        id, "Quiet \(id)", environment: environment, turn: "t-\(id)", status: .terminal, outcome: .completed,
        read: "t-\(id)", at: minute)
    }

    private static func working(_ id: String, at minute: Int) -> ConversationThread {
      ListFixture.thread(id, "Working \(id)", environment: nil, turn: "t-\(id)", status: .running, at: minute)
    }

    /// One of each top-list state: approve, reply, failed, finished.
    private static let topList: [ConversationThread] = [
      ListFixture.approving,
      ListFixture.thread(
        "reply", "Reply", environment: nil, turn: "t-r", status: .waitingForUser, pending: 1, at: 50),
      ListFixture.thread(
        "failed", "Failed", environment: nil, turn: "t-f", status: .terminal, outcome: .failed, at: 49),
      ListFixture.thread(
        "finished", "Finished", environment: nil, turn: "t-d", status: .terminal, outcome: .completed, at: 48),
    ]

    private static func archived(_ id: String, at minute: Int) -> ConversationThread {
      var thread = quiet(id, at: minute)
      thread.archived = true
      return thread
    }

    /// A connected model over `threads`, showing `settings`.
    private static func model(
      _ threads: [ConversationThread], _ settings: ViewSettings
    ) async throws -> (WorkspaceModel, ScriptedTransport) {
      let transport = ScriptedTransport()
      transport.set(
        connections: [Connection(id: "c1", kind: .codex, label: "Codex", target: "codex", status: .ready)],
        threads: threads, environments: ListFixture.environments)
      let model = WorkspaceModel(transportProvider: { transport })
      let now = Date(timeIntervalSince1970: ListFixture.base + 60 * 60)
      model.now = { now }
      model.connect()
      let link = await model.settledLink()
      try #require(link == .ready, "the model did not connect: \(model.linkMessage ?? "no message")")
      try await show(settings, model, transport)
      return (model, transport)
    }

    private static func show(
      _ settings: ViewSettings, _ model: WorkspaceModel, _ transport: ScriptedTransport
    ) async throws {
      transport.emit(try .viewSettingsChanged(settings))
      try await waitUntil("\(settings)") { model.viewSettings == settings }
    }

    /// The list's fitting height at the sidebar's width.
    private static func height(_ model: WorkspaceModel, open: Bool) -> CGFloat {
      let host = NSHostingView(
        rootView: ThreadListView(model: model, showsStowed: .constant(open))
          .padding(.horizontal, ThreadRow.sidebarPadding)
          .frame(width: LLA.Metrics.sidebarWidth))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.height
    }

    @Test func shownDrawsFullRowsByStateAndQuietRowsTiny() async throws {
      // Top list: four full rows. Lower list: a working row (full) and two quiet rows (tiny).
      let threads =
        Self.topList + [Self.working("w", at: 30), Self.quiet("q0", at: 10), Self.quiet("q1", at: 11)]
      let (model, _) = try await Self.model(threads, ViewSettings())
      // 289
      #expect(Self.height(model, open: false) == 5 * Self.full + 2 * Self.tiny + Self.gap + 5 * Self.hair)
      await model.disconnect()
    }

    @Test func collapsedOpenedSizesTheStowedRowsByState() async throws {
      // Selected quiet row (tiny), the "3 more, 1 working" row (28), then a working row and two quiet rows.
      let threads = (0..<3).map { Self.quiet("q\($0)", at: 10 + $0) } + [Self.working("w", at: 30)]
      let (model, _) = try await Self.model(threads, ViewSettings(quietThreads: .collapsed))
      model.selectedThreadId = "q0"
      #expect(
        Self.height(model, open: true)
          == Self.tiny + LLA.Metrics.threadRow + Self.full + 2 * Self.tiny + 4 * Self.hair)  // 136
      #expect(Self.height(model, open: false) == Self.tiny + LLA.Metrics.threadRow + Self.hair)  // 49
      await model.disconnect()
    }

    @Test func hiddenOpenedDrawsTheWorkingRowsFullSize() async throws {
      let threads = (0..<3).map { Self.working("w\($0)", at: 30 + $0) } + [Self.quiet("q0", at: 10)]
      let (model, _) = try await Self.model(threads, ViewSettings(quietThreads: .hidden))
      #expect(Self.height(model, open: true) == 3 * Self.full + 2 * Self.hair)  // 134
      await model.disconnect()
    }

    @Test func byEnvironmentSizesRowsByState() async throws {
      // One environment with three quiet threads, and "No folder" with an unread reply.
      let threads =
        (0..<3).map { Self.quiet("q\($0)", at: 10 + $0, environment: ListFixture.b4app) }
        + [
          ListFixture.thread(
            "done", "Done", environment: nil, turn: "t-d", status: .terminal, outcome: .completed, at: 48)
        ]
      let (model, _) = try await Self.model(threads, ViewSettings(arrangement: .byEnvironment))
      #expect(
        Self.height(model, open: false)
          == 2 * EnvironmentHeading.height + 3 * Self.tiny + 2 * Self.hair + EnvironmentHeading.groupGap
          + Self.full)  // 170
      await model.disconnect()
    }

    @Test func archivedRowsAreSizedByState() async throws {
      var unread = ListFixture.thread(
        "old-reply", "Old reply", environment: nil, turn: "t-o", status: .terminal, outcome: .completed, at: 2
      )
      unread.archived = true
      let threads = [Self.quiet("q0", at: 10), Self.archived("a0", at: 1), unread]
      let (model, _) = try await Self.model(threads, ViewSettings(showArchived: true))
      // 109
      #expect(Self.height(model, open: false) == Self.tiny + Self.gap + Self.tiny + Self.hair + Self.full)
      await model.disconnect()
    }
  }
#endif
