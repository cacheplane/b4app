#if os(macOS)
  import AppKit
  import SwiftUI
  import Testing
  import WorkspaceProtocol

  @testable import WorkspaceUI

  /// When a new thread's page is at rest and when it is started, and what of it shows then.
  @Suite(.serialized) @MainActor struct NewThreadStageTests {
    // MARK: The rule

    @Test func openingDoesNotStartIt() {
      #expect(!NewThreadStage(draft: "").isStarted)
      #expect(NewThreadStage(draft: "Find the flaky test").isStarted)
    }

    @Test(arguments: [NewThreadStage.Event.fieldPressed, .typed])
    func aPressOrACharacterStartsIt(_ event: NewThreadStage.Event) {
      var stage = NewThreadStage(draft: "")
      #expect(stage.take(event) && stage.isStarted)
      #expect(!stage.take(event) && stage.isStarted)
    }

    @Test(arguments: [NewThreadStage.Event.pressedOutside, .escaped, .keyboardPutAway])
    func outsideEscAndTheKeyboardRestIt(_ event: NewThreadStage.Event) {
      var stage = NewThreadStage(draft: "Words are kept")
      #expect(stage.take(event) && !stage.isStarted)
      #expect(!stage.take(event) && !stage.isStarted)
    }

    @Test func theOptionsAreThereToFixAStartAndForVoiceOver() {
      func shows(_ started: Bool, _ fix: Bool, _ key: Bool) -> Bool {
        NewThreadStage.showsOptions(isStarted: started, needsFixing: fix, reachesByKey: key)
      }
      #expect(!shows(false, false, false))
      #expect(shows(true, false, false) && shows(false, true, false) && shows(false, false, true))
    }

    // MARK: The page

    private static let size = CGSize(width: 720, height: 600)

    private func page() async throws -> (WorkspaceModel, HostedScreen) {
      let model = try await Phone.macModel(ScriptedTransport())
      let screen = HostedScreen(NewThreadView(model: model), size: Self.size)
      try await screen.until("the field") { screen.has("composer") && screen.has("send") }
      return (model, screen)
    }

    private func click(_ screen: HostedScreen, _ id: String) throws {
      let frame = try #require(screen.frame(id))
      screen.click(at: CGPoint(x: frame.midX, y: Self.size.height - frame.midY))
    }

    /// Presses the folder until it takes the press, which it does once it has come.
    private func openPlaces(_ screen: HostedScreen) async throws {
      for _ in 0..<40 where !screen.has("place-palette") {
        try click(screen, "picker-place")
        try await Task.sleep(for: .milliseconds(150))
      }
      try await screen.until("the places") { screen.has("place-palette") }
    }

    private func write(in screen: HostedScreen) throws {
      let frame = try #require(screen.frame("composer"))
      // Told to the page and not to the text view, which would wait in a loop of its own for the release.
      let window = try #require(screen.window.window as? BackgroundWindow)
      window.simulatedButton = false
      screen.click(at: CGPoint(x: frame.midX, y: Self.size.height - frame.midY))
      window.simulatedButton = nil
    }

    @Test func aClickInTheFieldBringsTheOptions() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      #expect(!screen.has("picker-place"))
      let field = screen.frame("composer")
      try write(in: screen)
      try await screen.until("the options") { screen.has("picker-place") && screen.has("picker-permission") }
      #expect(screen.frame("composer") == field)
      await model.disconnect()
    }

    @Test func aClickOutsideTakesThemAndKeepsTheWords() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      model.newThreadDraft.text = "Find the flaky test"
      try await screen.until("the options") { screen.has("picker-place") }
      screen.click(at: CGPoint(x: 40, y: 40))
      try await screen.until("at rest") { !screen.has("picker-place") }
      #expect(model.newThreadDraft.text == "Find the flaky test")
      #expect(screen.has("send"))
      try write(in: screen)
      try await screen.until("started again") { screen.has("picker-place") }
      // Emptying the field is not leaving it.
      model.newThreadDraft.text = ""
      try await Task.sleep(for: .milliseconds(300))
      #expect(screen.has("picker-place"))
      await model.disconnect()
    }

    /// A second press meant for the words must not open what cannot be seen yet.
    @Test func anOptionTakesNoPressBeforeItHasCome() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try write(in: screen)
      try await screen.until("the options") { screen.has("picker-place") }
      try click(screen, "picker-place")
      try await Task.sleep(for: .milliseconds(200))
      #expect(!screen.has("place-palette"))
      try await openPlaces(screen)
      await model.disconnect()
    }

    @Test func aClickInTheChoicesDoesNot() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      try write(in: screen)
      try await screen.until("the options") { screen.has("picker-place") }
      // Between the folder and the provider, where nothing takes it.
      let row = try #require(screen.frame("composer-choices"))
      screen.click(at: CGPoint(x: row.midX - 40, y: Self.size.height - row.midY))
      try await Task.sleep(for: .milliseconds(700))
      #expect(screen.has("picker-place"))
      try await openPlaces(screen)
      try click(screen, "no-folder")
      try await screen.until("the places closed") {
        !screen.has("place-palette") && screen.has("picker-place")
      }
      try await Task.sleep(for: .milliseconds(300))
      #expect(screen.has("picker-place"))
      await model.disconnect()
    }

    @Test func escClosesTheListFirst() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      model.newThreadDraft.text = "/"
      try await screen.until("the list") { screen.has("slash-completions") }
      model.newThreadFocusRequest += 1
      try await screen.until("the cursor") { screen.firstResponder is ComposerNSTextView }
      let editor = try #require(screen.firstResponder as? ComposerNSTextView)
      editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
      try await screen.until("no list") { !screen.has("slash-completions") }
      try await screen.until("the options stay") { screen.has("picker-place") }
      editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
      try await screen.until("at rest") { !screen.has("picker-place") }
      #expect(model.newThreadDraft.text == "/")
      await model.disconnect()
    }

    /// The list is over the page, and not outside it; past both it goes, and so do the options.
    @Test func aClickPastTheListRestsThePage() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      model.newThreadDraft.text = "/"
      try await screen.until("the list") { screen.has("slash-completions") }
      try await Task.sleep(for: .milliseconds(300))
      screen.window.host.layoutSubtreeIfNeeded()
      let list = try #require(screen.frame("slash-completions"))
      // Its edge, where no row takes it.
      screen.click(at: CGPoint(x: list.minX + 3, y: Self.size.height - list.maxY + 3))
      try await Task.sleep(for: .milliseconds(300))
      #expect(screen.has("picker-place"))
      screen.click(at: CGPoint(x: 20, y: 20))
      try await screen.until("at rest") { !screen.has("slash-completions") && !screen.has("picker-place") }
      #expect(model.newThreadDraft.text == "/")
      await model.disconnect()
    }

    /// The thread list's popover stands over the page's edge, and is none of it.
    @Test func aClickInTheSidebarsPopoverIsNotOne() async throws {
      let model = try await Phone.macModel(ScriptedTransport())
      let peek = SidebarPeek()
      let screen = HostedScreen(NewThreadView(model: model).environment(peek), size: Self.size)
      defer { screen.close() }
      model.newThreadDraft.text = "Find the flaky test"
      try await screen.until("the options") { screen.has("picker-place") }
      peek.popover = CGRect(x: 0, y: 20, width: 200, height: 120)
      peek.hover.toggle("a", selected: nil)
      screen.click(at: CGPoint(x: 40, y: 40))
      try await Task.sleep(for: .milliseconds(300))
      #expect(screen.has("picker-place"))
      peek.hover.dismiss()
      screen.click(at: CGPoint(x: 40, y: 40))
      try await screen.until("at rest") { !screen.has("picker-place") }
      await model.disconnect()
    }

    /// For who reaches things by a switch, a key or a word: at rest nothing else says that there are options.
    @Test func theFieldCanShowTheOptions() async throws {
      let (model, screen) = try await page()
      defer { screen.close() }
      func action() -> NSAccessibilityCustomAction? {
        screen.elements.lazy.flatMap(\.customActions).first { $0.name == "Show options" }
      }
      try await screen.until("the action") { action() != nil }
      _ = action()?.handler?()
      try await screen.until("the options") { screen.has("picker-place") }
      try await screen.until("nothing more to show") { action() == nil }
      await model.disconnect()
    }

    /// Why Send is off is there with the options to fix it, on a page nobody has touched.
    @Test func aBlockedDraftShowsThemAtRest() async throws {
      let empty = WorkEnvironment(
        id: "p4", name: "Empty", createdAt: PhoneFixture.at(-700), updatedAt: PhoneFixture.at(-700),
        folders: [], ownerDeviceId: nil)
      let model = try await Phone.macModel(ScriptedTransport(), environments: Phone.macEnvironments + [empty])
      model.newThreadDraft.selectEnvironment("p4")
      let screen = HostedScreen(NewThreadView(model: model), size: Self.size)
      defer { screen.close() }
      try await screen.until("the options") { screen.has("picker-place") && screen.has("new-thread-reason") }
      await model.disconnect()
    }
  }
#endif
