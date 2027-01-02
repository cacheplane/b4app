import Foundation
import SwiftUI
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

private func thread(
  _ id: String, _ title: String, minute: Int, connection: String = "claude", environment: String? = nil,
  archived: Bool = false, pending: Int = 0, approvals: Int = 0, status: TurnStatus = .terminal,
  outcome: TurnOutcome? = nil, read: Bool = true, model: String? = nil
) -> ConversationThread {
  let at = String(format: "2026-11-01T10:%02d:00Z", minute)
  return ConversationThread(
    id: id, connectionId: connection, nativeThreadId: "n-\(id)", title: title, archived: archived,
    createdAt: at, updatedAt: at, environmentId: environment, readTurnId: read ? "u-\(id)" : nil,
    activity: ThreadActivity(
      latestTurnId: "u-\(id)", latestTurnStatus: status, latestTurnOutcome: outcome,
      pendingRequests: pending, pendingApprovals: approvals, lastActivityAt: at),
    model: model)
}

private let claude = Connection(
  id: "claude", kind: .claude, label: "Claude Code", target: "/bin/claude",
  models: RuntimeOptions.claudeModels, status: .ready)
private let codex = Connection(
  id: "codex", kind: .codex, label: "Codex", target: "/bin/codex", status: .ready)
private let b4app = WorkEnvironment(
  id: "e1", name: "b4app", folders: [EnvironmentFolder(id: "f1", environmentId: "e1", path: "/r/b4app")])
private let hub = WorkEnvironment(
  id: "e2", name: "hub-infra", folders: [EnvironmentFolder(id: "f2", environmentId: "e2", path: "/r/hub")])

private let fixtureThreads = [
  thread("quiet", "Relay reconnect backoff", minute: 9, environment: "e1", model: "sonnet"),
  thread(
    "approve", "Release notes draft", minute: 1, connection: "codex", environment: "e1", pending: 1,
    approvals: 1),
  thread(
    "failed", "Hub migration dry run", minute: 2, connection: "codex", environment: "e2", outcome: .failed),
  thread("dup1", "Pricing page research", minute: 5, environment: "e1", status: .running),
  thread("dup2", "Pricing page research", minute: 4, connection: "codex"),
  thread("gone", "Pricing research, first pass", minute: 8, archived: true),
]

private func updated(_ thread: ConversationThread) throws -> AdapterEvent {
  AdapterEvent(
    kind: .threadUpdated, connectionId: thread.connectionId, threadId: thread.id,
    payload: ["thread": try JSONValue(encoding: thread)])
}

@MainActor
private func connected(
  threads: [ConversationThread] = fixtureThreads, transport: ScriptedTransport = ScriptedTransport(),
  claudeCommands: [RuntimeCommand]? = nil
) async throws -> (WorkspaceModel, ScriptedTransport) {
  var claude = claude
  claude.commands = claudeCommands
  transport.set(connections: [claude, codex], threads: threads, environments: [b4app, hub])
  for thread in threads {
    transport.setRead(ThreadRead.Result(thread: thread, turns: [], items: [], requests: []))
  }
  let model = WorkspaceModel(transportProvider: { transport })
  model.draftSaveDelay = .seconds(30)
  model.connect()
  try #require(await model.settledLink() == .ready)
  return (model, transport)
}

/// One turn of the run loop, for a view drawn in a test's own window.
@MainActor private func pumpRunLoop() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }

@Suite struct FuzzyMatchTests {
  private func score(_ query: String, _ title: String, also: [String] = []) -> Int? {
    FuzzyMatch.match(
      FuzzyMatch.terms(query), title: FuzzyMatch.Text(title), also: also.map(FuzzyMatch.Text.init))?.score
  }

  @Test func plainerMatchesRankHigher() throws {
    let exact = try #require(score("archive", "Archive"))
    let prefix = try #require(score("arch", "Archive"))
    let word = try #require(score("notes", "Release notes draft"))
    let inside = try #require(score("lease", "Release notes draft"))
    let scattered = try #require(score("rnd", "Release notes draft"))
    #expect(exact > prefix && prefix > word && word > inside && inside > scattered)
  }

  @Test func everyTermMustBeFoundAndCaseAndAccentsAreIgnored() {
    #expect(score("PRICING page", "Pricing page research") != nil)
    #expect(score("pricing zebra", "Pricing page research") == nil)
    #expect(score("resume", "Résumé review") != nil)
  }

  @Test func scatteredLettersMustStartAWordAndStayClose() {
    // "rnd" starts at "Release"; "eao" would start inside a word.
    #expect(score("eao", "Release notes draft") == nil)
    #expect(score("rd", "Release a very long title that ends") == nil)
    #expect(score("x", "Release") == nil)
  }

  @Test func aliasesCountWholeAndSecondaryWordsCountHalf() throws {
    let alias = try #require(score("unpin", "Pin", also: ["unpin"]))
    let secondary = try #require(score("hub", "APNs withdraw ledger", also: ["hub-infra"]))
    #expect(alias == FuzzyMatch.Score.exact)
    #expect(secondary == FuzzyMatch.Score.prefix / 2)
  }

  /// "choose folder" is the name of one command; another that starts with "Choose" and has "folder"
  /// as an alias must not rank above it. Terms found together, in order, in the title count again.
  @Test func aTitleThatHoldsTheQueryAsAPhraseBeatsAnAliasForOneOfItsWords() throws {
    let named = try #require(score("choose folder", "Choose folder\u{2026}"))
    let aliased = try #require(
      score("choose folder", "Choose where it starts\u{2026}", also: ["environment", "folder", "place"]))
    #expect(named > aliased)
    // One word alone keeps the alias's whole weight.
    let one = try #require(score("folder", "Choose folder\u{2026}"))
    let oneAliased = try #require(score("folder", "Choose where it starts\u{2026}", also: ["folder"]))
    #expect(oneAliased > one)
    // Terms out of order, or apart, are no phrase.
    #expect(score("folder choose", "Choose folder\u{2026}") == score("choose folder", "Choose a folder"))
  }

  @Test func matchedRunsFollowTheOriginalText() {
    let hit = FuzzyMatch.match(FuzzyMatch.terms("pri res"), title: FuzzyMatch.Text("Pricing page research"))
    let runs = FuzzyMatch.runs(of: "Pricing page research", matched: hit?.positions ?? [])
    #expect(runs.map(\.text) == ["Pri", "cing page ", "res", "earch"])
    #expect(runs.map(\.matched) == [true, false, true, false])
  }
}

