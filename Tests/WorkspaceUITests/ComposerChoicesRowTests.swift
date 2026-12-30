#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// The small menus under a composer, in the Mac's style and the iPhone's: what each one is to VoiceOver,
  /// and what gives way as the row gets narrow. Every width offered is worked out from the choices' own
  /// widths, so the tests hold in any font.
  @Suite(.serialized) @MainActor struct ComposerChoicesRowTests {
    private static let longFolder = "/tmp/" + String(repeating: "a-very-long-folder-name-", count: 5)
    private static let longModel = String(repeating: "long-model", count: 6)
    /// The Mac's narrowest line (the composer small menus design, "When the Mac's room runs out").
    private static let narrowest: CGFloat = 432
    private let macFloor = ChoiceLabel.folderFloor(.mac)
    private let phoneFloor = ChoiceLabel.folderFloor(.phone)
    private let modelFloor = ChoiceLabel.phoneModelFloor

    /// A row laid out at one width. A choice that is not drawn measures NaN, which fails every comparison.
    private struct Row {
      let screen: HostedScreen
      let height: CGFloat

      func width(_ id: String) -> CGFloat { frame(id).width }
      /// From the window's top-left corner.
      func frame(_ id: String) -> CGRect {
        guard let frame = screen.frame(id) else {
          return CGRect(x: CGFloat.nan, y: .nan, width: .nan, height: .nan)
        }
        return CGRect(
          x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
      }
    }

    /// Lays the row out `width` wide, reads it, and closes it.
    private func row(
      _ model: WorkspaceModel, _ source: ComposerPickerMenu.Source, _ style: ComposerChoicesRow.Style,
      width: CGFloat, typeSize: DynamicTypeSize = .large, isShort: Bool = false,
      openPlaces: @escaping () -> Void = {},
      read: (Row) async throws -> Void
    ) async throws {
      let height: CGFloat = 200
      let screen = HostedScreen(
        ComposerChoicesRow(model: model, source, style: style, isShort: isShort, openPlaces: openPlaces)
          .dynamicTypeSize(typeSize)
          .frame(maxHeight: .infinity, alignment: .top),
        size: CGSize(width: width, height: height))
      defer { screen.close() }
      try await screen.until("the row") { screen.has("composer-choices") }
      try await read(Row(screen: screen, height: height))
    }

    /// The widths of the choices, by identifier; NaN for one not drawn.
    private struct Widths {
      var drawn: [String: CGFloat] = [:]
      subscript(id: String) -> CGFloat { drawn[id] ?? .nan }
    }

    /// Each choice's width with room to spare.
    private func naturals(
      _ model: WorkspaceModel, _ source: ComposerPickerMenu.Source, _ style: ComposerChoicesRow.Style
    ) async throws -> Widths {
      var widths = Widths()
      try await row(model, source, style, width: 2_000) { row in
        for id in [
          "picker-place", "picker-provider", "picker-model", "picker-runtime", "picker-permission",
        ] { widths.drawn[id] = row.screen.frame(id)?.width }
      }
      return widths
    }

    private func draft(
      _ model: WorkspaceModel, folder: String? = longFolder, chosen: String? = nil,
      permission: String? = nil
    ) -> NewThreadDraft {
      let draft = NewThreadDraft(model: model, environmentId: nil)
      if let folder { draft.chooseFolder(folder) }
      draft.selectRuntime(connectionId: "claude-1", model: chosen)
      draft.selectPermission(permission)
      return draft
    }

    private static func thread(_ connectionId: String) -> ConversationThread {
      var thread = PhoneFixture.thread("t1", owner: nil)
      thread.connectionId = connectionId
      thread.environmentId = "p1"
      return thread
    }

    private func same(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.5 }

    // MARK: The Mac

    @Test func macDrawsFourChoices() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      try await row(model, .draft(draft(model, folder: nil)), .mac, width: 720) { row in
        let screen = row.screen
        #expect(screen.element("picker-place")?.role == .button)
        for menu in ["picker-provider", "picker-model", "picker-permission"] {
          #expect(screen.element(menu)?.role == .menuButton, "\(menu)")
        }
        #expect(screen.label("picker-place") == "Folder")
        #expect(screen.label("picker-provider") == "Provider")
        #expect(screen.label("picker-model") == "Model")
        #expect(screen.label("picker-permission") == "Permissions")
        #expect(screen.value("picker-place") == "No folder")
        #expect(screen.value("picker-provider") == "Claude Code")
        #expect(screen.value("picker-model") == "Default model")
        #expect(screen.value("picker-permission") == "As configured")
        #expect(!screen.has("picker-runtime"))
        // The folder on the left, the rest in order against the right edge.
        let frames = ["picker-place", "picker-provider", "picker-model", "picker-permission"]
          .map(row.frame)
        for (left, right) in zip(frames, frames.dropFirst()) { #expect(left.maxX <= right.minX) }
        let inset = ComposerField<EmptyView>.textLeading - ChoiceLabel.horizontalInset(.mac)
        #expect(same(frames[0].minX, inset))
        #expect(same(frames[3].maxX, 720 - inset))
      }
      await model.disconnect()
    }

    @Test func macKeepsThePermissionWholeAt432() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      let source = ComposerPickerMenu.Source.draft(draft(model, permission: "bypassPermissions"))
      let natural = try await naturals(model, source, .mac)
      try await row(model, source, .mac, width: Self.narrowest) { row in
        #expect(same(row.width("picker-permission"), natural["picker-permission"]))
        #expect(row.width("picker-place") >= macFloor - 0.5)
        #expect(same(row.width("picker-model"), natural["picker-model"]))
        // Its logo and arrow only; its name is still spoken.
        #expect(row.width("picker-provider") < natural["picker-provider"] - 20)
        #expect(row.screen.value("picker-provider") == "Claude Code")
        #expect(row.frame("picker-permission").maxX <= Self.narrowest)
      }
      await model.disconnect()
    }

    @Test func macCutsOnlyTheFolderFirst() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      let source = ComposerPickerMenu.Source.draft(draft(model, permission: "plan"))
      let natural = try await naturals(model, source, .mac)
      let kept = ["picker-provider", "picker-model", "picker-permission"]
      let rest = kept.reduce(0) { $0 + natural[$1] }
      try await row(model, source, .mac, width: macFloor + rest + 60) { row in
        for id in kept { #expect(same(row.width(id), natural[id]), "\(id)") }
        let folder = row.width("picker-place")
        #expect(folder >= macFloor - 0.5)
        #expect(folder < natural["picker-place"])
      }
      await model.disconnect()
    }

    @Test func macCutsALongModelLast() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      let source = ComposerPickerMenu.Source.draft(
        draft(model, chosen: Self.longModel, permission: "bypassPermissions"))
      let natural = try await naturals(model, source, .mac)
      try await row(model, source, .mac, width: Self.narrowest) { row in
        #expect(same(row.width("picker-permission"), natural["picker-permission"]))
        #expect(row.width("picker-model") < natural["picker-model"])
        // The folder is at its floor before the model gives anything; a cut line may leave it a little.
        #expect(row.width("picker-place") >= macFloor - 0.5)
        #expect(row.width("picker-place") < macFloor + 10)
        #expect(row.width("picker-provider") < natural["picker-provider"] - 20)
        #expect(row.frame("picker-permission").maxX <= Self.narrowest)
      }
      await model.disconnect()
    }

    /// A folder shorter than its floor is not widened to it.
    @Test func macDoesNotPadAShortFolder() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      let source = ComposerPickerMenu.Source.draft(draft(model, folder: "/tmp/b4"))
      let natural = try await naturals(model, source, .mac)
      let folder = natural["picker-place"]
      #expect(folder < 100)
      try await row(model, source, .mac, width: Self.narrowest) { row in
        #expect(same(row.width("picker-place"), folder))
      }
      await model.disconnect()
    }

    @Test func aThreadsProviderIsText() async throws {
      let thread = Self.thread("claude-1")
      let model = try await Phone.macModel(ScriptedTransport(), threads: [thread])
      try await row(model, .thread(thread), .mac, width: 720) { row in
        let screen = row.screen
        #expect(screen.element("picker-provider")?.role == .staticText)
        #expect(screen.label("picker-provider") == "Provider")
        #expect(screen.value("picker-provider") == "Claude Code")
        #expect(screen.element("picker-model")?.role == .menuButton)
        #expect(screen.element("picker-permission")?.role == .menuButton)
        #expect(!screen.has("picker-place"))
        #expect(screen.controls.count == 2, "\(screen.controls)")
      }
      await model.disconnect()
    }

    @Test func aB4ThreadIsOnlyItsRoutesName() async throws {
      let thread = Self.thread("b4-p1")
      let model = try await Phone.macModel(ScriptedTransport(), threads: [thread])
      let agent = try #require(model.connection(id: "b4-p1"))
      try await row(model, .thread(thread), .mac, width: 720) { row in
        #expect(row.screen.value("picker-provider") == model.startLabel(for: agent))
        #expect(row.screen.controls.isEmpty, "\(row.screen.controls)")
      }
      await model.disconnect()
    }

    @Test func noRuntimeStillOpensTheFolder() async throws {
      let model = try await Phone.macModel(ScriptedTransport(), connections: [])
      let draft = NewThreadDraft(model: model, environmentId: "p2")
      // At the narrowest too, where the provider would be its logo alone: with no logo, the words stay.
      for width in [720, 200] as [CGFloat] {
        try await row(model, .draft(draft), .mac, width: width) { row in
          #expect(row.screen.element("picker-provider")?.role == .staticText)
          #expect(row.screen.value("picker-provider") == "No runtime")
          #expect(row.width("picker-provider") > 60)
          #expect(row.screen.element("picker-place")?.role == .button)
          #expect(!row.screen.has("picker-model"))
          #expect(!row.screen.has("picker-permission"))
        }
      }
      await model.disconnect()
    }

    /// The raised fill is for a choice that opens: a thread's provider under the pointer draws none.
    @Test func onlyAChoiceThatOpensIsFilledUnderThePointer() async throws {
      let thread = Self.thread("claude-1")
      let model = try await Phone.macModel(ScriptedTransport(), threads: [thread])
      try await row(model, .thread(thread), .mac, width: 720) { row in
        let screen = row.screen
        let ids = ["picker-provider", "picker-model", "picker-permission"]
        let frames = ids.map(row.frame)
        // Inside each choice's own inset, where nothing but the fill is drawn.
        let edges = frames.map { CGPoint(x: $0.minX + 2, y: $0.midY) }
        let middles = frames.map { CGPoint(x: $0.midX, y: $0.midY) }
        let plain = try edges.map { try #require(screen.colour(at: $0)) }
        @MainActor func filled() -> [Bool] {
          zip(edges, plain).map { screen.colour(at: $0) != $1 }
        }
        #expect(filled() == [false, false, false])
        screen.move(to: middles[1])
        try await screen.until("the model's fill") { filled() == [false, true, false] }
        // The model's fill goes on the same move that puts the pointer on the provider.
        screen.move(to: middles[0])
        try await screen.until("no fill") { filled() == [false, false, false] }
        screen.move(to: middles[2])
        try await screen.until("the permission's fill") { filled() == [false, false, true] }
      }
      await model.disconnect()
    }

    @Test func openPlacesIsCalled() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      for style in [ComposerChoicesRow.Style.mac, .phone] {
        var opened = 0
        try await row(model, .draft(draft(model)), style, width: 720, openPlaces: { opened += 1 }) { row in
          let folder = row.frame("picker-place")
          row.screen.click(at: CGPoint(x: folder.midX, y: folder.midY))
          try await row.screen.until("the click") { opened > 0 }
        }
        #expect(opened == 1)
      }
      await model.disconnect()
    }

    /// Any item taken in a menu says that a choice was made, the current one chosen again included. The items
    /// are drawn here in the open, where they are checkboxes, so no system menu opens.
    @Test func everyChoiceInAMenuIsReported() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      let draft = draft(model, folder: nil)
      var chosen = 0
      let row = ComposerChoicesRow(model: model, .draft(draft), style: .mac, onChoice: { chosen += 1 })
      let screen = HostedScreen(
        VStack(alignment: .leading) {
          row.menus.providerItems
          row.menus.modelItems
          row.menus.permissionItems
        },
        size: CGSize(width: 400, height: 600))
      defer { screen.close() }
      @MainActor func take(_ title: String) async throws {
        let before = chosen
        try await screen.until(title) {
          screen.elements.contains { $0.role == .checkBox && $0.label == title }
        }
        let item = try #require(screen.elements.first { $0.role == .checkBox && $0.label == title }?.frame)
        screen.click(at: CGPoint(x: item.midX, y: 600 - item.midY))
        try await screen.until("\(title) taken") { chosen > before }
        #expect(chosen == before + 1, "\(title)")
      }
      try await take("Opus")
      #expect(draft.model == "opus")
      try await take("Plan mode")
      #expect(draft.permission == "plan")
      try await take("Claude Code")
      #expect(draft.model == "opus" && draft.permission == "plan")
      try await take("Claude Code (work)")
      #expect(draft.connection?.id == "claude-2")
      await model.disconnect()
    }

    /// In a thread too, where the choice goes to the coordinator.
    @Test func everyChoiceInAThreadsMenuIsReported() async throws {
      var thread = Self.thread("claude-1")
      thread.permission = "plan"
      let model = try await Phone.macModel(ScriptedTransport(), threads: [thread])
      var chosen = 0
      let row = ComposerChoicesRow(model: model, .thread(thread), style: .mac, onChoice: { chosen += 1 })
      let screen = HostedScreen(
        VStack(alignment: .leading) { row.menus.permissionItems }, size: CGSize(width: 400, height: 300))
      defer { screen.close() }
      try await screen.until("the items") { screen.elements.contains { $0.label == "Plan mode" } }
      let item = try #require(screen.elements.first { $0.label == "Plan mode" }?.frame)
      screen.click(at: CGPoint(x: item.midX, y: 300 - item.midY))
      try await screen.until("the choice") { chosen == 1 }
      await model.disconnect()
    }

    // MARK: The iPhone

    private static let phoneChoices = ["picker-place", "picker-runtime", "picker-permission"]

    @Test func phoneSpeaksTheProvider() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      try await row(model, .draft(draft(model)), .phone, width: 402) { row in
        #expect(row.screen.element("picker-runtime")?.role == .menuButton)
        #expect(row.screen.label("picker-runtime") == "Runtime and model")
        #expect(row.screen.value("picker-runtime") == "Claude Code, Default")
        #expect(row.screen.label("picker-place") == "Folder")
        #expect(row.screen.value("picker-permission") == "As configured")
        #expect(!row.screen.has("picker-provider"))
        #expect(!row.screen.has("picker-model"))
      }
      await model.disconnect()
    }

    /// A B4 agent decides its own model and permission: the row is the folder and the agent's name.
    @Test func phoneShowsAnAgentsFolderAndName() async throws {
      let model = try await ComposerChoicesTests.modelWithAgents()
      let draft = NewThreadDraft(model: model, environmentId: "p1")
      draft.selectRuntime(connectionId: "managed", model: nil)
      #expect(draft.connection?.id == "managed")
      try await row(model, .draft(draft), .phone, width: 370) { row in
        let screen = row.screen
        #expect(screen.value("picker-place") == "Atlas")
        #expect(screen.value("picker-runtime") == "research")
        #expect(!screen.has("picker-permission"))
        #expect(screen.controls.count == 2, "\(screen.controls)")
        // On one line, the name against the right edge.
        #expect(same(row.frame("picker-place").midY, row.frame("picker-runtime").midY))
        #expect(same(row.frame("picker-runtime").maxX, 370))
      }
      await model.disconnect()
    }

    /// Short of room in the field: the folder is cut to its floor, then the model to its own, and then the
    /// permission is its shield.
    @Test func theFieldsLineCutsInOrder() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      let source = ComposerPickerMenu.Source.draft(
        draft(model, chosen: Self.longModel, permission: "acceptEdits"))
      let natural = try await naturals(model, source, .phone)
      let (runtime, permission) = (natural["picker-runtime"], natural["picker-permission"])
      func oneLine(_ row: Row, _ width: CGFloat) {
        let frames = Self.phoneChoices.map(row.frame)
        for frame in frames { #expect(same(frame.midY, frames[0].midY) && frame.height >= 44, "\(frame)") }
        #expect(frames[0].minX >= -0.5 && frames[2].maxX <= width + 0.5, "\(frames) in \(width)")
        #expect(frames[0].maxX <= frames[1].minX + 0.5 && frames[1].maxX <= frames[2].minX + 0.5)
      }
      let roomy = phoneFloor + 40 + runtime + permission
      try await row(model, source, .phone, width: roomy) { row in
        oneLine(row, roomy)
        #expect(
          same(row.width("picker-runtime"), runtime) && same(row.width("picker-permission"), permission))
        #expect(row.width("picker-place") < natural["picker-place"])
      }
      let shorter = phoneFloor + modelFloor + 40 + permission
      try await row(model, source, .phone, width: shorter) { row in
        oneLine(row, shorter)
        #expect(same(row.width("picker-permission"), permission))
        #expect(row.width("picker-place") < phoneFloor + 12)
        #expect(row.width("picker-runtime") < runtime)
      }
      let least = phoneFloor + modelFloor + permission - 20
      try await row(model, source, .phone, width: least) { row in
        oneLine(row, least)
        #expect(row.width("picker-permission") < permission - 20)
        #expect(row.screen.value("picker-permission") == "Accept edits")
      }
      // Never a stub of a name: with no room for one that can be read, the folder is its icon.
      let shield = permission - 60
      let short = phoneFloor + modelFloor + shield - 40
      try await row(model, source, .phone, width: short) { row in
        oneLine(row, short)
        #expect(row.width("picker-place") < 60)
        #expect(row.width("picker-runtime") > modelFloor)

      }
      await model.disconnect()
    }

    /// "Permissions", before one is chosen, says nothing the folder's name should be cut for.
    @Test func anUnchosenPermissionGivesWayFirst() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      let source = ComposerPickerMenu.Source.draft(draft(model, folder: nil))
      let natural = try await naturals(model, source, .phone)
      let whole = Self.phoneChoices.reduce(0) { $0 + natural[$1] }
      try await row(model, source, .phone, width: whole + 4) { row in
        #expect(same(row.width("picker-permission"), natural["picker-permission"]))
      }
      try await row(model, source, .phone, width: whole - 20) { row in
        #expect(same(row.width("picker-place"), natural["picker-place"]))
        #expect(same(row.width("picker-runtime"), natural["picker-runtime"]))
        #expect(row.width("picker-permission") < natural["picker-permission"] - 20)
        #expect(row.screen.value("picker-permission") == "As configured")
      }
      await model.disconnect()
    }

    @Test func aPermissionThatNeverAsksStaysInWords() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      let source = ComposerPickerMenu.Source.draft(
        draft(model, chosen: Self.longModel, permission: "bypassPermissions"))
      let natural = try await naturals(model, source, .phone)["picker-permission"]
      // The folder is its icon, then the model its logo, and where that is not enough each has a line.
      for (width, lines) in [(320, 1), (natural + 100, 1), (natural + 40, 3)] as [(CGFloat, Int)] {
        try await row(model, source, .phone, width: width) { row in
          #expect(same(row.width("picker-permission"), natural), "\(width)")
          #expect(Set(Self.phoneChoices.map { row.frame($0).midY.rounded() }).count == lines, "\(width)")
          #expect(row.frame("picker-permission").maxX <= width + 0.5, "\(width)")
          #expect(row.frame("picker-place").minX >= -0.5, "\(width)")
          #expect(row.width("picker-place") >= 24 && row.width("picker-runtime") >= 24, "\(width)")
        }
      }
      await model.disconnect()
    }

    /// Beside a notice or a failed start the largest text has no room for three lines.
    @Test(arguments: ["plan", "bypassPermissions"])
    func phoneTakesTwoLinesWhereItIsShort(_ permission: String) async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      let source = ComposerPickerMenu.Source.draft(draft(model, permission: permission))
      let natural = try await naturals(model, source, .phone)
      let neverAsks = permission == "bypassPermissions"
      try await row(model, source, .phone, width: 270, typeSize: .accessibility1, isShort: true) { row in
        let frames = Self.phoneChoices.map(row.frame)
        #expect(Set(frames.map { $0.midY.rounded() }).count == 2)
        // The model is on the line of the one that is its icon alone.
        #expect(same(frames[1].midY, frames[neverAsks ? 0 : 2].midY))
        #expect(frames[0].minY < frames[2].minY)
        let (whole, icon) =
          neverAsks ? ("picker-permission", "picker-place") : ("picker-place", "picker-permission")
        #expect(row.width(whole) > row.width(icon) && row.width(icon) < natural[icon] - 10)
      }
      await model.disconnect()
    }

    @Test func phoneGivesEachChoiceALineAtAccessibilitySizes() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      try await row(
        model, .draft(draft(model, permission: "plan")), .phone, width: 402, typeSize: .accessibility1
      ) { row in
        let frames = Self.phoneChoices.map(row.frame)
        for (above, below) in zip(frames, frames.dropFirst()) {
          #expect(above.maxY <= below.minY + 0.5)
          #expect(same(above.minX, below.minX))
        }
      }
      await model.disconnect()
    }
  }
#endif
