import AppKit
import Foundation
import SwiftUI
import Testing
import WorkspaceMirror
import WorkspaceProtocol
import WorkspaceSync

@testable import WorkspaceUI

/// A thread whose turn waits on a pending Claude `tool_permission` request, as the coordinator
/// stored it on 2026-10-31 when the window went blank. Read in place like the sync fixture.
private nonisolated func waitingThread(file: StaticString = #filePath) throws -> [StoredChange] {
  let url = URL(fileURLWithPath: "\(file)")
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/ui/waiting-thread.json")
  return try JSONCoding.decoder.decode([StoredChange].self, from: Data(contentsOf: url))
}

private nonisolated func edited(
  _ change: StoredChange, id: String? = nil, _ edit: (inout [String: JSONValue]) -> Void
)
  -> StoredChange
{
  var value = change.value?.objectValue ?? [:]
  if let id { value["id"] = .string(id) }
  edit(&value)
  return StoredChange(
    hubSeq: change.hubSeq, deviceId: change.deviceId, deviceSeq: change.deviceSeq, wall: change.wall,
    table: change.table, rowId: id ?? change.rowId, op: change.op, column: change.column,
    value: .object(value))
}

/// The thread detail must fit the smallest window whatever a runtime sends. On macOS 26 the
/// `NavigationSplitView` measures its detail column's minimum size, and when that exceeded the
/// window (a wrapped `fixedSize(vertical:)` command outside any scroll view measured 4,749 points at
/// zero width) the split view drew nothing in either column; near the limit the composer was pushed
/// off the bottom instead. Measured with `NSHostingController.sizeThatFits(in:)`, which is what the
/// split view asks, so this needs no on-screen window (D-047).
@Suite(.serialized) @MainActor struct DetailMinimumSizeTests {
  /// The title bar and toolbar above the split view in the app window.
  private static let titleBar: CGFloat = 52
  /// The least width the detail column is given, beside either side (`WindowColumns.middleFloor`).
  private static let detailWidth = WindowColumns.middleFloor
  private static let availableHeight = LLA.Metrics.minimumWindow.height - titleBar

  struct Variant: CustomStringConvertible {
    var name: String
    var rows: [StoredChange]
    var error: WorkspaceError? = nil
    var description: String { name }
  }

  private nonisolated static func variants() throws -> [Variant] {
    let stored = try waitingThread()
    let request = try #require(stored.first { $0.table == "runtimeRequests" })
    let thread = try #require(stored.first { $0.table == "threads" })
    let others = stored.filter { $0.table != "runtimeRequests" }
    let longText = String(repeating: "git log --oneline --graph --decorate --all ", count: 80)
    let longRequest = edited(request) {
      var payload = $0["payload"]?.objectValue ?? [:]
      var details = payload["request"]?.objectValue ?? [:]
      details["command"] = .string(longText)
      details["reason"] = .string(longText)
      payload["request"] = .object(details)
      $0["payload"] = .object(payload)
    }
    let secondRequest = edited(longRequest, id: "request-2") { $0["nativeRequestId"] = .string("native-2") }
    let brokenThread = edited(thread) {
      $0["continuity"] = .string(ThreadContinuity.identityChanged.rawValue)
    }
    return [
      Variant(name: "as stored", rows: stored),
      Variant(name: "long command and reason", rows: others + [longRequest]),
      Variant(name: "two long requests", rows: others + [longRequest, secondRequest]),
      Variant(
        name: "continuity banner and a long request",
        rows: others.map { $0.table == "threads" ? brokenThread : $0 } + [longRequest]),
      Variant(
        name: "archived recovery error", rows: others,
        error: WorkspaceError(
          .protocolInvalid,
          "This session is archived. Run the native unarchive command, then choose Check again. Your transcript and draft are preserved.",
          details: ["reason": "native_session_archived"])),
      Variant(
        name: "long fallback error", rows: others,
        error: WorkspaceError(
          .internalError, String(repeating: "A long runtime failure. ", count: 300))),
    ]
  }

  /// The variant's thread, opened, with a long draft and the variant's error.
  private func openedModel(_ variant: Variant) async throws -> WorkspaceModel {
    let store = try MirrorStore.inMemory()
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    let link = await model.settledLink()
    try #require(link == .ready, "the model did not connect: \(model.linkMessage ?? "no message")")
    transport.publish(try store.apply(variant.rows))
    try await waitUntil("thread listed") { model.threads.count == 1 }
    let threadId = try #require(model.threads.first?.id)
    await model.openThread(id: threadId)
    let expectedRequests = variant.rows.filter { $0.table == "runtimeRequests" }.count
    try await waitUntil("detail") { model.detail?.requests.count == expectedRequests }
    // A long draft: the composer's hidden measuring copy of the text must stay clamped too.
    model.composerText = String(repeating: "a draft that goes on and on ", count: 200)
    if let failure = variant.error {
      let _: Bool? = await model.perform { _ in throw failure }
    }
    return model
  }