/// D-221, D-226: every key a hint shows is an SF Symbol, the word esc or a printed character, and is
/// said in words.
struct HintKeyTests {
  @Test func aLabelsGlyphsBecomeKeysInTheOrderWritten() {
    #expect(HintKey.keys(in: "\u{21E7}\u{2318}P") == [.shift, .command, .character("P")])
    #expect(HintKey.keys(in: "\u{2318}K") == [.command, .character("K")])
    #expect(HintKey.keys(in: "\u{21E7}\u{21E5}") == [.shift, .tab])
    #expect(HintKey.keys(in: "\u{21A9}\u{238B}\u{2325}\u{2303}") == [.return, .escape, .option, .control])
    #expect(HintKey.spoken([.shift, .command, .character("p")]) == "Shift-Command-P")
    #expect(HintKey.spoken([.shift, .tab]) == "Shift-Tab")
  }

  #if os(macOS)
    @Test func everyNamedKeyHasASymbolTheSystemCanDraw() {
      let named: [HintKey] = [.command, .shift, .option, .control, .tab, .return]
      for key in named {
        let symbol = try? #require(key.symbol)
        #expect(
          symbol.flatMap { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) } != nil,
          "\(key)")
      }
      #expect(HintKey.tab.symbol == .keyTab)
      #expect(HintKey.character("K").symbol == nil)
      // Escape is the word on the key, and is still said in full.
      #expect(HintKey.escape.symbol == nil)
      #expect(HintKey.escape.legend == "esc")
      #expect(HintKey.escape.name == "Escape")
      #expect(HintKey.character("k").legend == "K")
    }
  #endif

  /// D-226: the Commands row names the slash typed in the palette, and keeps its global key.
  @MainActor @Test func commandsShowsASlashAndKeepsShiftCommandP() {
    let commands = CommandCatalog.definition(.commands)
    #expect(commands.shortcutLabel == "/")
    #expect(commands.shortcut == KeyboardShortcut("p", modifiers: [.command, .shift]))
  }

  /// Every command's key is drawn from its label, so each label must be keys the caps can draw.
  @MainActor @Test func everyCommandsShortcutIsModifiersThenOnePrintedKey() {
    for label in CommandCatalog.all.compactMap(\.shortcutLabel) {
      let keys = HintKey.keys(in: label)
      #expect(keys.dropLast().allSatisfy { $0.symbol != nil }, "\(label)")
      #expect(keys.last?.symbol == nil, "\(label)")
    }
  }
}

/// D-222: every list's highlight moves with one animation, and not at all under Reduce Motion.
struct SelectionMotionTests {
  @Test func theGlideIsOneAnimationAndReduceMotionTurnsItOff() {
    #expect(SelectionMotion.animation(reduceMotion: false) == SelectionMotion.glide)
    #expect(SelectionMotion.animation(reduceMotion: true) == nil)
  }
}

