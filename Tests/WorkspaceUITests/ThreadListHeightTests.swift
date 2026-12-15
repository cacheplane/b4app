#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// Which rows the Mac's sidebar draws tight, pinned by measuring the real list: each test adds one
  /// row to a list and compares the fitting heights. A tight row adds `threadRowTiny` and the gap; any
  /// other row adds `threadRow` and the gap.
  @Suite(.serialized) @MainActor struct ThreadListHeightTests {
    private static let tight = LLA.Metrics.threadRowTiny + LLA.Metrics.rowGap
    private static let regular = LLA.Metrics.threadRow + LLA.Metrics.rowGap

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

    /// The list's fitting height for `threads` under `settings`.
    private static func height(
      _ threads: [ConversationThread], _ settings: ViewSettings, open: Bool = false,
      selected: String? = nil
    ) async throws -> CGFloat {
      let (model, _) = try await model(threads, settings)
      model.selectedThreadId = selected
      let height = height(model, open: open)
      await model.disconnect()
      return height
    }

    @Test func aShownQuietRowIsTight() async throws {
      let five = (0..<5).map { Self.quiet("q\($0)", at: 10 + $0) }
      let six = five + [Self.quiet("q5", at: 20)]
      let more = try await Self.height(six, ViewSettings())
      let fewer = try await Self.height(five, ViewSettings())
      #expect(fewer > 0)
      #expect(more - fewer == Self.tight)
    }

    @Test func collapsedOpenedAndSelectedRowsAreTight() async throws {
      let settings = ViewSettings(quietThreads: .collapsed)
      let four = (0..<4).map { Self.quiet("q\($0)", at: 10 + $0) }
      let five = four + [Self.quiet("q4", at: 14)]
      let working = Self.working("w", at: 30)
      let more = try await Self.height(five + [working], settings, open: true, selected: "q0")
      let fewer = try await Self.height(four + [working], settings, open: true, selected: "q0")
      #expect(more - fewer == Self.tight)
      // Closed: the selected row is the one tight row.
      let selected = try await Self.height(four + [working], settings, open: false, selected: "q0")
      let none = try await Self.height(four + [working], settings, open: false)
      #expect(selected - none == Self.tight)
    }

    @Test func aHiddenOpenedWorkingRowIsTight() async throws {
      let settings = ViewSettings(quietThreads: .hidden)
      let quiet = (0..<4).map { Self.quiet("q\($0)", at: 10 + $0) }
      let three = (0..<3).map { Self.working("w\($0)", at: 30 + $0) } + quiet
      let two = (0..<2).map { Self.working("w\($0)", at: 30 + $0) } + quiet
      let more = try await Self.height(three, settings, open: true)
      let fewer = try await Self.height(two, settings, open: true)
      #expect(fewer > 0)
      #expect(more - fewer == Self.tight)
    }

    @Test func aTopRowKeepsItsHeight() async throws {
      let one = ListFixture.thread(
        "extra", "Extra", environment: nil, turn: "t-x", status: .waitingForUser, pending: 1, at: 47)
      for mode in ViewSettings.QuietThreads.allCases {
        let settings = ViewSettings(quietThreads: mode)
        let more = try await Self.height(Self.topList + [one], settings)
        let fewer = try await Self.height(Self.topList, settings)
        #expect(fewer > 0)
        #expect(more - fewer == Self.regular, "\(mode)")
      }
    }

    @Test func aByEnvironmentRowKeepsItsHeight() async throws {
      let settings = ViewSettings(arrangement: .byEnvironment)
      let three = (0..<3).map { Self.quiet("q\($0)", at: 10 + $0, environment: ListFixture.b4app) }
      let four = three + [Self.quiet("q3", at: 13, environment: ListFixture.b4app)]
      let loose = Self.quiet("loose", at: 5)
      let more = try await Self.height(four + [loose], settings)
      let fewer = try await Self.height(three + [loose], settings)
      #expect(fewer > 0)
      #expect(more - fewer == Self.regular)
    }

    @Test func anArchivedRowKeepsItsHeight() async throws {
      let settings = ViewSettings(showArchived: true)
      let base = Self.topList + [Self.quiet("q0", at: 10), Self.quiet("q1", at: 11)]
      let four = base + (0..<4).map { Self.archived("a\($0)", at: $0) }
      let three = base + (0..<3).map { Self.archived("a\($0)", at: $0) }
      let more = try await Self.height(four, settings)
      let fewer = try await Self.height(three, settings)
      #expect(more - fewer == Self.regular)
    }
  }
#endif
