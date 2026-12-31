#if os(macOS)
  import Foundation
  import Testing
  import WorkspaceProtocol
  @testable import WorkspaceUI

  @MainActor struct SessionBrowserTests {
    let codex = Connection(id: "a", kind: .codex, label: "Work", target: "codex", nativeScope: "local")
    let claude = Connection(id: "b", kind: .claude, label: "Home", target: "claude", nativeScope: "local")
    func item(
      _ id: String = "shared", _ path: String? = "/Work/app", _ date: String? = "2026-12-14T22:00:00Z",
      title: String? = "Review tabs"
    ) -> SessionCandidate {
      .init(
        nativeSessionId: id, workingDirectory: path, name: title, updatedAt: date, state: .candidate,
        ownerThreadId: nil)
    }

    @Test func projection() throws {
      let left = ImportRow.rows(
        [item(), item(), item("missing", nil, nil), item("x"), item("x", "/other")], source: codex)
      let right = ImportRow.rows([item("shared", "/Home/app", "2026-12-15T00:00:00+02:00")], source: claude)
      let rows = ImportCatalog(right + left)
      #expect(rows.all.map(\.id.nativeID) == ["shared", "x", "shared", "missing"])
      #expect(rows.all[1].state == .ambiguous)
      #expect(rows.folderNames[rows.all[0].folder] == "Work/app")
      #expect(rows.folderNames[rows.all[2].folder] == "Home/app")
      #expect(rows.matches("shared").count == 2)
      #expect(rows.matches("claude --resume shared").map(\.id.connectionID) == ["b"])
      #expect(rows.matches("codex resume shared --bad").isEmpty)
      // The conflicting records have no trustworthy title to index.
      #expect(rows.matches("rev tab").map(\.id.nativeID) == ["shared", "shared", "missing"])
      #expect(rows.matches("Home").count == 1)
      #expect(rows.matches("local").isEmpty)
      #expect(ImportCatalog(left + right).all.map(\.id) == rows.all.map(\.id))
    }

    @Test func fullPagesKeepBothProvidersAndDisambiguateProjectNames() {
      let candidates = (0..<100).map { i in
        item("session-\(i)", "/Work/project-\(i)/app", title: i == 99 ? "Find this session" : "Review")
      }
      let left = ImportRow.rows(candidates, source: codex)
      let right = ImportRow.rows(candidates, source: claude)
      let catalog = ImportCatalog(right + left)
      #expect(catalog.all.count == 200)
      #expect(Set(catalog.all.map(\.id)).count == 200)
      #expect(Set(catalog.folderNames.values).count == 100)
      #expect(catalog.matches("find session").map(\.id.connectionID) == ["a", "b"])
      #expect(catalog.matches("session-99").count == 2)
      #expect(catalog.matches("claude --resume session-99").map(\.id.connectionID) == ["b"])
      #expect(ImportCatalog(left + right).all.map(\.id) == catalog.all.map(\.id))
    }

    @Test func eligibilityAndTitle() {
      var connection = codex
      #expect(connection.importRemedy == nil)
      connection.ownerDeviceId = "remote"
      #expect(connection.importRemedy != nil)
      connection.ownerDeviceId = nil
      connection.nativeScope = " "
      #expect(connection.importRemedy != nil)
      let rows = ImportRow.rows(
        [item("a", "/Work/app", nil, title: "Bearer fake-credential-value")], source: codex)
      #expect(rows.first?.title == "app")
      #expect(ImportCatalog(rows).matches("credential").isEmpty)
    }

    @Test func staleOpenCannotStealSelectionAfterDraftSave() async throws {
      let main = ScriptedTransport()
      let first = ConversationThread(id: "first", connectionId: "a", nativeThreadId: "one")
      let next = ConversationThread(id: "next", connectionId: "a", nativeThreadId: "two")
      main.set(connections: [codex], threads: [first, next])
      main.setRead(.init(thread: first, turns: [], items: [], requests: []))
      let model = WorkspaceModel(transportProvider: { main })
      model.connect()
      #expect(await model.settledLink() == .ready)
      await model.openThread(id: first.id)
      model.draftSaveDelay = .seconds(60)
      model.composerText = "unsent"
      main.script(.draftSave, [.hold])
      let open = Task { await model.openThread(id: next.id) }
      try await waitUntil("saving", timeout: .seconds(15)) { main.heldCount(.draftSave) == 1 }
      model.selectedThreadId = "elsewhere"
      main.release(.draftSave, with: .result([:]))
      await open.value
      #expect(model.selectedThreadId == "elsewhere")
      await model.disconnect()
    }
  }

  private actor ImportQueue {
    var clients: [ScriptedTransport]
    init(_ clients: [ScriptedTransport]) { self.clients = clients }
    func next() throws -> ScriptedTransport {
      guard !clients.isEmpty else { throw WorkspaceError(.endpointUnavailable, "Unexpected side client") }
      return clients.removeFirst()
    }
  }

  extension SessionBrowserTests {
    func reply<T: Encodable>(_ value: T) throws -> ScriptedTransport.Reply {
      .result(try JSONValue(encoding: value))
    }
    var signedIn: AccountStatus.Result {
      .init(state: .signedIn, account: .init(id: "user", displayName: "Test", orgName: "Test", hubURL: ""))
    }

    func browser(
      _ clients: [ScriptedTransport], main: ScriptedTransport = ScriptedTransport(),
      clock: TestClock = TestClock(), prior: String? = nil
    ) async throws -> (WorkspaceModel, ImportBrowser) {
      let account = try reply(signedIn)
      let sources = [codex, claude]
      main.script(.accountStatus, [account])
      main.set(connections: sources)
      for t in clients {
        t.script(.accountStatus, [account, account, account])
        t.script(.connectionList, [try reply(ConnectionList.Result(connections: sources))])
      }
      let queue = ImportQueue(clients)
      let model = WorkspaceModel(transportProvider: { main })
      model.clock = clock
      // Isolate the explicit navigation flush from the independent typing debounce.
      model.draftSaveDelay = .seconds(600)
      model.sideTransportProvider = { try await queue.next() }
      #expect(model.availability(of: .importSession, target: .workspace) != .available)
      model.connect()
      try #require(await model.settledLink() == .ready)
      if let prior { await model.openThread(id: prior) }
      model.importPresenter = UUID()
      model.presentPalette(.commands)
      #expect(model.commands(for: .workspace).contains(.importSession))
      #expect(!model.slashCommands(for: .workspace).contains(.importSession))
      _ = await model.run(.importSession, target: .workspace)
      let sheet = try #require(model.importBrowser)
      #expect(!model.showSearch)
      #expect(model.availability(of: .importSession, target: .workspace) != .available)
      #expect(clients.allSatisfy { $0.methods().isEmpty })
      sheet.chosen = ["a"]
      return (model, sheet)
    }

    func discovery(_ source: String = "a") throws -> ScriptedTransport {
      let t = ScriptedTransport(guardedImport: 1, preview: 1)
      t.script(
        .threadDiscover,
        [
          try reply(
            ThreadDiscover.Result(
              connectionId: source, profileRevision: 0,
              items: [item(), item("second", "/Other/app", nil)],
              limited: true, skipped: 1))
        ])
      return t
    }

    @Test func interruptedRefreshRestoresTheFilteredSelectionWithoutWriting() async throws {
      let first = try discovery()
      let failed = ScriptedTransport(guardedImport: 1, preview: 1)
      failed.script(.threadDiscover, [.failure(.init(.endpointUnavailable, "transient"))])
      let retry = try discovery()
      let clients = [first, failed, retry]
      let (model, b) = try await browser(clients)
      b.setPreviews(false)
      b.show()
      try await waitUntil("initial results", timeout: .seconds(15)) { b.rows.count == 2 }
      b.filter(.codex)
      b.switchProjects(true)
      b.search("Other")
      #expect(b.selected?.id.nativeID == "second")
      b.refresh(codex)
      try await waitUntil("interrupted scan", timeout: .seconds(15)) { b.scans["a"] == .failed }
      #expect(b.selected == nil && b.rows.isEmpty)
      #expect(retry.calls(.threadDiscover).isEmpty)
      b.refresh(codex)
      try await waitUntil("recovered selection", timeout: .seconds(15)) { b.selected != nil }
      #expect(b.projects && b.provider == .codex && b.query == "Other")
      #expect(b.selected?.id.nativeID == "second")
      #expect(clients.allSatisfy { $0.calls(.threadDiscover).count == 1 && $0.calls(.threadImport).isEmpty })
      await model.disconnect()
    }

    /// The preview's two limits, its client's and its request's, run on a clock the test moves, so a busy Mac
    /// cannot end them.
    @Test func claudePreviewSurvivesSlowAccountChecks() async throws {
      let scan = ScriptedTransport(guardedImport: 1, preview: 1)
      scan.script(
        .threadDiscover,
        [
          try reply(
            ThreadDiscover.Result(
              connectionId: claude.id, profileRevision: 0, items: [item()], limited: false, skipped: 0))
        ])
      let reader = ScriptedTransport(guardedImport: 1, preview: 1)
      reader.script(.threadPreview, [.hold])
      let clock = TestClock()
      let limits = TestClock()
      let (model, b) = try await browser([scan, reader], clock: clock)
      b.limitClock = limits
      b.chosen = [claude.id]
      b.show()
      try await waitUntil("settled Claude row", timeout: .seconds(15)) {
        b.selected != nil && clock.sleepingCount > 0
      }
      clock.advance(by: .milliseconds(250))
      try await waitUntil("preview", timeout: .seconds(15)) {
        reader.heldCount(.threadPreview) == 1 && limits.sleepingCount == 2
      }
      // A limit that is over leaves the clock at once. Codex's would be, and both of Claude's still run.
      limits.advance(by: SessionPreviewBudget.clientTimeout(for: .codex))
      #expect(limits.sleepingCount == 2)
      let pair = PreviewText.pair("question", "reply")
      reader.release(.threadPreview, with: try reply(pair))
      try await waitUntil("preview result", timeout: .seconds(15)) { b.preview != nil }
      #expect(b.preview == pair)
      await model.disconnect()
    }

    private func busy(_ reason: String, times: Int) -> [ScriptedTransport.Reply] {
      Array(
        repeating: .failure(.init(.endpointUnavailable, "Busy.", details: ["reason": .string(reason)])),
        count: times)
    }

    @Test func aBusyCoordinatorIsAskedUntilItAnswers() async throws {
      let scan = ScriptedTransport(guardedImport: 1, preview: 1)
      scan.script(.threadDiscover, busy("discovery_busy", times: 3))
      scan.script(
        .threadDiscover,
        [
          try reply(
            ThreadDiscover.Result(
              connectionId: claude.id, profileRevision: 0, items: [item()], limited: false, skipped: 0))
        ])
      let reader = ScriptedTransport(guardedImport: 1, preview: 1)
      let pair = PreviewText.pair("question", "reply")
      reader.script(.threadPreview, busy("preview_busy", times: 3) + [try reply(pair)])
      let clock = TestClock()
      let (model, b) = try await browser([scan, reader], clock: clock)
      // Claude's limit leaves a busy Mac the time to ask four times.
      b.chosen = [claude.id]
      b.show()
      try await waitUntil("the list", timeout: .seconds(15)) { b.selected != nil && clock.sleepingCount > 0 }
      clock.advance(by: .milliseconds(250))
      try await waitUntil("the preview", timeout: .seconds(15)) { b.preview != nil }
      #expect(b.preview == pair)
      #expect(scan.calls(.threadDiscover).count == 4 && reader.calls(.threadPreview).count == 4)
      await model.disconnect()
    }

    /// The asking ends with the preview's own limit, or as soon as another session is chosen.
    @Test(arguments: [false, true]) func aCoordinatorThatStaysBusyIsLeft(movesOn: Bool) async throws {
      let reader = ScriptedTransport(guardedImport: 1, preview: 1)
      reader.script(.threadPreview, busy("preview_busy", times: 200))
      let next = ScriptedTransport(guardedImport: 1, preview: 1)
      let pair = PreviewText.pair("question", "reply")
      next.script(.threadPreview, [try reply(pair)])
      let clock = TestClock()
      let source = movesOn ? claude.id : codex.id
      let (model, b) = try await browser([try discovery(source), reader, next], clock: clock)
      b.chosen = [source]
      b.show()
      try await waitUntil("the list", timeout: .seconds(15)) { b.selected != nil && clock.sleepingCount > 0 }
      clock.advance(by: .milliseconds(250))
      try await waitUntil("a second asking", timeout: .seconds(15)) {
        reader.calls(.threadPreview).count > 1
      }
      #expect(b.preview == nil)
      if movesOn {
        b.select(b.rows[1].id)
        try await waitUntil("its debounce", timeout: .seconds(15)) { clock.sleepingCount > 0 }
        clock.advance(by: .milliseconds(250))
      }
      try await waitUntil("the end", timeout: .seconds(15)) { b.preview != nil }
      #expect(b.preview == (movesOn ? pair : .unavailable))
      let asked = reader.calls(.threadPreview).count
      try await Task.sleep(for: .milliseconds(700))
      #expect(reader.calls(.threadPreview).count == asked)
      await model.disconnect()
    }

    @Test func reselectingProviderRetriesUnavailablePreview() async throws {
      let first = ScriptedTransport(guardedImport: 1, preview: 1)
      first.script(.threadPreview, [.hold])
      let second = ScriptedTransport(guardedImport: 1, preview: 1)
      let pair = PreviewText.pair("question", "reply")
      second.script(.threadPreview, [try reply(pair)])
      let clock = TestClock()
      let (model, browser) = try await browser([discovery(), first, second], clock: clock)
      browser.show()
      try await waitUntil("selected row", timeout: .seconds(15)) {
        browser.selected != nil && clock.sleepingCount > 0
      }
      clock.advance(by: .milliseconds(250))
      try await waitUntil("first preview", timeout: .seconds(15)) {
        first.heldCount(.threadPreview) == 1
      }
      first.release(.threadPreview, with: .failure(.init(.endpointUnavailable, "Preview timed out.")))
      try await waitUntil("unavailable preview", timeout: .seconds(15)) {
        browser.preview == .unavailable
      }
      let selected = browser.selected?.id
      browser.filter(.codex)
      #expect(browser.selected?.id == selected)
      try await waitUntil("retry debounce", timeout: .seconds(15)) { clock.sleepingCount > 0 }
      clock.advance(by: .milliseconds(250))
      try await waitUntil("retried preview request", timeout: .seconds(15)) {
        second.calls(.threadPreview).count == 1
      }
      await model.disconnect()
    }

    @Test func submittingUnchangedSearchReviewsTheArrowSelection() async throws {
      let (model, b) = try await browser([discovery()])
      b.setPreviews(false)
      b.show()
      try await waitUntil("two rows", timeout: .seconds(15)) { b.rows.count == 2 }
      for text in ["", "tabs"] {
        b.search(text)
        let chosen = try #require(b.rows.last?.id)
        b.select(chosen)
        // AppKit writes back the field's existing value before onSubmit.
        b.search(text)
        b.beginReview()
        #expect(b.review?.row.id == chosen)
        b.back()
      }
      b.search("codex resume second")
      #expect(b.query.isEmpty)
      b.search(b.query)
      #expect(b.rows.map(\.id.nativeID) == ["second"])
      b.clearSearch()
      #expect(!b.searching && b.rows.count == 2)
      await model.disconnect()
    }

    @Test func reviewRemembersEditsAndRejectsSourceChanges() async throws {
      let scan = try discovery()
      let (model, b) = try await browser([scan])
      b.setPreviews(false)
      b.show()
      try await waitUntil("rows", timeout: .seconds(15)) { b.selected != nil }
      #expect(b.selected?.id.nativeID == "shared")
      b.beginReview()
      b.edit("  Name  ")
      #expect(b.name == "Name")
      b.select(b.rows[1].id)
      #expect(b.review == nil)
      b.select(b.rows[0].id)
      #expect(b.name == "Name")
      b.switchProjects(true)
      b.listOffset = 87
      b.search("Other")
      #expect(b.selected?.id.nativeID == "second")
      b.search("")
      #expect(b.restoreOffset == 87)
      #expect(b.selected?.id.nativeID == "shared")
      b.beginReview()
      model.environments = [.init(id: "e", folders: [.init(id: "f", environmentId: "e", path: "/Work/app")])]
      #expect(b.review == nil)
      #expect(scan.calls(.threadPreview).isEmpty)
      model.forgetWorkspace()
      #expect(model.importBrowser == nil && b.rows.isEmpty)
      await model.disconnect()
    }

    @Test func stalePreviewAndHiddenPreviewNeverPublish() async throws {
      let first = ScriptedTransport(guardedImport: 1, preview: 1)
      let second = ScriptedTransport(guardedImport: 1, preview: 1)
      for client in [first, second] { client.script(.threadPreview, [.hold]) }
      let clock = TestClock()
      let (model, b) = try await browser([try discovery(), first, second], clock: clock)
      b.show()
      try await waitUntil("debounce", timeout: .seconds(15)) { b.selected != nil && clock.sleepingCount > 0 }
      clock.advance(by: .milliseconds(250))
      try await waitUntil("preview", timeout: .seconds(15)) { first.heldCount(.threadPreview) == 1 }
      b.select(b.rows[1].id)
      b.select(b.rows[0].id)
      let excerpt = try reply(PreviewText.pair("test prompt", nil))
      first.release(.threadPreview, with: excerpt)
      try await waitUntil("second debounce", timeout: .seconds(15)) { clock.sleepingCount > 0 }
      clock.advance(by: .milliseconds(250))
      try await waitUntil("replacement", timeout: .seconds(15)) { second.heldCount(.threadPreview) == 1 }
      #expect(b.preview == nil)
      b.setPreviews(false)
      second.release(.threadPreview, with: excerpt)
      await model.disconnect()
      #expect(b.preview == nil)
      #expect(b.rows.isEmpty)
    }

    @Test(arguments: [false, true]) func changedDirectoryPreventsReplay(conflicting: Bool) async throws {
      let send = ScriptedTransport(guardedImport: 1)
      let check = ScriptedTransport(guardedImport: 1)
      var items = [item("shared", "/Different")]
      if conflicting { items.append(item()) }
      check.script(
        .threadDiscover,
        [
          try reply(
            ThreadDiscover.Result(
              connectionId: "a", profileRevision: 0, items: items, limited: false, skipped: 0))
        ])
      check.script(.threadList, [try reply(ThreadList.Result(threads: []))])
      send.script(.threadImport, [.failure(.init(.endpointUnavailable, "lost response"))])
      let (model, b) = try await browser([try discovery(), send, check])
      b.setPreviews(false)
      b.show()
      try await waitUntil("rows", timeout: .seconds(15)) { b.selected != nil }
      b.beginReview()
      b.consequencesSeen = true
      b.confirm()
      try await waitUntil("unknown", timeout: .seconds(15)) { b.phase == .unknown }
      b.checkStatus()
      try await waitUntil("checked", timeout: .seconds(15)) { b.phase != .checking }
      #expect(b.phase == .ended || b.phase == .unknown)
      b.replay()
      #expect(b.phase != .submitting)
      await model.disconnect()
    }

    @Test(arguments: ["wrongFolder", "missingFolder", "deleted", "emptyID"])
    func inconsistentOwnerRequiresCheckingStatus(_ problem: String) async throws {
      let send = ScriptedTransport(guardedImport: 1)
      var owner = ConversationThread(
        id: problem == "emptyID" ? "" : "returned", connectionId: "a", nativeThreadId: "shared",
        nativeScope: "local", context: "/Work/app")
      if problem == "wrongFolder" { owner.context = "/somewhere/else" }
      if problem == "missingFolder" { owner.context = nil }
      if problem == "deleted" { owner.userDeletedAt = Timestamp.now() }
      send.script(.threadImport, [try reply(ThreadImport.Result(thread: owner))])
      let (model, b) = try await browser([try discovery(), send])
      b.setPreviews(false)
      b.show()
      try await waitUntil("rows", timeout: .seconds(15)) { b.selected != nil }
      b.beginReview()
      b.consequencesSeen = true
      b.confirm()
      let operation = try #require(b.intent?.operation)
      try await waitUntil("response", timeout: .seconds(15)) { b.phase != .submitting }
      #expect(b.phase == .unknown)
      #expect(b.intent?.operation == operation)
      #expect(b.ownerID == nil && model.selectedThreadId == nil)
      #expect(send.calls(.threadImport).count == 1)
      await model.disconnect()
    }

    @Test func malformedSuccessRequiresAnOwnershipCheck() async throws {
      let send = ScriptedTransport(guardedImport: 1)
      send.script(.threadImport, [.result(["thread": "unreadable"])])
      let owner = ConversationThread(
        id: "found", connectionId: "a", nativeThreadId: "shared", nativeScope: "local")
      let check = ScriptedTransport(guardedImport: 1)
      check.script(.threadList, [try reply(ThreadList.Result(threads: [owner]))])
      check.script(.threadDiscover, [.failure(.init(.endpointUnavailable, "offline"))])
      let (model, b) = try await browser([try discovery(), send, check])
      b.setPreviews(false)
      b.show()
      try await waitUntil("rows", timeout: .seconds(15)) { b.selected != nil }
      b.beginReview()
      b.consequencesSeen = true
      b.confirm()
      let operation = try #require(b.intent?.operation)
      try await waitUntil("response", timeout: .seconds(15)) { b.phase != .submitting }
      #expect(b.phase == .unknown)
      #expect(b.intent?.operation == operation)
      #expect(send.calls(.threadImport).count == 1)
      b.checkStatus()
      try await waitUntil("owner", timeout: .seconds(15)) { b.phase != .checking }
      #expect(b.phase == .committed && b.ownerID == owner.id)
      #expect(check.calls(.threadDiscover).isEmpty)
      await model.disconnect()
    }
    @Test func timeoutNeedsExplicitIdenticalReplay() async throws {
      let send = ScriptedTransport(guardedImport: 1)
      let check = ScriptedTransport(guardedImport: 1)
      let replay = ScriptedTransport(guardedImport: 1)
      check.script(
        .threadDiscover,
        [
          try reply(
            ThreadDiscover.Result(connectionId: "a", profileRevision: 0, items: [], limited: true, skipped: 0)
          )
        ])
      check.script(.threadList, [try reply(ThreadList.Result(threads: []))])
      send.script(.threadImport, [.hold])
      replay.script(
        .threadImport,
        [.failure(.init(.protocolInvalid, "private", details: ["reason": "previously_deleted"]))])
      let (model, b) = try await browser([try discovery(), send, check, replay])
      b.setPreviews(false)
      b.show()
      try await waitUntil("rows", timeout: .seconds(15)) { b.selected != nil }
      b.beginReview()
      b.edit(" Reviewed ")
      b.consequencesSeen = true
      b.confirm()
      b.confirm()
      try await waitUntil("pending", timeout: .seconds(15)) { send.heldCount(.threadImport) == 1 }
      send.release(.threadImport, with: .failure(.init(.endpointUnavailable, "private")))
      try await waitUntil("unknown", timeout: .seconds(15)) { b.phase == .unknown }
      #expect(check.methods().isEmpty)
      b.checkStatus()
      try await waitUntil("inconclusive", timeout: .seconds(15)) { b.phase == .inconclusive }
      #expect(replay.methods().isEmpty)
      b.replay()
      try await waitUntil("replay", timeout: .seconds(15)) { !replay.calls(.threadImport).isEmpty }
      let original = try #require(send.recorded(.threadImport).first)
      #expect(original.params["title"]?.stringValue == "Reviewed")
      #expect(original.params["expectedAccountId"]?.stringValue == "user")
      #expect(original.params["expectedNativeScope"]?.stringValue == "local")
      #expect(original.operationId != nil)
      #expect(replay.recorded(.threadImport).first?.operationId == original.operationId)
      #expect(replay.calls(.threadImport) == [original.params])
      #expect(model.selectedThreadId == nil)
      await model.disconnect()
    }
  }

  extension SessionBrowserTests {
    @Test func confirmBusyThenContinueWithoutSending() async throws {
      let main = ScriptedTransport()
      let original = ConversationThread(id: "prior", connectionId: "a", nativeThreadId: "prior")
      main.set(threads: [original])
      main.setRead(.init(thread: original, turns: [], items: [], requests: []))
      let adopted = ConversationThread(
        id: "adopted", connectionId: "a", nativeThreadId: "shared", nativeScope: "local", context: "/Work/app"
      )
      let busy = ScriptedTransport(guardedImport: 1)
      busy.script(.threadImport, [.failure(SessionPreviewBudget.busy)])
      let confirmation = ScriptedTransport(guardedImport: 1)
      confirmation.script(.threadImport, [.hold])
      let (model, b) = try await browser([try discovery(), busy, confirmation], main: main)
      model.newThreadDraft.text = "my unsent text"
      b.setPreviews(false)
      b.show()
      try await waitUntil("rows", timeout: .seconds(15)) { b.selected != nil }
      b.beginReview()
      b.edit("Reviewed")
      b.confirm()
      #expect(b.phase == .browsing)
      b.consequencesSeen = true
      b.confirm()
      try await waitUntil("busy", timeout: .seconds(15)) { b.busy }
      #expect(b.name == "Reviewed")
      b.confirm()
      try await waitUntil("confirmation", timeout: .seconds(15)) {
        confirmation.heldCount(.threadImport) == 1
      }
      var fresh = adopted
      fresh.title = "Renamed by another device"
      model.store(fresh)
      main.setRead(.init(thread: fresh, turns: [], items: [], requests: []))
      confirmation.release(.threadImport, with: try reply(ThreadImport.Result(thread: adopted)))
      try await waitUntil("open thread", timeout: .seconds(15)) { model.importBrowser == nil }
      #expect(model.detail?.thread.title == fresh.title)
      #expect(model.threads.filter { $0.id == adopted.id }.count == 1)
      #expect(model.selectedThreadId == adopted.id)
      #expect(model.newThreadDraft.text == "my unsent text")
      #expect(main.calls(.turnSend).isEmpty)
      #expect(main.calls(.threadRead).count == 1)
      #expect(
        confirmation.recorded(.threadImport).first?.operationId
          != busy.recorded(.threadImport).first?.operationId)
      await model.disconnect()
    }

    @Test func delayedSourceDoesNotMoveReview() async throws {
      let peers = [ScriptedTransport(guardedImport: 1), ScriptedTransport(guardedImport: 1)]
      for peer in peers { peer.script(.threadDiscover, [.hold]) }
      let (model, sheet) = try await browser(peers)
      sheet.chosen = ["a", "b"]
      sheet.setPreviews(false)
      sheet.show()
      try await waitUntil("concurrent scans", timeout: .seconds(15)) {
        peers.allSatisfy { $0.heldCount(.threadDiscover) == 1 }
      }
      let a = try #require(
        peers.first { $0.calls(.threadDiscover).first?["connectionId"]?.stringValue == "a" })
      let b = try #require(peers.first { $0 !== a })
      let first = ThreadDiscover.Result(
        connectionId: "a", profileRevision: 0, items: [item(), item("second", "/Other/app", nil)],
        limited: true, skipped: 1)
      a.release(.threadDiscover, with: try reply(first))
      try await waitUntil("first response", timeout: .seconds(15)) { sheet.rows.count == 2 }
      sheet.select(sheet.rows[1].id)
      sheet.beginReview()
      let reviewed = sheet.review
      sheet.edit("Remember this")
      let second = ThreadDiscover.Result(
        connectionId: "b", profileRevision: 0, items: [item("shared", "/Other/app", "2026-12-15T12:00:00Z")],
        limited: false, skipped: 0)
      b.release(.threadDiscover, with: try reply(second))
      try await waitUntil("later response", timeout: .seconds(15)) { sheet.rows.count == 3 }
      #expect(sheet.review == reviewed)
      #expect(sheet.name == "Remember this")
      sheet.filter(.claude)
      #expect(sheet.review == nil)
      sheet.filter(nil)
      #expect(sheet.review == nil)
      #expect(sheet.rows.count == 3)
      await model.disconnect()
    }

    @Test func refreshRestoresSelectionButNotReview() async throws {
      let first = try discovery()
      let second = try discovery()
      let (model, b) = try await browser([first, second])
      b.setPreviews(false)
      b.show()
      try await waitUntil("rows", timeout: .seconds(15)) { b.rows.count == 2 }
      let selected = b.rows[1]
      b.select(selected.id)
      b.beginReview()
      b.edit("Keep")
      b.refresh(codex)
      #expect(b.review == nil && b.rows.isEmpty)
      try await waitUntil("replacement", timeout: .seconds(15)) { b.rows.count == 2 }
      #expect(b.selection == selected.id)
      #expect(b.review == nil)
      #expect(b.name == "Keep")
      await model.disconnect()
    }

    @Test func actualClientMustSupportGuards() async throws {
      let old = ScriptedTransport()
      let (model, b) = try await browser([try discovery(), old])
      b.setPreviews(false)
      b.show()
      try await waitUntil("selected", timeout: .seconds(15)) { b.selected != nil }
      b.beginReview()
      b.consequencesSeen = true
      b.confirm()
      try await waitUntil("old coordinator", timeout: .seconds(15)) { b.guarded["a"] == false }
      #expect(old.calls(.threadImport).isEmpty)
      #expect(b.review == nil)
      await model.disconnect()
    }
  }

  extension SessionBrowserTests {
    @Test func onlyOneDraftSaveAcrossDetailRetry() async throws {
      let main = ScriptedTransport()
      let original = ConversationThread(id: "original", connectionId: "a", nativeThreadId: "one")
      let adopted = ConversationThread(
        id: "next", connectionId: "a", nativeThreadId: "shared", nativeScope: "local", context: "/Work/app")
      main.set(threads: [original])
      main.setRead(.init(thread: original, turns: [], items: [], requests: []))
      main.script(
        .draftSave, [try reply(DraftSave.Result(draft: Draft(threadId: original.id, text: "unsent")))])
      let submit = ScriptedTransport(guardedImport: 1)
      submit.script(.threadImport, [try reply(ThreadImport.Result(thread: adopted))])
      let retry = ScriptedTransport(guardedImport: 1)
      retry.script(.threadList, [try reply(ThreadList.Result(threads: [adopted]))])
      let (model, b) = try await browser([try discovery(), submit, retry], main: main, prior: original.id)
      model.composerText = "unsent"
      b.setPreviews(false)
      b.show()
      try await waitUntil("rows", timeout: .seconds(15)) { b.selected != nil }
      b.beginReview()
      b.consequencesSeen = true
      b.confirm()
      try await waitUntil("read failure", timeout: .seconds(15)) { b.phase == .committed && b.message != nil }
      #expect(main.calls(.draftSave).count == 1)
      #expect(model.composerText == "unsent")
      main.setRead(.init(thread: adopted, turns: [], items: [], requests: []))
      b.openOwner()
      try await waitUntil("recovered", timeout: .seconds(15)) {
        model.importBrowser == nil || b.phase == .committed
      }
      #expect(model.detail?.thread.id == adopted.id)
      #expect(model.importBrowser == nil)
      #expect(main.calls(.draftSave).count == 1)
      #expect(main.calls(.draftSave).first?["text"]?.stringValue == "unsent")
      #expect(submit.calls(.threadImport).count == 1 && retry.calls(.threadImport).isEmpty)
      await model.disconnect()
    }

    @Test func accountEndsDuringSave() async throws {
      let main = ScriptedTransport()
      let original = ConversationThread(id: "original", connectionId: "a", nativeThreadId: "one")
      let adopted = ConversationThread(
        id: "next", connectionId: "a", nativeThreadId: "shared", nativeScope: "local", context: "/Work/app")
      main.set(threads: [original])
      main.setRead(.init(thread: original, turns: [], items: [], requests: []))
      main.script(.draftSave, [.hold])
      let submit = ScriptedTransport(guardedImport: 1)
      submit.script(.threadImport, [try reply(ThreadImport.Result(thread: adopted))])
      let (model, b) = try await browser([try discovery(), submit], main: main, prior: original.id)
      model.composerText = "unsent"
      b.setPreviews(false)
      b.show()
      try await waitUntil("rows", timeout: .seconds(15)) { b.selected != nil }
      b.beginReview()
      b.consequencesSeen = true
      b.confirm()
      try await waitUntil("saving", timeout: .seconds(15)) { main.heldCount(.draftSave) == 1 }
      let task = b.action
      model.applyAccountStatus(.init(state: .signedOut))
      main.release(
        .draftSave, with: try reply(DraftSave.Result(draft: Draft(threadId: original.id, text: "unsent"))))
      await task?.value
      #expect(model.importBrowser == nil && model.selectedThreadId == nil)
      #expect(main.calls(.threadRead).count == 1)
      #expect(b.intent == nil && b.preview == nil)
      await model.disconnect()
    }

    @Test func detailForAnArchivedOwnerNeverImportsOrUnarchives() async throws {
      let owner = ConversationThread(
        id: "archived", connectionId: "a", nativeThreadId: "existing", nativeScope: "local", archived: true)
      let main = ScriptedTransport()
      main.setRead(.init(thread: owner, turns: [], items: [], requests: []))
      let scan = ScriptedTransport(guardedImport: 1)
      let item = SessionCandidate(
        nativeSessionId: "existing", workingDirectory: nil, name: "Prior", updatedAt: nil,
        state: .archivedOwner, ownerThreadId: owner.id)
      scan.script(
        .threadDiscover,
        [
          try reply(
            ThreadDiscover.Result(
              connectionId: "a", profileRevision: 0, items: [item], limited: false, skipped: 0))
        ])
      let ownerRead = ScriptedTransport()
      ownerRead.script(.threadList, [try reply(ThreadList.Result(threads: [owner]))])
      let (model, b) = try await browser([scan, ownerRead], main: main)
      b.show()
      try await waitUntil("row", timeout: .seconds(15)) { b.selected != nil }
      b.beginReview()
      #expect(b.review == nil)
      b.openOwner()
      try await waitUntil("opened", timeout: .seconds(15)) { model.importBrowser == nil }
      #expect(model.detail?.thread.archived == true)
      #expect(main.calls(.threadUpdate).isEmpty && main.calls(.threadImport).isEmpty)
      #expect(ownerRead.calls(.threadImport).isEmpty)
      #expect(model.composerFocusRequest == 0)
      await model.disconnect()
    }
    @Test func ownershipWhileAnotherRowIsSelected() async throws {
      let (model, b) = try await browser([try discovery()])
      b.setPreviews(false)
      b.show()
      try await waitUntil("two candidates", timeout: .seconds(15)) { b.rows.count == 2 }
      let second = b.rows[1]
      model.store(
        ConversationThread(
          id: "owned", connectionId: "a", nativeThreadId: second.id.nativeID, nativeScope: "local",
          archived: true))
      b.select(second.id)
      #expect(b.selected?.state == .archivedOwner)
      b.beginReview()
      #expect(b.review == nil)
      model.forget(threadId: "owned")
      #expect(b.selected?.state == .deletedOwner)
      #expect(b.selected?.owner == nil)
      b.select(b.rows[0].id)
      b.beginReview()
      b.consequencesSeen = true
      #expect(b.canConfirm)
      model.store(
        ConversationThread(id: "other", connectionId: "a", nativeThreadId: "shared", nativeScope: "local"))
      #expect(!b.canConfirm && b.review == nil)
      #expect(b.selected?.state == .owned)
      await model.disconnect()
    }

    @Test func approvalTracksViewportAndFreshReview() async throws {
      let (model, b) = try await browser([try discovery()])
      b.setPreviews(false)
      b.show()
      try await waitUntil("rows", timeout: .seconds(15)) { b.selected != nil }
      b.beginReview()
      let first = try #require(b.review?.id)
      b.viewportChanged(reviewID: first, size: .init(width: 420, height: 350), endVisible: true)
      #expect(b.canConfirm)
      b.viewportChanged(reviewID: first, size: .init(width: 420, height: 350), endVisible: false)
      #expect(b.canConfirm)
      b.viewportChanged(reviewID: first, size: .init(width: 290, height: 350), endVisible: false)
      #expect(!b.canConfirm)
      b.back()
      b.beginReview()
      b.viewportChanged(reviewID: first, size: .init(width: 420, height: 350), endVisible: true)
      #expect(!b.canConfirm)
      await model.disconnect()
    }

    @Test func uniqueProfileNamesAndWindowLifetime() async throws {
      var other = codex
      other.id = "z"
      var first = codex
      first.label = "Bearer fake-secret"
      other.label = "Bearer fake-another"
      let labels = ImportCatalog.labels([other, first, claude])
      #expect(labels["a"] == "Local connection 1")
      #expect(labels["z"] == "Local connection 2")
      #expect(labels["b"] == "Home")
      #expect(ImportCatalog.labels([first, other, claude]) == labels)
      let (model, b) = try await browser([])
      let window = try #require(model.importPresenter)
      model.unregisterImportPresenter(UUID())
      #expect(model.importBrowser === b)
      model.unregisterImportPresenter(window)
      #expect(model.importBrowser == nil && model.importPresenter == nil)
      #expect(model.availability(of: .importSession, target: .workspace) != .available)
      await model.disconnect()
    }

    @Test func unrelatedSourceChangesWhileBusy() async throws {
      let main = ScriptedTransport()
      let submit = ScriptedTransport(guardedImport: 1)
      submit.script(.threadImport, [.hold])
      let second = ScriptedTransport(guardedImport: 1)
      second.script(
        .threadDiscover,
        [
          try reply(
            ThreadDiscover.Result(
              connectionId: "b", profileRevision: 0, items: [item("other")], limited: false, skipped: 0))
        ])
      let (model, b) = try await browser([try discovery(), second, submit], main: main)
      b.chosen = ["a", "b"]
      b.setPreviews(false)
      b.show()
      try await waitUntil("both sources", timeout: .seconds(15)) { b.rows.count == 3 }
      b.select(try #require(b.rows.first { $0.source.id == "a" }).id)
      b.beginReview()
      b.consequencesSeen = true
      b.confirm()
      try await waitUntil("pending", timeout: .seconds(15)) { submit.heldCount(.threadImport) == 1 }
      main.set(connections: [codex])
      try await model.refreshSnapshot()
      #expect(b.rows.allSatisfy { $0.source.id == "a" })
      submit.release(.threadImport, with: .failure(SessionPreviewBudget.busy))
      try await waitUntil("busy", timeout: .seconds(15)) { b.busy }
      #expect(b.rows.count == 2)
      await model.disconnect()
    }
    @Test(arguments: [false, true]) func changedScopeForgetsPendingOrUnknownIntent(unknown: Bool) async throws
    {
      let main = ScriptedTransport()
      let submit = ScriptedTransport(guardedImport: 1)
      submit.script(.threadImport, [.hold])
      let (model, b) = try await browser([try discovery(), submit], main: main)
      b.setPreviews(false)
      b.show()
      try await waitUntil("session", timeout: .seconds(15)) { b.selected != nil }
      b.beginReview()
      b.consequencesSeen = true
      b.confirm()
      try await waitUntil("submission", timeout: .seconds(15)) { submit.heldCount(.threadImport) == 1 }
      if unknown {
        submit.release(.threadImport, with: .failure(.init(.endpointUnavailable, "private")))
        try await waitUntil("unknown", timeout: .seconds(15)) { b.phase == .unknown }
      }
      var changed = codex
      changed.nativeScope = "replacement"
      main.set(connections: [changed])
      try await model.refreshSnapshot()
      if !unknown { submit.release(.threadImport, with: .failure(SessionPreviewBudget.busy)) }
      #expect(b.phase == .ended)
      #expect(b.rows.isEmpty && b.review == nil && b.intent == nil && b.preview == nil)
      await model.disconnect()
    }
    @Test func rejectionSurvivesRefresh() async throws {
      let submit = ScriptedTransport(guardedImport: 1)
      submit.script(
        .threadImport,
        [.failure(.init(.protocolInvalid, "private", details: ["reason": "incomplete_history"]))])
      let (model, b) = try await browser([try discovery(), submit, try discovery()])
      b.setPreviews(false)
      b.show()
      try await waitUntil("session", timeout: .seconds(15)) { b.selected != nil }
      b.beginReview()
      b.consequencesSeen = true
      b.confirm()
      try await waitUntil("refreshed", timeout: .seconds(15)) { b.generations["a"] == 2 && b.selected != nil }
      #expect(b.message?.contains("full history") == true)
      #expect(b.review == nil)
      await model.disconnect()
    }
  }
#endif