@Suite @MainActor struct CommandCatalogTests {
  @Test func identifiersShortcutsAndSlashNamesAreUnambiguous() {
    let all = CommandCatalog.all
    #expect(Set(all.map(\.id)).count == all.count)
    let shortcuts = all.compactMap(\.shortcutLabel)
    #expect(Set(shortcuts).count == shortcuts.count)
    #expect(CommandCatalog.definition(.find).shortcut == KeyboardShortcut("k"))
    #expect(
      CommandCatalog.definition(.commands).shortcut == KeyboardShortcut("p", modifiers: [.command, .shift]))
    #expect(CommandCatalog.definition(.newThread).shortcut == KeyboardShortcut("n"))
    // A slash name may repeat only across targets that are never offered together (thread and draft).
    for target in [["thread."], ["draft."]] {
      let names = all.filter { id in target.contains { id.id.rawValue.hasPrefix($0) } }.compactMap(\.slash)
      #expect(Set(names).count == names.count)
    }
  }

  @Test func aThreadsCommandsFollowItsRuntimeAndState() async throws {
    let (model, _) = try await connected()
    let claudeThread = model.commands(for: .thread("quiet"))
    #expect(claudeThread.contains(.threadModel) && claudeThread.contains(.threadPermission))
    #expect(!claudeThread.contains(.threadStop) && !claudeThread.contains(.threadAbandon))
    #expect(model.title(of: .threadOpen, target: .thread("approve")) == "Review request")
    #expect(model.title(of: .threadOpen, target: .thread("quiet")) == "Open thread")
    #expect(model.currentValue(of: .threadModel, target: .thread("quiet")) == "Sonnet")
    #expect(model.availability(of: .threadMarkUnread, target: .thread("quiet")) == .available)
    #expect(model.availability(of: .threadMarkUnread, target: .thread("approve")).reason != nil)
    #expect(model.availability(of: .threadPin, target: .thread("nope")).reason != nil)
    await model.disconnect()
  }

  /// The palette deletes nothing itself: it names the thread, and the window asks.
  @Test func deleteAsksFirst() async throws {
    let (model, transport) = try await connected()
    let target = CommandTarget.thread("quiet")
    #expect(model.commands(for: target).last == .threadDelete)
    #expect(model.title(of: .threadDelete, target: target) == "Delete\u{2026}")
    #expect(model.primaryLabel(of: .threadDelete, target: target) == "Delete")
    #expect(!model.slashCommands(for: target).contains(.threadDelete))
    guard case .completed = await model.run(.threadDelete, target: target) else {
      Issue.record("the command was refused")
      return
    }
    #expect(model.deleteRequest?.id == "quiet" && transport.calls(.threadDelete).isEmpty)
    await model.disconnect()
  }

  @Test func stopIsAvailableWhileAFinishedTurnsAgentsStillWork() async throws {
    let (model, transport) = try await connected()
    func finished(openWork: Int) -> Turn {
      Turn(
        id: "u-quiet", threadId: "quiet", operationId: "op", nativeTurnId: "nt", status: .terminal,
        submission: .acknowledged, outcome: .completed, openWork: openWork,
        createdAt: "2026-11-01T10:09:00Z", updatedAt: "2026-11-01T10:09:00Z")
    }
    let quiet = try #require(model.threads.first { $0.id == "quiet" })
    transport.setRead(
      ThreadRead.Result(thread: quiet, turns: [finished(openWork: 1)], items: [], requests: []))
    await model.openThread(id: "quiet")
    #expect(model.detail?.activeTurn == nil && model.detail?.openWork == 1)
    #expect(model.commands(for: .thread("quiet")).contains(.threadStop))
    #expect(model.availability(of: .threadStop, target: .thread("quiet")) == .available)
    await model.stop()
    #expect(transport.calls(.turnInterrupt).count == 1)
    transport.setRead(
      ThreadRead.Result(thread: quiet, turns: [finished(openWork: 0)], items: [], requests: []))
    await model.openThread(id: "quiet")
    #expect(
      model.availability(of: .threadStop, target: .thread("quiet")) == .unavailable("No turn is running."))
    await model.disconnect()
  }

  @Test func stopNamesTheRuntimeWhenItsConnectionIsGone() async throws {
    let (model, transport) = try await connected()
    var orphan = try #require(model.threads.first { $0.id == "quiet" })
    orphan.connectionId = "gone"
    let finished = Turn(
      id: "u-quiet", threadId: "quiet", operationId: "op", nativeTurnId: "nt", status: .terminal,
      submission: .acknowledged, outcome: .completed, openWork: 1,
      createdAt: "2026-11-01T10:09:00Z", updatedAt: "2026-11-01T10:09:00Z")
    transport.setRead(ThreadRead.Result(thread: orphan, turns: [finished], items: [], requests: []))
    await model.openThread(id: "quiet")
    #expect(
      model.availability(of: .threadStop, target: .thread("quiet"))
        == .unavailable("This thread's runtime is unavailable."))
    await model.disconnect()
  }

  @Test func modelChoicesAreTheComposerPickersOwn() async throws {
    let (model, _) = try await connected()
    let choices = model.choices(for: .threadModel, target: .thread("quiet"))
    let picker = PickerMenus.models(claude, chosen: "sonnet", isChosenConnection: true, forThread: true)
    #expect(choices.map(\.title) == picker.map(\.title))
    #expect(choices.first { $0.isCurrent }?.title == "Sonnet")
    #expect(model.effectNote(of: .threadModel, target: .thread("quiet")) == "Applies from the next turn")
    await model.disconnect()
  }

  @Test func aCommandIsCheckedAgainWhenItRuns() async throws {
    let (model, transport) = try await connected()
    // The account changed while the palette was open.
    #expect(
      await model.run(.threadPin, target: .thread("quiet"), generation: -1)
        == .failed("The account changed. Nothing was done."))
    // The thread went away.
    #expect(await model.run(.threadPin, target: .thread("nope")) == .failed("This thread is no longer here."))
    #expect(transport.calls(.threadUpdate).isEmpty)
    // A refusal is a failure, and what the coordinator said is kept.
    transport.script(.threadUpdate, [.failure(WorkspaceError(.internalError, "disk full"))])
    #expect(await model.run(.threadPin, target: .thread("quiet")) == .failed("disk full"))
    // An answer applies at once.
    var pinned = fixtureThreads[0]
    pinned.pinned = true
    transport.script(.threadUpdate, [.result(try JSONValue(encoding: ThreadCreate.Result(thread: pinned)))])
    #expect(await model.run(.threadPin, target: .thread("quiet")) == .completed("Pinned"))
    #expect(model.thread(id: "quiet")?.pinned == true)
    #expect(model.title(of: .threadPin, target: .thread("quiet")) == "Unpin")
    await model.disconnect()
  }
}

@Suite @MainActor struct PaletteModelTests {
  @Test func emptyFindLeadsWithWhatNeedsTheOwner() async throws {
    let (model, _) = try await connected()
    let palette = PaletteModel(workspace: model, purpose: .find)
    let sections = palette.sections
    #expect(sections.map(\.title) == ["Needs you", "Recent", "Suggested"])
    #expect(sections[0].items.map(\.title) == ["Release notes draft", "Hub migration dry run"])
    #expect(sections[0].items[0].primary == "Review request")
    #expect(sections[2].items.map(\.title) == ["New thread", "Commands"])
    // Archived threads are not suggested.
    #expect(!palette.items.contains { $0.title.hasPrefix("Pricing research") })
    await model.disconnect()
  }

  @Test func typedRelevanceBeatsAttentionAndDuplicatesAreToldApart() async throws {
    let (model, _) = try await connected()
    let palette = PaletteModel(workspace: model, purpose: .find)
    palette.setQuery("pricing")
    let threads = palette.items.filter { if case .thread = $0.kind { true } else { false } }
    // The two live duplicates first (the working one leads by attention), the archived match last.
    #expect(threads.map(\.id) == ["thread:dup1", "thread:dup2", "thread:gone"])
    #expect(threads[0].secondary == "b4app \u{00B7} Claude Code")
    #expect(threads[1].secondary == "No folder \u{00B7} Codex")
    #expect(threads[2].trailing == "Archived")
    // A title that matches outranks the thread that needs approval but only matches by environment.
    palette.setQuery("relay")
    #expect(palette.items.first?.id == "thread:quiet")
    palette.setQuery("hub")
    #expect(palette.items.first?.title == "Hub migration dry run")
    #expect(palette.items.contains { $0.kind == .command(.environmentNewThread, .environment("e2")) })
    await model.disconnect()
  }

  @Test func theSelectionIsKeptByIdentityWhileTheListChanges() async throws {
    let (model, transport) = try await connected()
    let palette = PaletteModel(workspace: model, purpose: .find)
    palette.setQuery("pricing")
    palette.move(by: 1)
    #expect(palette.selected?.id == "thread:dup2")
    // Background activity reorders the matches: the other duplicate finishes and needs a read.
    var finished = fixtureThreads[3]
    finished.activity?.latestTurnStatus = .terminal
    finished.readTurnId = nil
    transport.emit(try updated(finished))
    try await waitUntil("the update") { model.state(of: model.thread(id: "dup1")!) == .finished }
    #expect(palette.selected?.id == "thread:dup2")
    // The selected thread is deleted elsewhere: the selection falls to the first row, never to nothing.
    var deleted = fixtureThreads[4]
    deleted.userDeletedAt = "2026-11-01T11:00:00Z"
    transport.emit(try updated(deleted))
    try await waitUntil("the delete") { model.thread(id: "dup2") == nil }
    #expect(palette.selected?.id == "thread:dup1")
    await model.disconnect()
  }

