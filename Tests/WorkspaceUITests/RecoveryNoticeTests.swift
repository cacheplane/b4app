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

  /// What stands over the iPhone's field (`SharedRoom`): as tall as its content with room for it, else exactly as
  /// tall as the room, never under one control and a line unless its content is, and never over its cap.
  @Test func whatStandsOverTheFieldSharedRoomDownToALeastHeight() {
    func height(_ content: CGFloat, most: CGFloat = .infinity, in room: CGFloat) -> CGFloat {
      let view = SharedRoom(most: most) { ScrollView { Color.red.frame(width: 100, height: content) } }
      return NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 343, height: room)).height
    }
    let least = SharedRoom.least
    for room in [CGFloat(300), 301, 2000] { #expect(height(300, in: room) == 300, "\(room)") }
    #expect(height(300, in: 299) == 299)
    #expect(height(300, in: least + 1) == least + 1)
    #expect(height(300, in: 0) == least)
    #expect(height(20, in: 0) == 20, "Its content is less than the least")
    #expect(height(300, most: 240, in: 2000) == 240)
    #expect(height(300, most: 240, in: 100) == 100)
  }

  /// Two of them over one field, the first the first to give way: the field keeps its height, the one next to it
  /// what it needs, and the first the rest.
  @Test func theFieldComesFirstThenWhatIsNextToIt() {
    func heights(in room: CGFloat) -> [CGFloat] {
      let seen = Seen()
      func part(_ index: Int, _ content: CGFloat) -> some View {
        SharedRoom { ScrollView { Color.red.frame(height: content) } }
          .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { seen.heights[index] = $0 }
      }
      let host = NSHostingView(
        rootView: VStack(spacing: 0) {
          part(0, 240).layoutPriority(-1)
          part(1, 120)
          Color.blue.frame(height: 60)
        }
        .frame(width: 343, height: room))
      host.frame = CGRect(x: 0, y: 0, width: 343, height: room)
      host.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      return seen.heights
    }
    #expect(heights(in: 500) == [240, 120])
    #expect(heights(in: 290) == [110, 120])
    let least = SharedRoom.least
    #expect(heights(in: 60 + 100 + least) == [least, 100])
  }

  @MainActor private final class Seen { var heights: [CGFloat] = [0, 0] }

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
