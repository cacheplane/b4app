#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// Where the `/` list stands beside its field and how tall it is, when a runtime lists more commands than
  /// there is room for. The iPhone's screens are `GlassComposerTests`'.
  @Suite(.serialized) @MainActor struct SlashListTests {
    /// The Mac's model of the new-thread tests, its Claude Code listing twelve commands of its own.
    private func model(threads: [ConversationThread] = []) async throws -> WorkspaceModel {
      var claude = try #require(Phone.macConnections.first { $0.id == "claude-1" })
      claude.commands = (1...12).map {
        RuntimeCommand(name: "tool\($0)", description: "Runs tool \($0)", argumentHint: "[path]")
      }
      let model = try await Phone.macModel(ScriptedTransport(), threads: threads, connections: [claude])
      model.newThreadDraft.selectRuntime(connectionId: "claude-1", model: nil)
      return model
    }

    /// The list drawn in `screen`, from its top-left corner.
    private func list(in screen: HostedScreen, height: CGFloat) async throws -> CGRect {
      try await screen.until("the list") { screen.has("slash-completions") }
      let frame = try #require(screen.frame("slash-completions"))
      return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
    }

    // MARK: The rule

    /// A field 44 pt tall whose top is `y`, in a screen 600 pt tall.
    private func fit(_ placement: SlashPlacement, y: CGFloat, full: CGFloat) -> SlashFit {
      SlashFit.of(
        placement, field: CGRect(x: 0, y: y, width: 400, height: 44), screen: 600, full: full, least: 100,
        head: 36)
    }

    @Test func aListThatFitsIsWhole() {
      #expect(fit(.above, y: 408, full: 390) == SlashFit(above: true, height: 390))
      // Exactly the room over the field, less the gap.
      #expect(fit(.above, y: 398, full: 390) == SlashFit(above: true, height: 390))
      #expect(fit(.below, y: 100, full: 390) == SlashFit(above: false, height: 390))
      // Asked for below, where it does not fit, and whole above.
      #expect(fit(.below, y: 420, full: 390) == SlashFit(above: true, height: 390))
    }

    @Test func aListThatDoesNotFitTakesTheRoomOnItsSide() {
      #expect(fit(.above, y: 270, full: 390) == SlashFit(above: true, height: 262))
      // Above when asked for, though there is more room below.
      #expect(fit(.above, y: 150, full: 390) == SlashFit(above: true, height: 142))
      // Asked for below: the side with more room.
      #expect(fit(.below, y: 200, full: 390) == SlashFit(above: false, height: 348))
      #expect(fit(.below, y: 300, full: 390) == SlashFit(above: true, height: 292))
      // Too close to the screen's edge to count as fitting below, but whole there.
      #expect(fit(.below, y: 200, full: 340) == SlashFit(above: false, height: 340))
    }

    @Test func aTinyRoomKeepsTheLeastHeight() {
      // A room of 72: 28 go past the edge, less than what stands over the first row.
      #expect(fit(.above, y: 80, full: 390) == SlashFit(above: true, height: 100))
      // A room of 32: 36 go past the edge, and the rest stands over the field.
      #expect(fit(.above, y: 40, full: 390) == SlashFit(above: true, height: 100, overField: 32))
      // No room at all: the field is at the edge, the card's gap past it.
      #expect(fit(.above, y: 0, full: 390) == SlashFit(above: true, height: 100, overField: 72))
      // A list shorter than the least is not stretched to it.
      #expect(fit(.above, y: 80, full: 80) == SlashFit(above: true, height: 80))
      let tight = SlashFit.of(
        .below, field: CGRect(x: 0, y: 20, width: 400, height: 44), screen: 90, full: 390, least: 100,
        head: 36)
      #expect(tight == SlashFit(above: false, height: 100, overField: 46))
    }

    // MARK: The list drawn

    /// The arrow keys' row is always whole in the list, however short it is, and after it gets shorter.
    @Test func thePickedRowIsAlwaysInView() async throws {
      let model = try await model()
      for height in [SlashCompletions.leastHeight, 220] {
        let slash = SlashController(workspace: model, target: .draft)
        slash.textChanged(from: "", to: "/")
        #expect(slash.items.count == 16)
        let box = HeightBox(height + 100)
        let screen = HostedScreen(
          Resized(slash: slash, box: box).frame(maxHeight: .infinity, alignment: .bottom),
          size: CGSize(width: 400, height: 500))
        defer { screen.close() }
        try await screen.until("the list") { screen.has("slash-completions") }
        // Whether the picked row is wholly between the card's top and its footer.
        func inView() -> Bool {
          guard let card = screen.frame("slash-completions"), let command = slash.selected?.command,
            let row = screen.elements.first(where: {
              $0.identifier == "slash-row" && $0.label?.hasPrefix(command + ",") == true
            })?.frame
          else { return false }
          return row.maxY <= card.maxY + 0.5 && row.minY >= card.minY + PickerMetrics.footerHeight + 0.5
        }
        for _ in 0..<9 { slash.move(by: 1) }
        try await screen.until("the tenth row") { inView() }
        box.height = height
        try await screen.until("the same row in a shorter list") {
          inView() && abs((screen.frame("slash-completions")?.height ?? 0) - height) < 0.5
        }
        for step in Array(repeating: 1, count: 6) + Array(repeating: -1, count: 15) {
          slash.move(by: step)
          try await screen.until("\(slash.selected?.command ?? "") in \(height)") { inView() }
        }
        #expect(slash.selected?.command == "/environment")
      }
      await model.disconnect()
    }

    @Observable final class HeightBox {
      var height: CGFloat
      init(_ height: CGFloat) { self.height = height }
    }

    private struct Resized: View {
      let slash: SlashController
      let box: HeightBox
      var body: some View { SlashCompletions(slash: slash, height: box.height, choose: {}) }
    }

    /// Below the field on the new-thread screen, or above it where that has more room.
    @Test func aLongListStaysInAShortWindow() async throws {
      let model = try await model()
      for height in [480, 360] as [CGFloat] {
        model.newThreadDraft.text = ""
        let screen = HostedScreen(NewThreadView(model: model), size: CGSize(width: 720, height: height))
        defer { screen.close() }
        try await screen.until("the field") { screen.has("composer") }
        model.newThreadDraft.text = "/"
        let list = try await list(in: screen, height: height)
        #expect(list.minY >= -0.5 && list.maxY <= height + 0.5, "\(list) in \(height)")
      }
      await model.disconnect()
    }

    /// Above the field in a thread.
    @Test func aLongListStaysInAShortThread() async throws {
      var thread = PhoneFixture.thread("t1", owner: nil)
      thread.connectionId = "claude-1"
      let model = try await model(threads: [thread])
      let detail = ThreadDetail(thread: thread, turns: [], items: [], requests: [])
      let screen = HostedScreen(
        ComposerView(model: model, detail: detail)
          .frame(maxHeight: .infinity, alignment: .bottom)
          .slashCompletionsHost(),
        size: CGSize(width: 720, height: 300))
      defer { screen.close() }
      try await screen.until("the field") { screen.has("composer") }
      model.composerText = "/"
      let list = try await list(in: screen, height: 300)
      #expect(list.minY >= -0.5, "\(list)")
      await model.disconnect()
    }
  }
#endif