  #if os(macOS)
    /// Seen on screen (2026-11-15): "choose folder" put "Choose where it starts…" first, by its alias.
    @Test func aCommandsNameTypedInFullListsItFirst() async throws {
      let (model, _) = try await connected()
      let palette = PaletteModel(workspace: model, purpose: .commands)
      palette.setQuery("choose folder")
      #expect(palette.items.first?.kind == .command(.draftChooseFolder, .draft))
      palette.setQuery("folder")
      #expect(palette.items.first?.kind == .command(.draftEnvironment, .draft))
      await model.disconnect()
    }
  #endif

  @Test func aLeadingAngleOrSlashEntersCommandsAndBackspaceLeaves() async throws {
    let (model, _) = try await connected()
    for prefix in [">", "/"] {
      let palette = PaletteModel(workspace: model, purpose: .find)
      palette.setQuery(prefix)
      #expect(palette.page == .root(.commands))
      #expect(palette.query.isEmpty)
      #expect(palette.crumbs == ["Commands"])
      #expect(palette.deleteBackward())
      #expect(palette.page == .root(.find))
    }
    // Anywhere but first, the characters are text.
    let palette = PaletteModel(workspace: model, purpose: .find)
    palette.setQuery("a/b")
    #expect(palette.page == .root(.find))
    #expect(palette.query == "a/b")
    await model.disconnect()
  }

  @Test func actionsAndArgumentsStackAndEscapeUnwindsOneLevel() async throws {
    let (model, _) = try await connected()
    model.selectedThreadId = "quiet"
    let palette = PaletteModel(workspace: model, purpose: .find)
    palette.setQuery("relay")
    palette.showActions()
    #expect(palette.page == .actions(.thread("quiet")))
    #expect(palette.crumbs == ["Relay reconnect backoff"])
    palette.setQuery("model")
    #expect(palette.selected?.title == "Choose model\u{2026}")
    #expect(palette.selected?.trailing == "Sonnet")
    #expect(palette.primaryLabel == "Choose model")
    await palette.activate()
    #expect(palette.page == .choices(.threadModel, .thread("quiet")))
    #expect(palette.crumbs == ["Relay reconnect backoff", "Model"])
    #expect(palette.context == "Applies from the next turn")
    #expect(palette.back())
    // The level below kept its own text and selection.
    #expect(palette.query == "model")
    #expect(palette.back())
    #expect(palette.query == "relay")
    #expect(!palette.back())
    await model.disconnect()
  }

  /// D-226: Return on a thread closes the palette at once; the thread's read does not hold it open.
  @Test func openingAThreadFinishesBeforeTheThreadIsRead() async throws {
    let (model, transport) = try await connected()
    let palette = PaletteModel(workspace: model, purpose: .find)
    var finished: [String] = []
    palette.onFinish = { finished.append($0) }
    palette.setQuery("relay")
    transport.script(.threadRead, [.hold])
    await palette.activate()
    #expect(finished == ["Opened Relay reconnect backoff"])
    #expect(model.selectedThreadId == "quiet")
    #expect(model.detail?.thread.id != "quiet")
    // The read was asked for behind the close, and the thread shows once it answers.
    for _ in 0..<200 where transport.heldCount(.threadRead) == 0 {
      try await Task.sleep(for: .milliseconds(5))
    }
    let read = ThreadRead.Result(thread: fixtureThreads[0], turns: [], items: [], requests: [])
    #expect(transport.release(.threadRead, with: .result(try JSONValue(encoding: read))))
    for _ in 0..<200 where model.detail?.thread.id != "quiet" { try await Task.sleep(for: .milliseconds(5)) }
    #expect(model.detail?.thread.id == "quiet")
    await model.disconnect()
  }

  @Test func aFailureKeepsThePageTheTextAndTheSelection() async throws {
    let (model, transport) = try await connected()
    let palette = PaletteModel(workspace: model, purpose: .find)
    var finished: [String] = []
    palette.onFinish = { finished.append($0) }
    palette.setQuery("relay")
    palette.showActions()
    palette.setQuery("rename")
    await palette.activate()
    #expect(palette.page == .text(.threadRename, .thread("quiet")))
    #expect(palette.query == "Relay reconnect backoff")
    palette.setQuery("Relay backoff honours Retry-After")
    transport.script(.threadUpdate, [.failure(WorkspaceError(.internalError, "not saved"))])
    await palette.activate()
    #expect(palette.feedback == .failed("not saved"))
    #expect(palette.primaryLabel == "Try again")
    #expect(palette.query == "Relay backoff honours Retry-After")
    #expect(finished.isEmpty)
    // The second try goes through: the palette finishes and the title is the new one.
    var renamed = fixtureThreads[0]
    renamed.title = "Relay backoff honours Retry-After"
    transport.script(.threadUpdate, [.result(try JSONValue(encoding: ThreadCreate.Result(thread: renamed)))])
    await palette.activate()
    #expect(finished == ["Renamed"])
    #expect(transport.calls(.threadUpdate).last?["title"]?.stringValue == "Relay backoff honours Retry-After")
    await model.disconnect()
  }

  @Test func anUnavailableRowStaysListedSaysWhyAndDoesNothing() async throws {
    let (model, transport) = try await connected()
    let palette = PaletteModel(workspace: model, purpose: .find)
    palette.setQuery("release")
    palette.showActions()
    palette.setQuery("unread")
    #expect(palette.selected?.isAvailable == false)
    #expect(palette.context == "Only a reply you have read can be marked unread.")
    #expect(!palette.primaryEnabled)
    await palette.activate()
    #expect(transport.calls(.threadMarkRead).isEmpty)
    await model.disconnect()
  }

