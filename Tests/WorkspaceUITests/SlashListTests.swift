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

    // MARK: The heights

    /// Lines as tall as an accessibility text size might make them.
    private static let lines = SlashHeights.Lines(command: 40, title: 46, note: 34, heading: 41)
    private static let standard = SlashHeights(.large, lines: lines)
    private static let large = SlashHeights(.accessibility3, lines: lines)

    /// The list as "/" opens it: the draft's three commands, which have a value, the workspace's one, and the
    /// runtime's twelve, which have an argument.
    private func opened(_ model: WorkspaceModel) -> SlashController {
      let slash = SlashController(workspace: model, target: .draft)
      slash.textChanged(from: "", to: "/")
      return slash
    }

    @Test func aStandardTextSizeKeepsTheFixedHeights() async throws {
      let model = try await model()
      let sections = opened(model).sections
      for size in DynamicTypeSize.allCases where !size.isAccessibilitySize {
        let heights = SlashHeights(size, lines: Self.lines)
        for item in sections.flatMap(\.items) {
          #expect(heights.row(item) == 32)
          #expect(heights.firstLine(item) == nil)
        }
        #expect(heights.heading == 28)
        #expect(heights.underRows == 41)
        // Eight rows (256) and three headings (84), though it lists more; the inset (16); the footer.
        #expect(heights.full(sections) == 397)
        // One heading and one row, the inset and the footer.
        #expect(heights.least(sections) == 117)
        #expect(heights.head(sections) == 36)
      }
      await model.disconnect()
    }

    @Test func anAccessibilityTextSizeMakesRoomForEveryLine() async throws {
      let model = try await model()
      let slash = opened(model)
      let sections = slash.sections
      #expect(sections.flatMap(\.items).contains { $0.trailing == nil })
      for size in DynamicTypeSize.allCases where size.isAccessibilitySize {
        let heights = SlashHeights(size, lines: Self.lines)
        for item in sections.flatMap(\.items) {
          // The command, its title, its value or argument where it has one, and 4 pt over and under them.
          let expected: CGFloat = item.trailing == nil ? 94 : 128
          #expect(heights.row(item) == expected, "\(item.id)")
          #expect(heights.firstLine(item) == 40)
        }
        #expect(heights.heading == 49)
        #expect(heights.underRows == 43)
        // One heading and one whole row, the tallest (128), over the footer.
        #expect(heights.least(sections) == 236)
        #expect(heights.head(sections) == 57)
        // The first eight rows, one of them (94) without a value, and three headings.
        #expect(heights.full(sections) == 1196)
      }
      // A token lists what it matches under no heading, and leaves no room for one.
      slash.textChanged(from: "/", to: "/tool")
      #expect(Self.large.least(slash.sections) == 187)
      #expect(Self.large.head(slash.sections) == 8)
      #expect(Self.standard.least(slash.sections) == 117)
      slash.textChanged(from: "/tool", to: "/")
      // A value has no command: its title, and "Current" under the one in use.
      slash.select(CommandID.draftPermission.rawValue)
      _ = await slash.choose()
      #expect(slash.items.contains { $0.isCurrent })
      for item in slash.items {
        #expect(item.command == nil && item.secondary == nil)
        let expected: CGFloat = item.isCurrent ? 88 : 54
        #expect(Self.large.row(item) == expected, "\(item.title)")
        #expect(Self.large.firstLine(item) == 46)
      }
      await model.disconnect()
    }

    /// Why a pick failed has a second line in the footer where rows stack. A card already placed has the room
    /// for it without its first heading, the picked row still whole.
    @Test func aFailureTakesTheFirstHeadingsPlace() async throws {
      let model = try await model()
      let slash = opened(model)
      let sections = slash.sections
      let failing = Self.large.failing(true)
      #expect(failing.underRows == 77)
      #expect(failing.row(sections[0].items[0]) == 128)
      #expect(failing.full(sections) == 1230)
      // One whole row, the tallest (128), over the footer: no more than the card had.
      #expect(failing.least(sections) == 221)
      #expect(failing.least(sections) <= Self.large.least(sections))
      #expect(failing.head(sections) == 8)
      // Under no heading the card grows by the line.
      slash.textChanged(from: "/", to: "/tool")
      #expect(failing.least(slash.sections) == 221)
      #expect(failing.failing(false) == Self.large)
      #expect(Self.standard.failing(true) == Self.standard)
      await model.disconnect()
    }

    /// A room too small for the failure's second line keeps the footer's ordinary height: the words of a
    /// failure never push the card over the field, nor further over it.
    @Test func aFailureNeverPushesTheCardOverTheField() async throws {
      let model = try await model()
      let slash = opened(model)
      for listed in ["/", "/tool"] {
        slash.textChanged(from: "/", to: listed)
        let sections = slash.sections
        func fit(_ room: CGFloat, failing: Bool) -> (fit: SlashFit, heights: SlashHeights) {
          SlashFit.of(
            .above, field: CGRect(x: 0, y: room + SlashFit.gap, width: 400, height: 44), screen: 800,
            sections: sections, heights: Self.large, failing: failing)
        }
        for room in stride(from: 0 as CGFloat, through: 400, by: 1) {
          let plain = fit(room, failing: false)
          let failed = fit(room, failing: true)
          #expect(failed.fit.overField <= plain.fit.overField, "\(listed) in \(room)")
        }
        // With the room for it, the second line is there.
        #expect(fit(300, failing: true).heights == Self.large.failing(true))
        #expect(fit(150, failing: true).heights == Self.large)
        #expect(fit(150, failing: true).fit == fit(150, failing: false).fit)
      }
      await model.disconnect()
    }

    /// A value made of two names has a line for each where rows stack, and one line at a standard size.
    @Test func aValueOfTwoNamesHasALineForEach() async throws {
      let model = try await model()
      let slash = opened(model)
      slash.select(CommandID.draftRuntime.rawValue)
      _ = await slash.choose()
      let items = slash.items
      #expect(items.contains { $0.title == "Claude Code \u{00B7} Sonnet" })
      for item in items {
        #expect(item.parts?.whole == "Claude Code")
        #expect(item.parts?.title == item.title)
        // Two titles' lines, "Current" under the one in use, and 4 pt over and under them.
        #expect(Self.large.row(item) == (item.isCurrent ? 134 : 100), "\(item.title)")
        #expect(Self.large.firstLine(item) == 46)
        #expect(Self.standard.row(item) == 32)
      }
      await model.disconnect()
    }

    // MARK: The list drawn

    /// In a list too narrow for a runtime and its model on one line, each model is still told apart.
    @Test func valuesOfOneRuntimeAreToldApart() async throws {
      let model = try await model()
      let slash = opened(model)
      slash.select(CommandID.draftRuntime.rawValue)
      _ = await slash.choose()
      let heights = Self.large
      let height = heights.full(slash.sections)
      let size = CGSize(width: 132, height: height)
      let box = HeightBox(height)
      let screen = HostedScreen(Resized(slash: slash, box: box, heights: heights), size: size)
      defer { screen.close() }
      try await screen.until("the list") { screen.has("slash-completions") }
      let path = FileManager.default.temporaryDirectory.appending(path: "slash-values-\(UUID())").path
      defer {
        for look in ["light", "dark"] { try? FileManager.default.removeItem(atPath: "\(path)-\(look).png") }
      }
      try await screen.capture(to: path)
      let data = try Data(contentsOf: URL(fileURLWithPath: "\(path)-light.png"))
      let image = try #require(NSBitmapImageRep(data: data)?.cgImage)
      let scale = CGFloat(image.width) / size.width
      var drawn: [Data] = []
      // The first is selected and one is in use; the rest differ by their model alone.
      for item in slash.items.dropFirst() where !item.isCurrent {
        let element = screen.elements.first { $0.identifier == "slash-row" && $0.label == item.title }
        let row = try #require(element?.frame)
        guard row.minY > heights.footer else { continue }
        // Rows start on whole points, so the same words are the same pixels.
        let part = CGRect(
          x: row.minX * scale, y: (size.height - row.maxY) * scale, width: row.width * scale,
          height: row.height * scale)
        let pixels = try #require(image.cropping(to: part))
        drawn.append(try #require(NSBitmapImageRep(cgImage: pixels).tiffRepresentation))
      }
      #expect(drawn.count >= 2)
      #expect(Set(drawn).count == drawn.count)
      await model.disconnect()
    }

    /// The rows are drawn at the heights the card is placed by, one under the other, at both kinds of size.
    @Test func theRowsAreAsTallAsTheRuleSays() async throws {
      let model = try await model()
      for heights in [Self.standard, Self.large] {
        let slash = opened(model)
        let box = HeightBox(heights.full(slash.sections))
        let screen = HostedScreen(
          Resized(slash: slash, box: box, heights: heights).frame(maxHeight: .infinity, alignment: .bottom),
          size: CGSize(width: 400, height: 1400))
        defer { screen.close() }
        try await screen.until("the list") { screen.has("slash-completions") }
        let card = try #require(screen.frame("slash-completions"))
        #expect(abs(card.height - box.height) < 0.5)
        #expect(abs(card.width - 400) < 0.5)
        // From the card's top down: the inset, then each heading and its rows.
        var top = card.maxY - 8
        for section in slash.sections {
          top -= heights.heading
          for item in section.items {
            let spoken = "\(item.command ?? ""),"
            let drawn = screen.elements.first {
              $0.identifier == "slash-row" && $0.label?.hasPrefix(spoken) == true
            }
            let row = try #require(drawn?.frame)
            #expect(abs(row.maxY - top) < 0.5, "\(item.id)")
            #expect(abs(row.height - heights.row(item)) < 0.5, "\(item.id)")
            top -= heights.row(item)
          }
        }
      }
      await model.disconnect()
    }

    /// The arrow keys' row is always whole in the list, however short it is, and after it gets shorter.
    @Test func thePickedRowIsAlwaysInView() async throws {
      let model = try await model()
      let cases: [(SlashHeights, CGFloat?)] = [(Self.standard, nil), (Self.standard, 220), (Self.large, nil)]
      for (heights, room) in cases {
        let slash = opened(model)
        let height = room ?? heights.least(slash.sections)
        #expect(slash.items.count == 16)
        let box = HeightBox(height + 100)
        let screen = HostedScreen(
          Resized(slash: slash, box: box, heights: heights).frame(maxHeight: .infinity, alignment: .bottom),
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
          return row.maxY <= card.maxY + 0.5 && row.minY >= card.minY + heights.footer + 0.5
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
      let heights: SlashHeights
      var body: some View {
        SlashCompletions(slash: slash, height: box.height, heights: heights, choose: {})
      }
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
