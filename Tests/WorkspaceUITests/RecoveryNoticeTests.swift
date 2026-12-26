import AppKit
import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The real notice at desktop and narrow widths, using the live archived-session response shape.
@Suite(.serialized) @MainActor struct RecoveryNoticeTests {
  @Test func longExpandedPrimaryErrorKeepsTheMinimumSizeBounded() {
    let message = String(repeating: "A runtime failure with an arbitrarily long explanation. ", count: 300)
    let failure = WorkspaceError(.internalError, message)
    let notice = ThreadErrorNotice(
      error: message, failure: failure, remedy: nil, perform: { _ in }, dismiss: {},
      detailsExpanded: true)
    let controller = NSHostingController(rootView: notice)
    for width in [CGFloat(0), 340, 610] {
      let minimum = controller.sizeThatFits(in: CGSize(width: width, height: 0))
      #expect(minimum.height < 300, "primary error forces a tall split-view minimum: \(minimum)")
    }
  }

  @Test func longExpandedDiagnosticsStayWithinTheWindowBudget() {
    let failure = WorkspaceError(
      .internalError, "Could not read the session.",
      details: [
        "nativeMessage": .string(String(repeating: "A native diagnostic with no fixed length. ", count: 300))
      ])
    let notice = ThreadErrorNotice(
      error: failure.message, failure: failure, remedy: nil, perform: { _ in }, dismiss: {},
      detailsExpanded: true)
    let controller = NSHostingController(rootView: notice)
    for proposal in [CGSize.zero, CGSize(width: 340, height: 0), CGSize(width: 640, height: 0)] {
      let size = controller.sizeThatFits(in: proposal)
      #expect(size.height < 300, "expanded diagnostics exceed the window budget: \(size)")
    }
  }

  /// The iPhone's notice (`givesWay`): as tall as its parts with room for them, else exactly as tall as the
  /// room, whatever it says and with its details open. The Mac's keeps its own least height.
  @Test(arguments: [false, true]) func theNoticeGivesWayInASmallRoom(expanded: Bool) {
    let message = String(repeating: "The server did not answer. ", count: 12)
    let failure = WorkspaceError(
      .endpointUnavailable, message, details: ["nativeMessage": "connection refused"])
    func controller(_ givesWay: Bool) -> NSHostingController<ThreadErrorNotice> {
      NSHostingController(
        rootView: ThreadErrorNotice(
          error: message, failure: failure,
          remedy: Remediation(message: message, action: .checkAgain, actionTitle: "Check again"),
          perform: { _ in }, dismiss: {}, detailsExpanded: expanded, givesWay: givesWay))
    }
    let fixed = controller(false)
    let giving = controller(true)
    let whole = fixed.sizeThatFits(in: CGSize(width: 343, height: 2000)).height
    #expect(whole > 160)
    for room in [whole, whole + 1, 2000] {
      #expect(giving.sizeThatFits(in: CGSize(width: 343, height: room)).height == whole)
    }
    for room in [CGFloat(0), 44, 100, whole - 1] {
      #expect(giving.sizeThatFits(in: CGSize(width: 343, height: room)).height == room, "\(room)")
    }
    #expect(fixed.sizeThatFits(in: CGSize(width: 343, height: 44)).height > 44)
  }

  @Test(arguments: [CGFloat(340), 640], [false, true])
  func recoveryNoticeFitsAndRenders(_ width: CGFloat, expanded: Bool) async throws {
    let id = "01900000-0000-7000-8000-000000000001"
    let failure = WorkspaceError(
      .protocolInvalid,
      "This Codex session is archived. Run `codex unarchive \(id)` in Terminal, then choose Check again. Your transcript and draft are preserved.",
      details: [
        "reason": "native_session_archived",
        "nativeMessage": .string(
          "session \(id) is archived. Run `codex unarchive \(id)` to unarchive it first."),
      ])
    let remedy = Remediation.for(failure, connection: nil)
    let notice = ThreadErrorNotice(
      error: failure.message, failure: failure, remedy: remedy, perform: { _ in }, dismiss: {},
      detailsExpanded: expanded)
    let controller = NSHostingController(rootView: notice)
    let size = controller.sizeThatFits(in: CGSize(width: width, height: 0))
    #expect(size.width <= width, "notice exceeds its available width: \(size)")
    #expect(size.height > 80 && size.height < 240, "notice clips or exceeds its budget: \(size)")
    let minimum = controller.sizeThatFits(in: .zero)
    #expect(minimum.height < 300, "notice forces the whole window taller: \(minimum)")
    guard let directory = ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] else { return }
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    let window = SnapshotWindow(
      rootView: notice.padding(LLA.Space.l).frame(width: width + 32, height: 340, alignment: .top)
        .background(LLA.Color.bg).tint(LLA.Color.accent).ignoresSafeArea(),
      size: CGSize(width: width + 32, height: 340))
    defer { window.close() }
    for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      window.appearance = NSAppearance(named: appearance)
      let state = expanded ? "expanded" : "collapsed"
      try await window.capture(to: "\(directory)/recovery-\(Int(width))-\(state)-\(suffix).png")
    }
  }
}