  @Test func aDraftSurvivesThePaletteAndUseAsMessageNeverOverwritesOne() async throws {
    let (model, _) = try await connected()
    await model.openThread(id: "quiet")
    model.composerText = "line one\nline two"
    model.presentPalette(.find)
    let palette = PaletteModel(workspace: model, purpose: .find)
    palette.setQuery("why does the widget show a stale badge")
    let message = try #require(palette.items.last)
    #expect(message.kind == .command(.useAsMessage, .workspace))
    #expect(message.availability.reason == "There is already a draft here. It is never overwritten.")
    await palette.activate()
    model.dismissPalette()
    #expect(model.composerText == "line one\nline two")
    #expect(!model.showSearch)
    // With no draft, the text moves and nothing is sent.
    model.composerText = ""
    let empty = PaletteModel(workspace: model, purpose: .find)
    var spoken: [String] = []
    empty.onFinish = { spoken.append($0) }
    empty.setQuery("why does the widget show a stale badge")
    empty.select(try #require(empty.items.last).id)
    await empty.activate()
    #expect(model.composerText == "why does the widget show a stale badge")
    #expect(spoken == ["Moved to the draft. Nothing was sent."])
    await model.disconnect()
  }

  @Test func closingThePaletteAsksForTheCursorBackWhereWritingHappens() async throws {
    let (model, _) = try await connected()
    #if os(macOS)
      let newThread = model.newThreadFocusRequest
      model.presentPalette(.commands)
      model.dismissPalette()
      #expect(model.newThreadFocusRequest == newThread + 1)
      model.selectedThreadId = "quiet"
      let composer = model.composerFocusRequest
      model.presentPalette(.find)
      model.dismissPalette()
      #expect(model.composerFocusRequest == composer + 1)
    #endif
    await model.disconnect()
  }

  /// Local filtering on a large workspace. The product's budget is 50 ms; run alone, a debug build
  /// is inside it. The bound here is five times that, because beside the whole package's suites on a
  /// loaded machine the best try has measured from 55 to 142 ms, and a test that fails by load teaches
  /// nothing: this guards against a filter that has stopped using its index (seconds), not a slow one.
  @Test func filteringALargeWorkspaceIsFast() async throws {
    let words = ["relay", "pricing", "migration", "sidebar", "passkey", "widget", "ledger", "release"]
    let many = (0..<3000).map { n in
      thread(
        "t\(n)", "\(words[n % words.count].capitalized) \(words[(n / 8) % words.count]) number \(n)",
        minute: n % 60, environment: n % 2 == 0 ? "e1" : "e2")
    }
    // The threads are put straight into a model that never connects: three thousand of them through
    // a transport is most of a second of the main actor's time, which every other suite running
    // beside this one waits behind (on CI that pushed held requests past the client's timeout).
    let model = WorkspaceModel(transportProvider: { ScriptedTransport() })
    model.threads = many
    let palette = PaletteModel(workspace: model, purpose: .find)
    palette.setQuery("p")
    _ = palette.items  // builds the index once, as opening the palette does
    #expect(palette.items.count > 1)
    let clock = ContinuousClock()
    var slowest = Duration.zero
    for query in ["pr", "pri", "pric led", "migration 29", "zzz"] {
      // The best of a few tries, stopping at the first inside the budget, so the suites running
      // beside this one (the whole package, on a loaded machine) do not decide the result; and the
      // main actor is given up between tries, so they are not kept waiting either.
      var best = Duration.seconds(1)
      for _ in 0..<8 where best >= .milliseconds(50) {
        palette.setQuery("")
        palette.setQuery(query)
        best = min(best, clock.measure { _ = palette.items })
        await Task.yield()
      }
      slowest = max(slowest, best)
    }
    #expect(slowest < .milliseconds(250), "slowest keystroke took \(slowest)")
  }
}

@Suite @MainActor struct SlashControllerTests {
  @Test func onlyASlashTypedIntoAnEmptyDraftOpensCompletions() async throws {
    let (model, _) = try await connected()
    let slash = SlashController(workspace: model, target: .thread("quiet"))
    // Pasted text that starts with a slash is a message.
    slash.textChanged(from: "", to: "/usr/local/bin/codex")
    #expect(!slash.isShowing)
    slash.textChanged(from: "", to: "/model")
    #expect(!slash.isShowing)
    // A slash typed after other text is a message.
    slash.textChanged(from: "see ", to: "see /")
    #expect(!slash.isShowing)
    // Typed first into an empty draft, it lists this thread's commands.
    slash.textChanged(from: "", to: "/")
    #expect(slash.isShowing)
    #expect(
      slash.items.compactMap(\.command)
        == ["/model", "/permissions", "/pin", "/archive", "/unread", "/new", "/slow"])
    slash.textChanged(from: "/", to: "/pe")
    #expect(slash.items.compactMap(\.command) == ["/permissions"])
    #expect(slash.selected?.primary == "Choose permissions")
    // An alias reaches it too.
    slash.textChanged(from: "/pe", to: "/mode")
    #expect(slash.items.compactMap(\.command) == ["/model", "/permissions"])
    // A token nothing answers to shows nothing: Return sends it as text.
    slash.textChanged(from: "/mode", to: "/modex")
    #expect(!slash.isShowing)
    // Leaving the token closes; coming back by deleting does not reopen on a path.
    slash.textChanged(from: "/modex", to: "/mode x")
    #expect(slash.state == .closed)
    await model.disconnect()
  }

  /// D-228: the `/` list's rows carry what the palette's do, under the palette's headings.
  @Test func commandsAreListedUnderThePalettesHeadingsUntilATokenNarrowsThem() async throws {
    let (workspace, _) = try await connected()
    let slash = SlashController(workspace: workspace, target: .thread("quiet"))
    slash.textChanged(from: "", to: "/")
    #expect(slash.sections.map(\.title) == ["Relay reconnect backoff", "Workspace"])
    #expect(slash.sections.flatMap(\.items) == slash.items)
    let first = try #require(slash.items.first)
    #expect(first.command == "/model")
    #expect(first.title == "Choose model\u{2026}")
    #expect(first.symbol == CommandCatalog.definition(.threadModel).symbol)
    // A typed token is one plain list, as a typed palette query is.
    slash.textChanged(from: "/", to: "/pe")
    #expect(slash.sections.map(\.title) == [nil])
    // A command's values are listed under its name, each with the command's symbol.
    slash.textChanged(from: "/pe", to: "/mo")
    #expect(await slash.choose() == .text(""))
    #expect(slash.sections.map(\.title) == ["Choose model"])
    #expect(slash.items.allSatisfy { $0.symbol == CommandCatalog.definition(.threadModel).symbol })
    await workspace.disconnect()
  }

