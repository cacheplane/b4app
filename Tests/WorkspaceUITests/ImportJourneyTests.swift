#if os(macOS)
  import AppKit
  import NIOTransport
  import SwiftUI
  import Testing
  import WorkspaceProtocol
  @testable import Coordinator
  @testable import WorkspaceUI

  /// The coordinator's own adapter, but for how it reads a preview: on a busy Mac a fake's processes can take longer
  /// to start than the time a preview has.
  private nonisolated struct PreviewAdapter: AgentAdapter, SessionDiscovering, SessionPreviewing {
    typealias Runtime = AgentAdapter & SessionDiscovering & SessionPreviewing
    typealias Read = @Sendable (any Runtime, NativeSessionRef) async throws -> ThreadPreview.Result
    let runtime: any Runtime
    let read: Read
    var kind: ConnectionKind { runtime.kind }

    static let pair = PreviewText.pair("earlier question", "earlier answer")
    /// Starts no process.
    static let prompt: Read = { _, _ in pair }

    /// The coordinator's own adapters, with those of the kinds in `reads` wrapped.
    static func factory(_ reads: [ConnectionKind: Read]) -> SessionService.AdapterFactory {
      { connection, environment, version, secrets in
        let adapter = try SessionService.defaultAdapterFactory(connection, environment, version, secrets)
        guard let read = reads[connection.kind] else { return adapter }
        return PreviewAdapter(runtime: try #require(adapter as? any Runtime), read: read)
      }
    }

    func previewSession(_ ref: NativeSessionRef) async throws -> ThreadPreview.Result {
      try await read(runtime, ref)
    }

    func discoverSessions(expectedScope: String) async throws -> NativeSessionPage {
      try await runtime.discoverSessions(expectedScope: expectedScope)
    }
    func inspectConnection() async throws -> ConnectionInspection { try await runtime.inspectConnection() }
    func createSession(_ input: NewSessionInput) async throws -> NativeSessionRef {
      try await runtime.createSession(input)
    }
    func loadSession(_ ref: NativeSessionRef) async throws -> SessionSnapshot {
      try await runtime.loadSession(ref)
    }
    func sendTurn(_ ref: NativeSessionRef, input: TurnInput) async throws -> SubmissionReceipt {
      try await runtime.sendTurn(ref, input: input)
    }
    func interrupt(_ ref: NativeSessionRef, turn: ActiveTurnRef) async throws -> StopReceipt {
      try await runtime.interrupt(ref, turn: turn)
    }
    func respond(_ ref: RuntimeRequestRef, response: RuntimeResponse) async throws {
      try await runtime.respond(ref, response: response)
    }
    func reconcile(_ ref: NativeSessionRef, turn: ActiveTurnRef?) async throws -> ReconcileResult {
      try await runtime.reconcile(ref, turn: turn)
    }
    func events() -> AsyncStream<AdapterEvent> { runtime.events() }
    func dispose() async { await runtime.dispose() }
  }

  /// Drive the NSHostingView's actual accessibility controls through the command catalog,
  /// side sockets, and coordinator. A private home keeps the real provider homes out of tests.
  ///
  /// Serialized because SwiftUI has one field editor for the text fields of every window in the process. A second
  /// sheet that focuses its search field takes the editor from the first, which commits the text marked there. A
  /// suite that focuses a SwiftUI text field must not run beside this one.
  @Suite(.serialized) @MainActor struct ImportJourneyTests {
    @Test func recentsAndProjects() async throws {
      let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: home) }
      let projects = home.appendingPathComponent("projects")
      let cwd = home.appendingPathComponent("work")
      let dir = projects.appendingPathComponent("fixture")
      for url in [dir, cwd] {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      }
      let id = UUID().uuidString.lowercased()
      var lines = Data()
      for (role, text) in [("user", "Check layouts"), ("assistant", "The layout is ready")] {
        let user = role == "user"
        let content: JSONValue = user ? .string(text) : [["type": "text", "text": .string(text)]]
        let row: JSONValue = [
          "sessionId": .string(id), "cwd": .string(cwd.path), "type": .string(role), "uuid": .string(role),
          "parentUuid": user ? .null : "user", "message": ["role": .string(role), "content": content],
        ]
        lines.append(try JSONCoding.encoder.encode(row))
        lines.append(10)
      }
      try lines.write(to: dir.appendingPathComponent(id + ".jsonl"))
      let h = try await ModelHarness.start(
        extraEnvironment: [
          "FAKE_CODEX_CWD": cwd.path, "FAKE_CLAUDE_PROJECTS": projects.path,
        ], adapterFactory: PreviewAdapter.factory([.codex: PreviewAdapter.prompt]))
      do {
        let socket = h.coordinator.paths.socketPath
        let model = h.model
        model.sideTransportProvider = { try await UnixSocketTransport.connect(path: socket) }
        let second = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
          .appendingPathComponent("ClaudeAdapterTests/Fixtures/fake-claude.py").path
        _ = try #require(await model.addConnection(kind: .codex, label: "First", executablePath: fakeCodex))
        _ = try #require(await model.addConnection(kind: .claude, label: "Second", executablePath: second))
        model.importPresenter = UUID()
        try await journey(model, projects: false, expected: "external_1")
        try await journey(model, projects: true, expected: id)
        #expect(model.threads.count == 2)
      } catch {
        await h.stop()
        throw error
      }
      await h.stop()
    }

    /// Codex's preview is still being read when another session is chosen, and that one's comes all the same. The
    /// read left behind does not end by itself: it is Codex's because its limit can be set. No limit of the sheet's
    /// runs out either, so only the coordinator stopping the older read lets the other preview through.
    @Test func aSessionChosenWhileAnotherIsReadHasItsPreview() async throws {
      let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: home) }
      let projects = home.appendingPathComponent("projects")
      let cwd = home.appendingPathComponent("work")
      let dir = projects.appendingPathComponent("fixture")
      for url in [dir, cwd] {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      }
      let id = UUID().uuidString.lowercased()
      var lines = Data()
      for (role, text) in [("user", "Check layouts"), ("assistant", "The layout is ready")] {
        let user = role == "user"
        let content: JSONValue = user ? .string(text) : [["type": "text", "text": .string(text)]]
        let row: JSONValue = [
          "sessionId": .string(id), "cwd": .string(cwd.path), "type": .string(role), "uuid": .string(role),
          "parentUuid": user ? .null : "user", "message": ["role": .string(role), "content": content],
        ]
        lines.append(try JSONCoding.encoder.encode(row))
        lines.append(10)
      }
      try lines.write(to: dir.appendingPathComponent(id + ".jsonl"))
      let hold = home.appendingPathComponent("hold")
      let h = try await ModelHarness.start(
        extraEnvironment: [
          "FAKE_CODEX_CWD": cwd.path, "FAKE_CLAUDE_PROJECTS": projects.path,
          "B4APP_CODEX_PREVIEW_TIMEOUT": "600",
        ],
        adapterFactory: PreviewAdapter.factory([
          .codex: { codex, ref in
            let pair = try await codex.previewSession(ref)
            if FileManager.default.fileExists(atPath: hold.path) { try await Task.sleep(for: .seconds(600)) }
            return pair
          },
          .claude: PreviewAdapter.prompt,
        ]))
      do {
        let socket = h.coordinator.paths.socketPath
        let model = h.model
        model.sideTransportProvider = { try await UnixSocketTransport.connect(path: socket) }
        let second = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
          .appendingPathComponent("ClaudeAdapterTests/Fixtures/fake-claude.py").path
        _ = try #require(await model.addConnection(kind: .codex, label: "First", executablePath: fakeCodex))
        _ = try #require(await model.addConnection(kind: .claude, label: "Second", executablePath: second))
        model.importPresenter = UUID()
        _ = await model.run(.importSession, target: .workspace)
        let browser = try #require(model.importBrowser)
        browser.limitClock = TestClock()
        let screen = HostedScreen(ImportSheet(browser: browser), size: CGSize(width: 1040, height: 680))
        defer { screen.close() }
        func press(_ suffix: String) async throws {
          let id = "sessionImport." + suffix
          try await screen.until(id) { screen.has(id) }
          let control = try #require(screen.element(id))
          try #require(control.object.accessibilityPerformPress?() == true)
        }
        try await press("show")
        try await waitUntil("both providers", timeout: .seconds(20)) {
          browser.scans.count == 2 && !browser.scans.values.contains(.loading)
        }
        try await press("claude")
        try await waitUntil("a first preview", timeout: .seconds(20)) {
          browser.selected?.source.kind == .claude && browser.preview != nil
        }
        try Data().write(to: hold)
        try await press("codex")
        let sessions = try #require(h.coordinator.accounts.current).sessions
        let deadline = ContinuousClock.now + .seconds(20)
        while await sessions.preview == nil {
          try #require(ContinuousClock.now < deadline)
          try await Task.sleep(for: .milliseconds(10))
        }
        #expect(browser.selected?.source.kind == .codex && browser.preview == nil)
        try await press("claude")
        try await waitUntil("the other preview", timeout: .seconds(20)) {
          browser.selected?.source.kind == .claude && browser.preview != nil
        }
        #expect(browser.preview == PreviewAdapter.pair)
      } catch {
        await h.stop()
        throw error
      }
      await h.stop()
    }

    private func journey(_ model: WorkspaceModel, projects: Bool, expected: String) async throws {
      _ = await model.run(.importSession, target: .workspace)
      let browser = try #require(model.importBrowser)
      // A clock that stands still, so no limit of the sheet's runs out on a busy Mac.
      browser.limitClock = TestClock()
      let screen = HostedScreen(
        ImportSheet(browser: browser).preferredColorScheme(projects ? .dark : .light),
        size: projects ? CGSize(width: 620, height: 520) : CGSize(width: 1040, height: 680))
      defer { screen.close() }
      func press(_ suffix: String) async throws {
        let id = "sessionImport." + suffix
        try await screen.until(id) { screen.has(id) }
        let control = try #require(screen.element(id))
        try #require(control.object.accessibilityPerformPress?() == true)
      }
      let reading = projects ? "にほんご" : "にほん"
      let name = projects ? "日本語" : "日本"
      func fieldEditor(_ id: String) throws -> NSTextView {
        let field = try #require(screen.element("sessionImport." + id))
        #expect(field.role == .textField)
        // AppKit may expose the field's cell as its accessibility element.
        let control = (field.object as? NSCell)?.controlView ?? (field.object as? NSView)
        let input = try #require(control as? NSTextField)
        try #require(input.window?.makeFirstResponder(input) == true)
        let editor = try #require(input.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.setMarkedText(
          reading, selectedRange: NSRange(location: reading.utf16.count, length: 0),
          replacementRange: editor.selectedRange())
        try #require(editor.hasMarkedText())
        return editor
      }
      func commandReturn(in target: NSWindow, repeated: Bool = false) throws {
        let key = try #require(
          NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36))
        NSApp.sendEvent(key)
      }
      // Exercise the field editor boundary used by an input method when a
      // reading becomes a candidate. The candidate is still uncommitted.
      func selectCandidate(in editor: NSTextView) async throws {
        editor.setMarkedText(
          name, selectedRange: NSRange(location: 0, length: name.utf16.count),
          replacementRange: editor.markedRange())
        try commandReturn(in: #require(editor.window))
        await Task.yield()
        try #require(editor.hasMarkedText())
        #expect(editor.string == name)
        #expect(browser.intent == nil)
      }
      let before = model.threads.count
      let start = ContinuousClock.now
      try await press("show")
      try await waitUntil("first selectable result", timeout: .seconds(20)) {
        browser.selected != nil && screen.has("sessionImport.result")
      }
      print("Time to first session", start.duration(to: .now))
      try await waitUntil("both providers", timeout: .seconds(20)) {
        browser.scans.count == 2 && !browser.scans.values.contains(.loading)
      }
      try #require(browser.catalog.all.count == 2)
      #expect(!browser.projects && browser.provider == nil)
      let selection = ContinuousClock.now
      try await press(projects ? "claude" : "codex")
      if projects { try await press("projects") }
      let question = projects ? "Check layouts" : "earlier question"
      let answer = projects ? "The layout is ready" : "earlier answer"
      try await waitUntil("selection preview", timeout: .seconds(15)) {
        browser.preview == PreviewText.pair(question, answer)
      }
      print("Time to selected preview", selection.duration(to: .now))
      try await screen.until("selected message text") { screen.elements.contains { $0.label == answer } }
      #expect(browser.selected?.id.nativeID == expected)
      #expect(model.threads.count == before)
      #expect(!screen.has("sessionImport.confirm"))
      #expect(screen.label("sessionImport.search") == "Search sessions and projects")
      let result = try #require(screen.element("sessionImport.result"))
      #expect(result.value == "1 of 1")
      let search = try fieldEditor("search")
      let window = try #require(search.window)
      await Task.yield()
      #expect(browser.query.isEmpty)
      #expect(browser.selected?.id.nativeID == expected)
      search.insertText("work", replacementRange: search.markedRange())
      try await waitUntil("committed search") { browser.query == "work" }
      #expect(!search.hasMarkedText())
      #expect(browser.review == nil)
      try await press("review")
      try await press("edit")
      try await screen.until("editable name") { screen.has("sessionImport.name") }
      let original = browser.name
      let editor = try fieldEditor("name")
      await Task.yield()
      #expect(browser.name == original)
      try await selectCandidate(in: editor)
      #expect(browser.name == original)
      #expect(screen.has("sessionImport.name"))
      editor.insertText(name, replacementRange: editor.markedRange())
      #expect(!editor.hasMarkedText())
      try await waitUntil("edited title") { browser.name == name }
      try await press("finishEditing")
      try await screen.until("returned to title") { screen.has("sessionImport.edit") }
      #expect(!screen.has("sessionImport.name"))
      try await press("back")
      #expect(!browser.canConfirm)
      try await press("review")
      try await screen.until("review controls") { screen.has("sessionImport.confirm") }
      if screen.has("sessionImport.consequences") { try await press("consequences") }
      try await waitUntil(
        projects ? "project review warnings" : "recent review warnings"
      ) { browser.consequencesSeen }
      try #require(browser.canConfirm)
      let other = NSWindow()
      try commandReturn(in: other)
      try commandReturn(in: window, repeated: true)
      #expect(browser.intent == nil)
      let marked = try fieldEditor("search")
      try await selectCandidate(in: marked)
      #expect(browser.query == "work")
      #expect(browser.selected?.id.nativeID == expected)
      try #require(browser.canConfirm)
      marked.insertText("work", replacementRange: marked.markedRange())
      try #require(browser.canConfirm)
      if projects {
        // A dead key can be pending in the keyboard layout before the field
        // editor marks a range. Command-Return must not cross that boundary.
        func input(_ text: String, modifiers: NSEvent.ModifierFlags) throws {
          let key = try #require(
            NSEvent.keyEvent(
              with: .keyDown, location: .zero, modifierFlags: modifiers,
              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
              context: nil,
              characters: text, charactersIgnoringModifiers: "e", isARepeat: false, keyCode: 14))
          NSApp.sendEvent(key)
        }
        try input("", modifiers: .option)
        try commandReturn(in: window)
        try #require(browser.intent == nil)
        try input("é", modifiers: [])
        if browser.review == nil {
          browser.search("work")
          browser.beginReview()
          try await screen.until("review after composition") { screen.has("sessionImport.confirm") }
          if screen.has("sessionImport.consequences") { try await press("consequences") }
          try await waitUntil("review ready again") { browser.canConfirm }
        }
        try #require(browser.canConfirm)
        try commandReturn(in: window)
      } else {
        try await press("confirm")
      }
      try await waitUntil("confirm action") {
        browser.phase != .browsing || model.importBrowser == nil
      }
      try await waitUntil("import outcome", timeout: .seconds(45)) {
        model.importBrowser == nil || browser.phase != .submitting && browser.phase != .opening
      }
      try #require(model.importBrowser == nil)
      #expect(model.threads.count == before + 1)
      #expect(model.detail?.thread.nativeThreadId == expected)
      #expect(model.detail?.thread.title == name)
      #expect(model.detail?.turns.isEmpty == true)
      #expect(model.composerText.isEmpty)
    }
  }
#endif