  @Test(arguments: try variants())
  func threadDetailFitsTheMinimumWindow(_ variant: Variant) async throws {
    let model = try await openedModel(variant)
    let controller = NSHostingController(rootView: ThreadsView(model: model))
    let atZero = controller.sizeThatFits(in: .zero)
    let atDetailWidth = controller.sizeThatFits(in: CGSize(width: Self.detailWidth, height: 0))
    #expect(
      atZero.height <= Self.availableHeight,
      "\(variant): minimum height \(atZero.height) at zero width exceeds the window's \(Self.availableHeight)"
    )
    #expect(
      atDetailWidth.height <= Self.availableHeight,
      "\(variant): minimum height \(atDetailWidth.height) at \(Self.detailWidth) wide exceeds \(Self.availableHeight)"
    )
    await model.disconnect()
  }

  /// Beside the open right panel the detail keeps `WindowColumns.middleFloor` (480 pt) of width, and
  /// must still fit the window's height there.
  @Test(arguments: try variants())
  func threadDetailFitsBesideTheOpenPanel(_ variant: Variant) async throws {
    let model = try await openedModel(variant)
    let controller = NSHostingController(rootView: ThreadsView(model: model))
    let width = WindowColumns.middleFloor
    let height = controller.sizeThatFits(in: CGSize(width: width, height: 0)).height
    #expect(
      height <= Self.availableHeight,
      "\(variant): minimum height \(height) at \(width) wide exceeds \(Self.availableHeight)")
    await model.disconnect()
  }

  /// The right panel scrolls its tiles: however many run, it asks for no more than the window's height
  /// at any width it can be dragged to.
  @Test func thePanelFitsTheMinimumWindowAtEveryWidth() async throws {
    var thread = PhoneFixture.thread()
    thread.activity?.runningTasks = 8
    let tasks = (1...8).map {
      BackgroundTaskFixture.task("r\($0)", startedAt: PhoneFixture.at(Double($0)))
    }
    let transport = PhoneFixture.transport(threads: [thread])
    transport.setRead(
      ThreadRead.Result(thread: thread, turns: [], items: [], requests: [], backgroundTasks: tasks))
    let model = try await PhoneFixture.model(transport, clock: TestClock())
    try #require(model.detail?.backgroundTasks.count == 8)
    for width in [CGFloat(260), 300, 420] {
      let controller = NSHostingController(
        rootView: InspectorPanel(
          model: model, state: .constant(InspectorState(isOpen: true, paneId: "tasks", width: width)),
          isOnScreen: false))
      let height = controller.sizeThatFits(in: CGSize(width: width, height: 0)).height
      #expect(height <= Self.availableHeight, "the panel is \(height) tall at \(width) wide")
    }
    await model.disconnect()
  }

  /// With no thread open the detail is the new-thread composer, and it must fit the smallest window
  /// too: its headline measured 646 points at zero width when it was `fixedSize(vertical:)`, which
  /// made the split view taller than the window and pushed the sidebar's footer out of it.
  @Test func newThreadComposerFitsTheMinimumWindow() async throws {
    let h = try await ModelHarness.start()
    defer { Task { await h.stop() } }
    let model = h.model
    _ = try #require(await model.addConnection(kind: .codex, label: "Codex", executablePath: fakeCodex))
    try #require(model.newThreadEntryReason == nil)
    model.newThreadDraft.text = String(repeating: "a draft that goes on and on ", count: 200)

    let controller = NSHostingController(rootView: ThreadsView(model: model))
    let atZero = controller.sizeThatFits(in: .zero)
    let atDetailWidth = controller.sizeThatFits(in: CGSize(width: Self.detailWidth, height: 0))
    #expect(
      atZero.height <= Self.availableHeight,
      "minimum height \(atZero.height) at zero width exceeds the window's \(Self.availableHeight)")
    #expect(
      atDetailWidth.height <= Self.availableHeight,
      "minimum height \(atDetailWidth.height) at \(Self.detailWidth) wide exceeds \(Self.availableHeight)")
  }

  /// The sidebar's footer sits outside its scroll view, so its notice must stay bounded however long
  /// the coordinator's error, the host note, or the version note runs.
  @Test func sidebarFooterStaysBounded() async throws {
    let note = String(repeating: "The background agent could not be reached at its socket. ", count: 52)
    // Every notice at once on a live link: a long host note with its action, and a version mismatch.
    let store = try MirrorStore.inMemory()
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let live = WorkspaceModel(transportProvider: { transport })
    live.connect()
    try #require(await live.settledLink() == .ready)
    await live.refreshDiagnostics()
    live.expectedCoordinatorVersion = "0.0.0-mismatch"
    try #require(live.versionMismatch != nil)
    live.hostNote = note
    live.hostActionTitle = "Open Login Items"
    live.hostAction = {}
    live.account = WorkspaceAccount(username: "blove", displayName: String(repeating: "Brian ", count: 40))
    // A link that failed with a long message.
    let failed = WorkspaceModel(transportProvider: { throw WorkspaceError(.endpointUnavailable, note) })
    failed.connect()
    try #require(await failed.settledLink() == .unavailable)
    failed.hostNote = note

    for model in [live, failed] {
      let controller = NSHostingController(rootView: SidebarFooter(model: model))
      for width in [CGFloat(0), 240] {
        let height = controller.sizeThatFits(in: CGSize(width: width, height: 0)).height
        #expect(height <= 240, "footer is \(height) tall at \(width) wide")
      }
    }
    await live.disconnect()
  }

  /// The Settings window opens at its minimum, 760 × 500; no page may ask for more.
  @Test(arguments: SettingsPage.allCases)
  func settingsFitsItsMinimum(_ page: SettingsPage) async throws {
    let store = try MirrorStore.inMemory()
    let transport = MirrorTransport(store: store, version: "0.2.0")
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try #require(await model.settledLink() == .ready)
    await model.refreshDiagnostics()
    model.settingsPage = page
    model.lastError = String(repeating: "The connection could not be reached. ", count: 60)
    let controller = NSHostingController(rootView: WorkspaceSettingsView(model: model))
    let size = controller.sizeThatFits(in: .zero)
    #expect(size.width <= 760 && size.height <= 500, "\(page) asks for \(size)")
    await model.disconnect()
  }
}