  @Test func pickingASettingListsItsValuesAndEscapeStepsBack() async throws {
    let (model, transport) = try await connected()
    let slash = SlashController(workspace: model, target: .thread("quiet"))
    slash.textChanged(from: "", to: "/")
    slash.textChanged(from: "/", to: "/mo")
    // The token leaves the draft; the values list in its place.
    #expect(await slash.choose() == .text(""))
    slash.textChanged(from: "/mo", to: "")
    #expect(slash.state == .choices(.threadModel))
    #expect(slash.items.map(\.title) == ["Opus", "Sonnet", "Haiku"])
    #expect(slash.items.first { $0.isCurrent }?.title == "Sonnet")
    #expect(slash.context == "Applies from the next turn")
    // Escape puts the slash back and lists the commands again; a second Escape closes.
    #expect(slash.dismiss() == "/")
    #expect(slash.state == .commands)
    #expect(slash.dismiss() == nil)
    #expect(slash.state == .closed)
    // Choosing a value is the composer picker's own call.
    slash.textChanged(from: "", to: "/")
    slash.textChanged(from: "/", to: "/model")
    _ = await slash.choose()
    slash.textChanged(from: "/model", to: "")
    var changed = fixtureThreads[0]
    changed.model = "opus"
    transport.script(.threadUpdate, [.result(try JSONValue(encoding: ThreadCreate.Result(thread: changed)))])
    _ = await slash.choose()
    #expect(transport.calls(.threadUpdate).last?["model"]?.stringValue == "opus")
    #expect(slash.state == .closed)
    #expect(model.thread(id: "quiet")?.model == "opus")
    await model.disconnect()
  }

  @Test func foldersOfOneEnvironmentWithTheSameNameDifferByTheirPath() async throws {
    let twins = WorkEnvironment(
      id: "e3", name: "twins",
      folders: [
        EnvironmentFolder(id: "f3", environmentId: "e3", path: "/r/one/app"),
        EnvironmentFolder(id: "f4", environmentId: "e3", path: "/r/two/app"),
      ])
    let transport = ScriptedTransport()
    transport.set(connections: [claude], threads: [], environments: [twins])
    let model = WorkspaceModel(transportProvider: { transport })
    model.connect()
    try #require(await model.settledLink() == .ready)
    let rows = model.choices(for: .draftEnvironment, target: .draft).filter { $0.title.hasPrefix("twins") }
    #expect(rows.count == 2)
    #expect(rows[0].title == rows[1].title)
    #expect(rows.compactMap(\.detail) == ["/r/one/app", "/r/two/app"])
    await model.disconnect()
  }

  @Test func theDraftOffersChooseFolderOnTheMac() async throws {
    let (model, _) = try await connected()
    let list = model.commands(for: .draft)
    #if os(macOS)
      let at = try #require(list.firstIndex(of: .draftEnvironment))
      #expect(list[at + 1] == .draftChooseFolder)
    #else
      #expect(!list.contains(.draftChooseFolder))
    #endif
    await model.disconnect()
    let transport = ScriptedTransport()
    let current = try await Phone.macModel(
      transport, connections: Phone.macConnections + [HistoricalActionFixture.staged(owner: nil)])
    let draft = current.newThreadDraft
    draft.selectRuntime(connectionId: "claude-1", model: "opus")
    draft.selectPermission("plan")
    draft.text = "Keep the current draft"
    let before = HistoricalActionFixture.draft(draft)
    let commands = current.commands(for: .draft)
    for id in ["b4-p1", "b4-remote", "staged-protocol"] {
      draft.selectRuntime(connectionId: id, model: nil)
      let draftRetained = HistoricalActionFixture.draft(draft) == before
      #expect(draftRetained)
      #expect(current.commands(for: .draft) == commands)
    }
    #expect(transport.recorded(.threadStart).isEmpty)
    #expect(current.pendingSends.isEmpty)
    #if os(macOS)
      let currentAt = try #require(commands.firstIndex(of: .draftEnvironment))
      #expect(commands[currentAt + 1] == .draftChooseFolder)
    #else
      #expect(!commands.contains(.draftChooseFolder))
    #endif
    await current.disconnect()
  }

  @Test func chooseFolderAsksTheNewThreadViewForThePanel() async throws {
    let (model, _) = try await connected()
    let before = model.newThreadDraft.environmentId
    #expect(model.chooseFolderRequest == 0)
    #if os(macOS)
      #expect(model.newThreadViewIsShowing)
      #expect(model.availability(of: .draftChooseFolder, target: .draft) == .available)
      let outcome = await model.run(.draftChooseFolder, target: .draft)
      #expect(outcome == .completed("Choose a folder"))
      #expect(model.chooseFolderRequest == 1)
    #else
      #expect(
        model.availability(of: .draftChooseFolder, target: .draft)
          == .unavailable("Folders are chosen on your Mac."))
      _ = await model.run(.draftChooseFolder, target: .draft)
      #expect(model.chooseFolderRequest == 0)
    #endif
    #expect(model.newThreadDraft.environmentId == before)
    #expect(model.newThreadDraft.chosenFolder == nil)
    await model.disconnect()
  }

  #if os(macOS)
    @Test func aChosenFolderIsListedWhereTheDraftStarts() async throws {
      let (model, _) = try await connected()
      let draft = model.newThreadDraft
      draft.chooseFolder("/elsewhere/tool")
      let choices = model.choices(for: .draftEnvironment, target: .draft)
      let chosen = try #require(choices.first { $0.detail == "/elsewhere/tool" })
      #expect(chosen.title == "tool")
      #expect(chosen.isCurrent)
      #expect(choices.filter(\.isCurrent).count == 1)
      #expect(choices.last?.title == "No folder")

      // Choosing it again keeps it; choosing "No folder" drops it from the list.
      #expect(
        await model.run(.draftEnvironment, target: .draft, argument: chosen.value)
          == .completed("Starts in tool"))
      #expect(draft.chosenFolder == "/elsewhere/tool")
      _ = await model.run(.draftEnvironment, target: .draft, argument: "")
      #expect(draft.chosenFolder == nil)
      #expect(
        !model.choices(for: .draftEnvironment, target: .draft).contains { $0.detail == "/elsewhere/tool" })
      await model.disconnect()
    }

    /// The request is answered by `NewThreadView`; where another screen shows, the command says so and
    /// leaves the request alone.
    private func expectChooseFolderOff(_ model: WorkspaceModel) async {
      #expect(!model.newThreadViewIsShowing)
      #expect(
        model.availability(of: .draftChooseFolder, target: .draft)
          == .unavailable("Open a new thread first."))
      let outcome = await model.run(.draftChooseFolder, target: .draft)
      guard case .failed = outcome else {
        Issue.record("expected .failed, got \(outcome)")
        return
      }
      #expect(model.chooseFolderRequest == 0)
    }

    @Test func chooseFolderNeedsTheNewThreadScreenNotAThread() async throws {
      let (model, _) = try await connected()
      model.selectedThreadId = "quiet"
      await expectChooseFolderOff(model)
      model.selectedThreadId = nil
      #expect(model.availability(of: .draftChooseFolder, target: .draft) == .available)
      await model.disconnect()
    }

    @Test func chooseFolderNeedsTheNewThreadScreenNotAThreadStillOpening() async throws {
      let (model, _) = try await connected()
      model.selectedThreadId = "not-here-yet"
      model.requestOpenThread("not-here-yet")
      #expect(model.detailPane == .opening)
      await expectChooseFolderOff(model)
      await model.disconnect()
    }

    @Test func chooseFolderNeedsTheNewThreadScreenNotAnEnvironmentForm() async throws {
      let (model, _) = try await connected()
      model.openEnvironmentForm(id: b4app.id)
      await expectChooseFolderOff(model)
      model.closeEnvironmentForm()
      #expect(model.availability(of: .draftChooseFolder, target: .draft) == .available)
      await model.disconnect()
    }

    @Test func chooseFolderNeedsAReadyConnection() async throws {
      let model = try await Phone.macModel(ScriptedTransport(), connections: [])
      await expectChooseFolderOff(model)
      await model.disconnect()
    }
  #endif

  @Test func chooseFolderIsOffOnAMacThatRelays() async throws {
    let (model, _) = try await connected()
    model.accountSource = .host
    #if os(macOS)
      #expect(
        model.availability(of: .draftChooseFolder, target: .draft)
          == .unavailable("This Mac\u{2019}s folders cannot be browsed from here."))
    #endif
    _ = await model.run(.draftChooseFolder, target: .draft)
    #expect(model.chooseFolderRequest == 0)
    await model.disconnect()
  }

  @Test func slashBrowseIsOfferedInANewThreadDraft() async throws {
    let (model, _) = try await connected()
    #if os(macOS)
      #expect(model.slashCommands(for: .draft).contains(.draftChooseFolder))
      // On a Mac that relays through the hub the row is still listed, but cannot run.
      model.accountSource = .host
      #expect(model.slashCommands(for: .draft).contains(.draftChooseFolder))
      #expect(model.availability(of: .draftChooseFolder, target: .draft) != .available)
      model.accountSource = .coordinator
    #endif
    #expect(!model.slashCommands(for: .thread("quiet")).contains(.draftChooseFolder))
    #expect(CommandCatalog.definition(.draftChooseFolder).slash == "browse")
    #expect(CommandCatalog.definition(.draftChooseFolder).argument == .none)
    await model.disconnect()
  }

  @Test func aDraftsCommandsAreItsOwn() async throws {
    let (model, _) = try await connected()
    let slash = SlashController(workspace: model, target: .draft)
    slash.textChanged(from: "", to: "/")
    #if os(macOS)
      #expect(
        slash.items.compactMap(\.command) == ["/environment", "/model", "/permissions", "/browse"])
    #else
      #expect(slash.items.compactMap(\.command) == ["/environment", "/model", "/permissions"])
    #endif
    slash.textChanged(from: "/", to: "/env")
    _ = await slash.choose()
    slash.textChanged(from: "/env", to: "")
    #expect(slash.items.map(\.title) == ["b4app", "hub-infra", "No folder"])
    slash.select("choice:")
    _ = await slash.choose()
    #expect(model.newThreadDraft.isNoFolder)
    await model.disconnect()
  }

  // MARK: "That felt slow"

  @Test func slowKeepsOneMomentAndSendsNothing() async throws {
    // One quiet thread: a card's brief, read in the background, would land in the log below.
    let (model, transport) = try await connected(threads: [fixtureThreads[0]])
    let slash = SlashController(workspace: model, target: .thread("quiet"))
    slash.textChanged(from: "", to: "/")
    slash.textChanged(from: "/", to: "/slow")
    #expect(slash.items.compactMap(\.command) == ["/slow"])
    #expect(slash.selected?.title == "That felt slow")
    let sent = transport.methods()
    #expect(await slash.choose() == .text(""))
    #expect(slash.state == .closed && slash.failure == nil)
    #expect(model.inUse.report().felt.count == 1)
    #expect(transport.methods() == sent)
    #expect(
      await model.run(.feltSlow, target: .workspace) == .completed("Kept the last minute on this device."))
    #expect(model.inUse.report().felt.count == 2)
    await model.disconnect()
  }

  /// It matters most when the link is broken.
  @Test func slowWorksWithoutACoordinator() async throws {
    let model = WorkspaceModel(transportProvider: { throw CancellationError() })
    try #require(model.link != .ready)
    guard case .completed = await model.run(.feltSlow, target: .workspace) else {
      Issue.record("the command was refused")
      return
    }
    #expect(model.inUse.report().felt.count == 1)
  }

  @Test func slowIsOfferedWhereNewIs() async throws {
    let (model, _) = try await connected()
    #expect(model.slashCommands(for: .thread("quiet")).suffix(2) == [.newThread, .feltSlow])
    #expect(!model.slashCommands(for: .draft).contains(.feltSlow))
    for target in [CommandTarget.workspace, .draft, .thread("quiet")] {
      let offered = model.slashCommands(for: target)
      #expect(Set(offered).count == offered.count, "\(target)")
    }
    #if os(macOS)
      #expect(model.commands(for: .workspace).last == .feltSlow)
    #endif
    #expect(CommandCatalog.definition(.feltSlow).shortcut == nil)
    await model.disconnect()
  }

  // MARK: Runtime commands

  private static let reported = [
    RuntimeCommand(name: "context", description: "Show what is using the context window"),
    RuntimeCommand(
      name: "compact", description: "Summarize the conversation", argumentHint: "[instructions]"),
    RuntimeCommand(
      name: "superpowers:brainstorming", description: "Work out what to build", aliases: ["brainstorming"]),
    // The app has its own /model; the runtime's never shadows it.
    RuntimeCommand(name: "model", description: "Claude Code's own model command"),
  ]

  @Test func aRuntimesCommandsFollowTheAppsOnItsOwnThreads() async throws {
    let (model, _) = try await connected(claudeCommands: Self.reported)
    let slash = SlashController(workspace: model, target: .thread("quiet"))
    slash.textChanged(from: "", to: "/")
    #expect(
      slash.items.compactMap(\.command) == [
        "/model", "/permissions", "/pin", "/archive", "/unread", "/new", "/slow", "/context", "/compact",
        "/superpowers:brainstorming",
      ])
    // A name that starts with the token, then a plugin's command by its own name or its alias.
    slash.textChanged(from: "/", to: "/co")
    #expect(slash.items.compactMap(\.command) == ["/context", "/compact"])
    #expect(slash.selected?.primary == "Run /context")
    #expect(slash.context == "Claude Code runs it as a message")
    slash.textChanged(from: "/co", to: "/brain")
    #expect(slash.items.compactMap(\.command) == ["/superpowers:brainstorming"])
    // A Codex thread lists none of Claude Code's.
    let other = SlashController(workspace: model, target: .thread("approve"))
    other.textChanged(from: "", to: "/")
    #expect(!other.items.contains { $0.isRuntime })
    await model.disconnect()
  }

  @Test func aRuntimeCommandIsSentOrCompletedNeverRunByTheApp() async throws {
    let (model, transport) = try await connected(claudeCommands: Self.reported)
    let slash = SlashController(workspace: model, target: .thread("quiet"))
    // One that takes nothing more is the message.
    slash.textChanged(from: "", to: "/")
    slash.textChanged(from: "/", to: "/cont")
    #expect(await slash.choose() == .send("/context"))
    #expect(slash.state == .closed)
    // One that takes more is completed in the draft, and the rest is typed there.
    slash.textChanged(from: "", to: "/")
    slash.textChanged(from: "/", to: "/comp")
    #expect(slash.selected?.primary == "Add to message")
    #expect(await slash.choose() == .text("/compact "))
    slash.textChanged(from: "/comp", to: "/compact ")
    #expect(!slash.isShowing)
    // Nothing reached the coordinator: the composer sends, as it sends any message.
    #expect(transport.calls(.turnSend).isEmpty)
    await model.disconnect()
  }

  @Test func thePaletteListsARuntimesCommandsAndOnlyDraftsThem() async throws {
    let (model, transport) = try await connected(claudeCommands: Self.reported)
    await model.openThread(id: "quiet")
    let palette = PaletteModel(workspace: model, purpose: .commands)
    let section = try #require(palette.sections.last)
    #expect(section.title == "Claude Code")
    #expect(section.items.map(\.title) == ["/context", "/compact", "/superpowers:brainstorming"])
    palette.setQuery("brainstorm")
    let row = try #require(palette.items.first)
    #expect(row.kind == .runtime("/superpowers:brainstorming "))
    #expect(row.primary == "Add to draft")
    palette.select(row.id)
    await palette.activate()
    #expect(model.composerText == "/superpowers:brainstorming ")
    #expect(transport.calls(.turnSend).isEmpty)
    // A draft already there is never overwritten.
    let again = PaletteModel(workspace: model, purpose: .commands)
    again.setQuery("context")
    #expect(again.items.first?.isAvailable == false)
    await model.disconnect()
  }

  #if os(macOS)
    /// A runtime's argument hint can be a line long (Claude Code's `/code-review` names six levels and
    /// three flags). The row cuts it; it never makes the list wider than the card, which showed as rows
    /// running off both edges.
    @Test func aLongArgumentHintIsCutInsideTheCard() async throws {
      let hint =
        "[low|medium|high|xhigh|max|ultra] [--fix] [--comment] [<pr#>|<branch>|<path>] [--max-findings <n>]"
      let commands = [
        RuntimeCommand(
          name: "code-review", description: String(repeating: "Review the current diff for bugs. ", count: 4),
          argumentHint: hint)
      ]
      let (model, _) = try await connected(claudeCommands: commands)
      await model.openThread(id: "quiet")
      let palette = PaletteModel(workspace: model, purpose: .commands)
      palette.setQuery("code-review")
      #expect(palette.items.first?.trailing == hint)
      let size = CGSize(width: MacPalette.width, height: 200)
      let window = SnapshotWindow(
        rootView: PaletteView(model: model, palette: palette, floating: true)
          .frame(width: size.width, height: size.height, alignment: .top)
          .environment(\.isInFloatingPanel, true),
        untitled: true, size: size)
      defer { window.close() }
      window.appearance = NSAppearance(named: .aqua)
      for _ in 0..<10 { pumpRunLoop() }
      window.host.layoutSubtreeIfNeeded()
      let rep = try #require(window.host.bitmapImageRepForCachingDisplay(in: window.host.bounds))
      window.host.cacheDisplay(in: window.host.bounds, to: rep)
      let scale = CGFloat(rep.pixelsWide) / size.width
      // The row is the band under the 36 pt field and its rule. Inside the card's 8 pt list inset and
      // the row's own padding there is nothing but the card's fill: text that reached those margins
      // would be a row wider than the card.
      func ink(x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>) -> Int {
        var count = 0
        for px in Int(x.lowerBound * scale)...Int(x.upperBound * scale) {
          for py in Int(y.lowerBound * scale)...Int(y.upperBound * scale) {
            guard let color = rep.colorAt(x: px, y: py)?.usingColorSpace(.deviceRGB) else { continue }
            if color.brightnessComponent < 0.6 { count += 1 }
          }
        }
        return count
      }
      let band: ClosedRange<CGFloat> = 50...66
      #expect(ink(x: 3...12, y: band) == 0, "the row runs off the card's leading edge")
      #expect(
        ink(x: (size.width - 12)...(size.width - 3), y: band) == 0,
        "the row runs off the card's trailing edge")
      // And the row is there: its title, in ink, where a row's title starts.
      #expect(ink(x: 40...140, y: band) > 20)
      await model.disconnect()
    }
  #endif
}
