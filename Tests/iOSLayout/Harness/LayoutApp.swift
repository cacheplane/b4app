import SwiftUI
import WorkspaceClient
import WorkspaceMirror
import WorkspaceProtocol
import WorkspaceSecrets
import WorkspaceSync
import WorkspaceUI
import notify

// This target is a fixture app only. It renders the shipped shell and banner over an in-memory
// mirror, with a fake relay; it never opens the owner's mirror, Keychain, hub, or installed app.
extension MirrorAccount: @retroactive AccountHost {}

/// The banner's status, observed as the app observes `MirrorHost.syncStatus`, so a fixture change
/// reaches the banner by the shipped path rather than through an `App`-level `@State`.
@MainActor @Observable final class FixtureSync {
  var status: MirrorSyncStatus
  init(_ status: MirrorSyncStatus) { self.status = status }
}

/// A clock whose `now` stands still while its sleeps take real time. The model's 15 s wait for a
/// notified thread then never expires by itself, so a test of Back during that wait does not race a
/// stalled runner.
struct HeldClock: Clock {
  let now = ContinuousClock.now
  var minimumResolution: Duration { ContinuousClock().minimumResolution }
  func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
    try await ContinuousClock().sleep(for: now.duration(to: deadline), tolerance: tolerance)
  }
}

@main
struct LayoutApp: App {
  @State private var model: WorkspaceModel
  @State private var sync: FixtureSync
  @State private var connect = ConnectMac(siteDomain: "example.invalid", hasCamera: true, copy: { _ in })
  private let account: MirrorAccount
  private let accountAPI: FakeHubAPI
  private let store: MirrorStore
  private let tabSync: (@Sendable (Int) -> Void)?
  private let raiseApproval: (_ long: Bool) -> Void
  /// What thread-1 asks next, once `replace-ask` says.
  private let nextAsk: StoredChange
  private let askOverQuestion: StoredChange
  private let mac: FakeMac
  private let buttons: CardButtonProbe
  private let motion: CardMotionProbe
  private let briefs: BriefReads
  @State private var gate: FixtureGate
  /// The shell is 240 pt wide, the narrowest an iPad's list is, once a test asks for it.
  @State private var narrow = false
  /// The shell takes its width for a regular one, as in a wide iPad window: the list is a sidebar over the
  /// thread, which its button hides.
  @State private var regularWidth = false
  /// The shell is this wide and centred, to stand in for a narrower phone.
  private let shellWidth = ProcessInfo.processInfo.environment["LAYOUT_WIDTH"].flatMap(Double.init).map {
    CGFloat($0)
  }
  /// The shell starts this much lower, to stand in for a phone that much shorter.
  @State private var shellShorter =
    ProcessInfo.processInfo.environment["LAYOUT_SHORTER"].flatMap(Double.init) ?? 0
  @State private var switcher = false
  /// Reduce Motion as the views read it.
  @State private var reduceMotion = ProcessInfo.processInfo.environment["LAYOUT_REDUCE_MOTION"] == "1"
  private let relay: MirrorRelay
  private let connection: FakeHubLinkConnection
  private let completeNotificationSync: () -> Void
  @State private var notificationSynced = false
  @State private var taskNotificationOpened = false
  /// Whether `openTabs` has opened the Background screens' tabs; the tests wait for its mark.
  @State private var tabsOpened = false
  /// The message field's VoiceOver actions, as they were when a test last asked (`FieldActions.read`).
  @State private var fieldActions = ""
  private let screen = ProcessInfo.processInfo.environment["LAYOUT_SCREEN"] ?? "list"
  private let notice = ProcessInfo.processInfo.environment["LAYOUT_NOTICE"] ?? "sync"

  init() {
    buttons = CardButtonProbe()
    motion = CardMotionProbe(buttons: buttons)
    let screen = ProcessInfo.processInfo.environment["LAYOUT_SCREEN"] ?? "list"
    let notice = ProcessInfo.processInfo.environment["LAYOUT_NOTICE"] ?? "sync"
    if screen == "states" && Self.trackCards { FirstRows.watch() }
    if screen == "choices-fit" {
      // A symbol this iOS does not have draws nothing, and says nothing; the app's own check
      // (`AppDelegate`) does not run here. On this screen only: looked up at every launch, the symbols
      // would be ready before a tab's first long press, and hide the stall D-324 traces there.
      for glyph in Glyph.allCases {
        precondition(UIImage(systemName: glyph.symbol) != nil, "missing symbol \(glyph.symbol)")
      }
    }
    let store = try! MirrorStore.inMemory()
    if !screen.hasPrefix("sign-in") {
      try! store.saveLink(
        MirrorLink(
          hubURL: "https://example.invalid", deviceId: "phone-1", deviceName: "Fixture iPhone",
          tokenRef: "secret:layout-fixture", orgSlug: "layout", username: "fixture",
          userId: "fixture-user", displayName: "Layout Fixture", orgName: "Fixture Workspace",
          needsOnboarding: screen == "onboarding"))
    }
    let url = Bundle.main.url(forResource: "changes", withExtension: "json")!
    var json = try! String(contentsOf: url, encoding: .utf8)
    if screen.hasPrefix("background") {
      json = json.replacingOccurrences(of: "\"thread-1\"", with: "\"\(Self.backgroundThread)\"")
    }
    let changes = try! JSONCoding.decoder.decode([SyncChange].self, from: Data(json.utf8))
    let count =
      screen == "no-ready-detail" || screen.hasPrefix("notification")
      ? 0
      : screen == "empty" || screen == "connect-mac" || screen == "states" ? 1 : screen == "tab-alert" ? 9 : 2
    let rows =
      changes
      .enumerated().map { index, change in
        StoredChange(
          hubSeq: index + 1, deviceId: "mac-1", deviceSeq: change.deviceSeq, wall: change.wall,
          table: change.table, rowId: change.rowId, op: change.op, column: change.column,
          value: change.table == "connections" ? Self.withCommands(change.value) : change.value)
      }
    if screen == "model-picker" || screen == "choices-fit" {
      var first = rows[0]
      var fields = first.value!.objectValue!
      fields["models"] = try! JSONValue(encoding: [
        RuntimeModel(id: "gpt-6.3-astra", label: "GPT-6.3-Astra"),
        RuntimeModel(id: "gpt-6.2-sol", label: "GPT-6.2-Sol"),
      ])
      first.value = .object(fields)
      fields["id"] = "conn-2"
      fields["kind"] = "claude"
      fields["label"] = "Claude Code"
      fields["target"] = "/usr/local/bin/claude"
      fields["models"] = try! JSONValue(encoding: RuntimeOptions.claudeModels + [RuntimeOptions.fable])
      let second = StoredChange(
        hubSeq: 2, deviceId: "mac-1", deviceSeq: 2, wall: changes[1].wall, table: "connections",
        rowId: "conn-2", op: "insert", column: nil, value: .object(fields))
      _ = try! store.apply([first, second])
    } else if screen == "protocol-tabs" {
      var profile = rows[0]
      var fields = profile.value!.objectValue!
      fields["kind"] = "agentProtocol"
      fields["peerProfile"] = "b4"
      fields["b4Mode"] = "managed_local"
      fields["agentId"] = "/chat#agent"
      profile.value = .object(fields)
      _ = try! store.apply([profile, rows[1]])
    } else if screen == "archived-refusal" {
      var thread = rows[1]
      var turn = rows[2]
      var item = rows[4]
      var fields = thread.value!.objectValue!
      fields["nativeThreadId"] = "01900000-0000-7000-8000-000000000001"
      thread.value = .object(fields)
      fields = turn.value!.objectValue!
      fields["nativeTurnId"] = .null
      fields["submission"] = "prepared"
      fields["status"] = "terminal"
      fields["outcome"] = "failed"
      turn.value = .object(fields)
      fields = item.value!.objectValue!
      fields["nativeItemId"] = .null
      fields["payload"] = ["text": "Continue my session", "sendFailure": "native_session_archived"]
      item.value = .object(fields)
      _ = try! store.apply([rows[0], thread, turn, item])
    } else {
      _ = try! store.apply(Array(rows.prefix(count)))
    }
    // The archived threads close the list while the account's "Show archived" is on.
    if screen == "archived" { _ = try! store.setViewSettings(showArchived: true) }
    if screen != "connect-mac" {
      let at = Timestamp.now()
      let environmentName =
        ProcessInfo.processInfo.environment["LAYOUT_LONG_PLACE"] == "1"
        ? "customer-portal-billing-service" : "Layout environment"
      let environment: JSONValue = [
        "id": "project-1", "name": .string(environmentName), "manual": true,
        "createdAt": .string(at), "updatedAt": .string(at),
      ]
      let folder = EnvironmentFolder(id: "folder-1", environmentId: "project-1", path: "/tmp/layout-fixture")
      _ = try! store.apply([
        StoredChange(
          hubSeq: 1000, deviceId: "mac-1", deviceSeq: 1000, wall: changes[1].wall,
          table: "environments", rowId: "project-1", op: "insert", column: nil, value: environment),
        StoredChange(
          hubSeq: 1001, deviceId: "mac-1", deviceSeq: 1001, wall: changes[1].wall,
          table: "environmentFolders", rowId: "folder-1", op: "insert", column: nil,
          value: try! JSONValue(encoding: folder)),
      ])
    }
    if screen == "states" { _ = try! store.apply(Self.states(from: changes)) }
    // The list's arrangement, an account setting; "Needs you first" without it.
    if let arrangement = ProcessInfo.processInfo.environment["LAYOUT_ARRANGEMENT"]
      .flatMap(ViewSettings.Arrangement.init(rawValue:))
    {
      _ = try! store.setViewSettings(arrangement: arrangement)
    }
    // The alert screen adds enough threads to scroll the pending approval off the leading edge.
    let tabsFixture =
      screen == "tabs" || screen == "tab-alert" || screen.hasPrefix("background") || Self.newThreadOverTabs
    if screen == "scrolling" || tabsFixture,
      let template = changes[1].value?.objectValue
    {
      let titles = [
        "Review the parser changes", "Trace the sync path", "Prepare the release notes",
        "Check the keyboard shortcuts", "Audit the iPhone notification flow", "Update the onboarding copy",
        "Compare simulator build times", "Improve the status banner", "Investigate slow startup",
        "Polish", "Restore the last draft",
      ]
      let count = screen == "tab-alert" ? titles.count + 1 : screen == "scrolling" ? 35 : 3
      for index in 2...count {
        let id = "thread-\(index)"
        var value = template
        value["id"] = .string(id)
        value["nativeThreadId"] = .string("native-\(index)")
        value["title"] = .string(
          screen == "tab-alert" ? titles[index - 2] : String(format: "Layout thread %02d", index))
        let sequence = index + (screen == "tab-alert" ? 10 : 1)
        _ = try! store.apply([
          StoredChange(
            hubSeq: sequence, deviceId: "mac-1", deviceSeq: sequence, wall: changes[1].wall,
            table: "threads", rowId: id, op: "insert", column: nil, value: .object(value))
        ])
      }
    }
    // "tabs": the second thread's answer holds a code block wider than the screen, which scrolls
    // sideways under a swipe that would otherwise page between tabs.
    if tabsFixture, var turn = changes[2].value?.objectValue, var item = changes[5].value?.objectValue {
      let line = "let wide = [" + (1...40).map { "\"value \($0)\"" }.joined(separator: ", ") + "]"
      var replies = [(2, "Here is the list:\n\n```swift\n\(line)\n```\n")]
      if screen == "tab-alert" {
        replies += [
          (4, "The beta notes cover the new composer, thread switching and approval alerts."),
          (5, "The editor and the command palette both use the same shortcut."),
          (6, "Opening the approval brings its thread to the front. Other tabs stay open."),
          (7, "The first screen now starts with **Connect your Mac**."),
          (8, "A cold simulator spent most of its time starting up. The second build reused its cache."),
          (9, "The banner sits below the navigation bar so Back stays reachable."),
          (10, "The first snapshot loads before the relay connects."),
          (11, "Account details and notification preferences now have separate sections."),
          (12, "The draft stays with its thread when you switch tabs."),
        ]
      }
      for (index, text) in replies {
        let suffix = index == 2 ? "wide" : "sample-\(index)"
        let thread = "thread-\(index)"
        let seq = 2000 + (index - 2) * 2
        turn["id"] = .string("turn-\(suffix)")
        turn["threadId"] = .string(thread)
        turn["nativeTurnId"] = .string("native-turn-\(suffix)")
        turn["operationId"] = .string("op-\(suffix)")
        item["id"] = .string("item-\(suffix)")
        item["threadId"] = .string(thread)
        item["turnId"] = turn["id"]
        item["nativeItemId"] = .string("native-item-\(suffix)")
        item["sequence"] = 1
        item["payload"] = ["text": .string(text)]
        _ = try! store.apply([
          StoredChange(
            hubSeq: seq, deviceId: "mac-1", deviceSeq: seq, wall: changes[2].wall,
            table: "turns", rowId: "turn-\(suffix)", op: "insert", column: nil, value: .object(turn)),
          StoredChange(
            hubSeq: seq + 1, deviceId: "mac-1", deviceSeq: seq + 1, wall: changes[5].wall,
            table: "displayItems", rowId: "item-\(suffix)", op: "insert", column: nil, value: .object(item)),
        ])
      }
    }
    if screen == "tab-alert", var request = changes[8].value?.objectValue {
      request["id"] = "question-wide"
      request["nativeRequestId"] = "native-item-wide"
      request["threadId"] = "thread-2"
      request["turnId"] = "turn-wide"
      request["kind"] = "user_question"
      request["payload"] = [
        "kind": "user_question", "method": "request_user_input_async", "answerable": true,
        "request": AsyncQuestions.requestPayload(
          itemId: "native-item-wide",
          questions: [["title": "How should the list wrap?", "options": ["Wrap", "Scroll"]]]),
      ]
      _ = try! store.apply([
        StoredChange(
          hubSeq: 2500, deviceId: "mac-1", deviceSeq: 2500, wall: changes[8].wall,
          table: "runtimeRequests", rowId: "question-wide", op: "insert", column: nil, value: .object(request)
        )
      ])
    }
    // "tabs": the third thread is a long transcript, so the composer and the strip sit over text when
    // it is on screen (and a test can tell its page from another's).
    if tabsFixture, var turn = changes[2].value?.objectValue,
      var question = changes[4].value?.objectValue,
      var answer = changes[5].value?.objectValue
    {
      turn["id"] = "turn-long"
      turn["threadId"] = "thread-3"
      turn["nativeTurnId"] = "native-turn-long"
      turn["operationId"] = "op-long"
      for (key, value) in [("id", "item-long-q"), ("nativeItemId", "native-item-long-q")] {
        question[key] = .string(value)
      }
      question["threadId"] = "thread-3"
      question["turnId"] = "turn-long"
      question["sequence"] = 1
      question["payload"] = ["text": "Walk me through the whole sync path, step by step."]
      answer["id"] = "item-long-a"
      answer["threadId"] = "thread-3"
      answer["turnId"] = "turn-long"
      answer["nativeItemId"] = "native-item-long-a"
      answer["sequence"] = 2
      let paragraphs = (1...24).map {
        "Long answer, paragraph \($0): the phone reads its mirror first, then asks the hub for what "
          + "changed since its last sequence, applies each row in order, and tells the views once."
      }
      answer["payload"] = ["text": .string(paragraphs.joined(separator: "\n\n"))]
      _ = try! store.apply([
        StoredChange(
          hubSeq: 3000, deviceId: "mac-1", deviceSeq: 3000, wall: changes[2].wall,
          table: "turns", rowId: "turn-long", op: "insert", column: nil, value: .object(turn)),
        StoredChange(
          hubSeq: 3001, deviceId: "mac-1", deviceSeq: 3001, wall: changes[4].wall,
          table: "displayItems", rowId: "item-long-q", op: "insert", column: nil, value: .object(question)),
        StoredChange(
          hubSeq: 3002, deviceId: "mac-1", deviceSeq: 3002, wall: changes[5].wall,
          table: "displayItems", rowId: "item-long-a", op: "insert", column: nil, value: .object(answer)),
      ])
    }
    let syncDuringTabs = ProcessInfo.processInfo.environment["LAYOUT_TAB_SYNC"] == "1"
    // Populate the five destinations in the frame probe, leaving ordinary layout tests unchanged.
    if screen == "tab-alert", ProcessInfo.processInfo.environment["LAYOUT_TAB_LARGE"] == "1" {
      var batch: [StoredChange] = []
      for thread in (syncDuringTabs ? 4 : 8)...12 {
        for index in 0..<100 {
          let key = "\(thread)-\(index)"
          for template in [2, 4, 5] {
            var fields = changes[template].value!.objectValue!
            let id = template == 2 ? "turn-\(key)" : "item-\(key)-\(template)"
            fields["id"] = .string(id)
            fields["threadId"] = .string("thread-\(thread)")
            if template == 2 {
              fields["nativeTurnId"] = .string("native-\(id)")
              fields["operationId"] = .string("op-\(key)")
            } else {
              fields["turnId"] = .string("turn-\(key)")
              fields["nativeItemId"] = .string("native-\(id)")
              fields["sequence"] = .number(Double(index * 2 + template - 2))
              let message =
                template == 4
                ? "Explain step \(index)."
                : "**Step \(index)** in thread \(thread). The phone reads the mirror, fetches changes and updates the view.\n\nCheck the latest sequence with `sync status`."
              fields["payload"] = ["text": .string(message)]
            }
            let seq = 5000 + batch.count
            batch.append(
              StoredChange(
                hubSeq: seq, deviceId: "mac-1", deviceSeq: seq, wall: changes[template].wall,
                table: changes[template].table, rowId: id, op: "insert", column: nil, value: .object(fields)))
          }
        }
      }
      _ = try! store.apply(batch)
      if ProcessInfo.processInfo.environment["LAYOUT_TAB_DRAFTS"] == "multiline" {
        _ = try! store.saveDraft(threadId: "thread-11", text: "Draft 11\nSecond line\nThird line")
        _ = try! store.saveDraft(threadId: "thread-12", text: "Draft 12")
      } else if ProcessInfo.processInfo.environment["LAYOUT_TAB_DRAFTS"] == "1" {
        for index in 8...12 {
          _ = try! store.saveDraft(threadId: "thread-\(index)", text: "Draft \(index)")
        }
      }
    }
    // The Background screens: thread-1's three background tasks, synced as the Mac pushes them.
    if screen.hasPrefix("background") {
      _ = try! store.apply(
        Self.fixtureTasks(threadId: Self.backgroundThread).enumerated().map { index, task in
          StoredChange(
            hubSeq: 4000 + index, deviceId: "mac-1", deviceSeq: 4000 + index, wall: changes[1].wall,
            table: "backgroundTasks", rowId: task.id, op: "insert", column: nil,
            value: try! JSONValue(encoding: task))
        })
    }
    self.store = store
    FixtureTrace.watchMainThread()
    if screen.hasPrefix("background") {
      if Self.countLayouts { NavigationLayouts.watch() }
      DrawnScreens.watch()
    }
    let connection = FakeHubLinkConnection()
    self.connection = connection
    let relay = MirrorRelay(
      url: URL(string: "https://example.invalid")!, token: { "fixture-token" }, connection: connection)
    self.relay = relay
    let transport = MirrorTransport(store: store, version: "layout-fixture", relay: relay)
    if syncDuringTabs {
      // These three threads are never the live page or its neighbours.
      tabSync = { pass in
        let changes = (4...6).map { id in
          let seq = 10000 + pass * 10 + id
          return StoredChange(
            hubSeq: seq, deviceId: "mac-1", deviceSeq: seq, wall: 1_790_000_000_000 + seq,
            table: "threads", rowId: "thread-\(id)", op: "update", column: "title",
            value: .string("Background update \(pass) on \(id)"))
        }
        let applied = try! store.apply(changes)
        precondition(applied.touchedThreadIds.count == changes.count)
        transport.publish(applied)
      }
    } else {
      tabSync = nil
    }
    raiseApproval = { long in
      // Not `nil`, which is a JSON null here.
      let approval = Self.approval(
        thread: "thread-5", seq: 1200, payload: long ? FakeMac.loginTests(long: true) : Optional.none,
        from: changes)
      transport.publish(try! store.apply([approval]))
    }
    nextAsk = Self.approval(
      thread: "thread-1", suffix: "-next", seq: 1421,
      payload: ["answerable": true, "request": ["command": "rm -r build", "reason": "Clear the build."]],
      from: changes)
    askOverQuestion = Self.approval(
      thread: "thread-2", suffix: "-second", seq: 1431,
      payload: [
        "answerable": true,
        "request": [
          "command": "git push --force origin main", "cwd": "/Users/dev/app", "reason": "Replace the branch.",
        ],
      ], from: changes)
    mac = FakeMac { transport.publish(try! store.apply($0)) }
    let briefs = BriefReads()
    self.briefs = briefs
    _gate = State(initialValue: FixtureGate(isOpen: notice != "connecting"))
    completeNotificationSync = {
      guard screen == "protocol-tabs" else {
        transport.publish(try! store.apply(Array(rows.prefix(9))))
        return
      }
      let archive = StoredChange(
        hubSeq: 5000, deviceId: "mac-1", deviceSeq: 5000, wall: 1_790_000_000_000,
        table: "threads", rowId: "thread-1", op: "update", column: "archived", value: true)
      var next = rows[1]
      next.hubSeq = 5001
      next.deviceSeq = 5001
      next.rowId = "thread-2"
      var fields = next.value!.objectValue!
      fields["id"] = "thread-2"
      fields["nativeThreadId"] = "native-2"
      fields["title"] = "Review maple"
      next.value = .object(fields)
      var prompt = rows[8]
      prompt.hubSeq = 5002
      prompt.deviceSeq = 5002
      prompt.rowId = "protocol.prompt.maple"
      fields = prompt.value!.objectValue!
      fields["id"] = .string(prompt.rowId)
      fields["threadId"] = "thread-2"
      fields["turnId"] = .null
      fields["kind"] = "tool_permission"
      fields["payload"] = [
        "kind": "tool", "detail": "Verify maple", "allowedDecisions": ["once", "always", "deny"],
        "allowAlways": true,
      ]
      prompt.value = .object(fields)
      transport.publish(try! store.apply([archive, next, prompt]))
    }
    let api = FakeHubAPI()
    self.accountAPI = api
    let account = MirrorAccount(
      store: store, secrets: MemorySecretStore(),
      configuration: .init(hubURL: URL(string: "https://example.invalid")!, deviceName: "Fixture iPhone"),
      memory: MirrorDeviceMemory(url: nil), makeAPI: { _, _ in api })
    self.account = account
    let model = WorkspaceModel(
      transportProvider: { CountedTransport(transport, reads: briefs) }, accountSource: .host)
    model.accountHost = account
    model.hubLinkRefused = notice == "refused"
    if StallControl.isAsked { model.startStallMeter() }
    if ProcessInfo.processInfo.environment["LAYOUT_HOLD_THREAD_OPEN"] == "1" { model.clock = HeldClock() }
    model.accountHasNoMac = screen == "connect-mac"
    if screen == "protocol-tabs" || screen == "detail" || screen == "notification-cold"
      || screen == "archived-refusal"
    {
      model.requestOpenThread("thread-1")
    }
    // Before the root view mounts, as a notification's tap that launches the app asks.
    if let id = ProcessInfo.processInfo.environment["LAYOUT_OPEN_AT_LAUNCH"] {
      let page = ProcessInfo.processInfo.environment["LAYOUT_OPEN_PAGE_AT_LAUNCH"] == "1"
      model.requestOpenThread(id, background: page)
    }
    _model = State(initialValue: model)
    _sync = State(
      initialValue: FixtureSync(
        MirrorSyncStatus(
          lastError: ["sync", "stale", "refused", "blocked"].contains(notice)
            || ProcessInfo.processInfo.environment["LAYOUT_SYNC_FAILURE"] == "1"
            ? ProcessInfo.processInfo.environment["LAYOUT_SYNC_ERROR"]
              ?? "The Internet connection appears to be offline." : nil,
          lastSyncAt: ProcessInfo.processInfo.environment["LAYOUT_LAST_SYNC"]
            ?? (notice == "stale" ? Timestamp.now() : nil))))
  }

  /// A connection's row whose runtime lists `LAYOUT_COMMANDS` commands of its own, "/tool1" on, for the `/`
  /// list, and a model, for its values. Each command takes an argument, so choosing one completes it in the
  /// draft and sends nothing.
  private static func withCommands(_ connection: JSONValue?) -> JSONValue? {
    guard let count = ProcessInfo.processInfo.environment["LAYOUT_COMMANDS"].flatMap(Int.init), count > 0,
      var fields = connection?.objectValue
    else { return connection }
    fields["commands"] = try! JSONValue(
      encoding: (1...count).map {
        RuntimeCommand(name: "tool\($0)", description: "Runs tool \($0)", argumentHint: "[path]")
      })
    fields["models"] = try! JSONValue(encoding: [RuntimeModel(id: "gpt-6.3-astra", label: "GPT-6.3-Astra")])
    return .object(fields)
  }

  // The motion probe walks the list's layers every frame. The navigation probe
  // inspects call stacks. Only install them for journeys that read those values.
  private static let trackCards = ProcessInfo.processInfo.environment["LAYOUT_CARD_MOTION"] != "0"
  private static let countLayouts = ProcessInfo.processInfo.environment["LAYOUT_COUNT_LAYOUTS"] == "1"

  var body: some Scene {
    WindowGroup {
      WorkspaceRootView(model: model)
        .syncBanner { banner }
        .environment(\.cardButtonFrames, screen == "states" ? buttons.note : nil)
        .environment(\.connectMacContent, { AnyView(ConnectMacScreen(state: connect, onScan: {})) })
        .environment(
          \.phoneSignIn,
          PhoneSignInHooks(
            hasCamera: screen != "sign-in-no-camera", scan: {}, enroll: {}, sheetClosed: {})
        )
        // Light unless asked, whatever the Simulator's; "system" follows its switch, for a look by hand.
        .preferredColorScheme(
          ["1": .dark, "system": nil][ProcessInfo.processInfo.environment["LAYOUT_DARK"] ?? ""] ?? .light
        )
        .transformEnvironment(\.horizontalSizeClass) { if regularWidth { $0 = .regular } }
        .frame(width: narrow ? 240 : shellWidth)
        .frame(maxWidth: .infinity, alignment: shellWidth == nil ? .leading : .center)
        .padding(.top, shellShorter)
        .overlay(alignment: .topLeading) { ReduceMotionProbe() }
        .overlay {
          if screen == "chip-fit", let thread = model.threads.first { ChipFit(thread: thread, model: model) }
        }
        .overlay { if screen == "choices-fit" { ChoicesFit(model: model) } }
        .overlay {
          if screen == "states" {
            CardButtonMarks(model: model, probe: buttons, briefs: briefs, answers: mac.answers)
          }
        }
        .overlay(alignment: .topLeading) {
          if screen == "states" && Self.trackCards {
            HStack(spacing: 0) {
              CardMotionMark(probe: motion).frame(width: 1, height: 1)
              CardMotionMark(probe: motion, firstRows: true).frame(width: 1, height: 1)
              CardMotionMark(probe: motion, listShown: true).frame(width: 1, height: 1)
              CardMotionMark(probe: motion, growthCount: true).frame(width: 1, height: 1)
              CardMotionMark(probe: motion, owedGrowths: true).frame(width: 1, height: 1)
            }
          }
        }
        .overlay(alignment: .topTrailing) {
          if tabsOpened {
            Color.clear.frame(width: 1, height: 1)
              .accessibilityElement()
              .accessibilityLabel("Tabs open")
              .accessibilityIdentifier("fixture.tabs-open")
          }
        }
        .overlay(alignment: .topTrailing) {
          if !fieldActions.isEmpty {
            Color.clear.frame(width: 1, height: 1)
              .accessibilityElement()
              .accessibilityLabel(fieldActions)
              .accessibilityIdentifier("fixture.field-actions")
          }
        }
        .overlay(alignment: .topTrailing) {
          if screen.hasPrefix("background") { DetailOnScreenMark(model: model) }
        }
        .overlay(alignment: .topTrailing) {
          if Self.countLayouts { NavigationLayoutsMark().frame(width: 1, height: 1) }
        }
        .overlay(alignment: .topTrailing) {
          if screen.hasPrefix("background") { DrawnScreensMark(model: model).frame(width: 1, height: 1) }
        }
        .overlay(alignment: .topTrailing) { TouchesHeardMark().frame(width: 1, height: 1) }
        .modifier(StallControl(model: model))
        .background { FixtureTouchTrace() }
        // Reduce Motion as the views read it, without changing the Simulator's own setting.
        .environment(\._accessibilityReduceMotion, reduceMotion)
        .transformEnvironment(\.scenePhase) { if switcher { $0 = .inactive } }
        .overlay {
          if switcher {
            Color.clear.frame(width: 1, height: 1).accessibilityElement()
              .accessibilityIdentifier("fixture.switcher")
          }
        }
        .catchesUpForLonger()
        .slowerCardGrowth()
        .overlay(alignment: .bottomTrailing) {
          if screen.hasPrefix("notification") || screen == "protocol-tabs", !notificationSynced {
            VStack {
              if screen == "notification-warm" {
                Button("Open notification") { model.requestOpenThread("thread-1") }
                  .accessibilityIdentifier("fixture.open-notification")
              }
              Button("Finish sync") {
                completeNotificationSync()
                notificationSynced = true
              }
              .accessibilityIdentifier("fixture.finish-sync")
            }
            .buttonStyle(.borderedProminent)
            .padding()
          }
          if screen == "tab-alert", tabsOpened,
            ProcessInfo.processInfo.environment["LAYOUT_OPEN_ALERT"] == "1"
          {
            Button("Open notification") {
              model.requestOpenThread("thread-1")
            }
            .accessibilityIdentifier("fixture.open-notification")
            .padding(.bottom, 160)
          }
          if screen == "background-notification" {
            // A failed task's notification, opened as `AppDelegate` opens it, beside a reply's. The
            // reply's stays after the task's is opened, so a test can open it over the page.
            VStack {
              Button("Open notification") { model.requestOpenThread(Self.backgroundThread) }
                .accessibilityIdentifier("fixture.open-notification")
              if !taskNotificationOpened {
                Button("Open task notification") {
                  taskNotificationOpened = true
                  model.requestOpenThread(Self.backgroundThread, background: true)
                }
                .accessibilityIdentifier("fixture.open-task-notification")
              }
            }
            .buttonStyle(.borderedProminent)
            .padding()
          }
          if ProcessInfo.processInfo.environment["LAYOUT_RECOVER"] == "1", sync.status.lastError != nil {
            // Fixture-only trigger: no timer can race the UI test's initial assertions. It goes once the
            // status has changed, so the test can tell a lost tap from a banner that did not clear.
            Button("Restore fixture connection") {
              sync.status = MirrorSyncStatus(lastSyncAt: Timestamp.now())
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("fixture.recover")
            .padding()
          }
        }
        // Only the action-error fixture needs this dependency. Observing the
        // selection at the scene root reinstalled the phone environment
        // on every tab switch, work the actual app never does.
        .onChange(
          of: notice == "action-error" && screen == "detail" ? model.detail?.thread.id : nil,
          initial: true
        ) { _, id in
          if id != nil {
            // A successful initial thread read clears errors; inject this fixture afterwards.
            model.lastError = "The requested action could not be completed."
          }
        }
        .task {
          listen("narrow") { narrow = true }
          listen("regular-width") { regularWidth = true }
          listen("compact-width") { regularWidth = false }
          listen("sideways") {
            // Asked of the scene: a Simulator does not always turn for `XCUIDevice.orientation`.
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
              scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
            }
          }
          listen("link-up") { gate.open() }
          listen("sync-answer") { mac.answerSync.open() }
          listen("hide-keyboard") {
            UIApplication.shared.sendAction(
              #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
          }
          listen("read-field-actions") { fieldActions = FieldActions.read() }
          listen("read-row-actions") { fieldActions = FieldActions.read(row: "Fix the login bug") }
          listen("run-hide-keyboard") { FieldActions.run("Hide keyboard") }
          // The main thread is stuck between the hold's start and the buttons being laid out, as a slow Mac's is.
          listen("sync-fails-drawn-late") {
            buttons.drawsLate = ("thread-1", 0.25)
            sync.status = MirrorSyncStatus(lastError: "The Internet connection appears to be offline.")
          }
          listen("rename") { mac.rename("thread-1", to: "Fix the login bug that signs everybody out") }
          for (name, id) in [
            ("delete-first", Self.backgroundThread), ("delete-second", "thread-2"),
            ("delete-third", "thread-3"),
          ] {
            listen(name) {
              DrawnScreens.restart()
              mac.delete(id)
            }
            listen("\(name)-mid-slide") {
              DrawnScreens.restart()
              DrawnScreens.holdNextSlide {
                mac.delete(id)
                Task {
                  while !DrawnScreens.isGone(id, from: model) { try? await Task.sleep(for: .milliseconds(5)) }
                  DrawnScreens.noteDone("deleted")
                  DrawnScreens.letGo()
                }
              }
            }
          }
          listen("delete-working") { mac.delete("thread-5") }
          listen("touch-finished") { mac.touch("thread-4") }
          listen("open-finished") { model.requestOpenThread("thread-4") }
          listen("open-third") { model.requestOpenThread("thread-3") }
          listen("delete-first-open-second-mid-slide") {
            DrawnScreens.restart()
            DrawnScreens.holdNextSlide {
              let sliding = DrawnScreens.log.last
              mac.delete(Self.backgroundThread)
              Task {
                // The update that empties the thread's column also asks the shell for the list.
                while DrawnScreens.log.last == sliding { try? await Task.sleep(for: .milliseconds(5)) }
                DrawnScreens.noteDone("chosen")
                FieldActions.press(row: "Layout thread 02")
                // The press is drawn before the slide is over.
                try? await Task.sleep(for: .milliseconds(100))
                DrawnScreens.letGo()
              }
            }
          }
          listen("new-thread") { Task { await model.openNewThread() } }
          listen("replace-ask") { mac.replaceAsk(with: nextAsk) }
          listen("ask-over-question") {
            LiftedTouch.shared.ask()
            mac.askOverQuestion(askOverQuestion)
          }
          listen("change-unanswered") { changeAThread(CountedTransport.unanswered) }
          listen("change-refused") { changeAThread("that was removed on another device a while ago") }
          listen("full-height") { shellShorter = 0 }
          listen("end-turn") {
            LiftedTouch.shared.ask()
            mac.endTurn(of: "thread-1")
          }
          listen("switcher") { switcher = true }
          listen("resume-list") { switcher = false }
          listen("grow-ask") {
            let before = askedAt
            mac.ask(long: true)
            // Sent is not arrived: the model hears of the change in a later turn of the main thread, and a
            // list that is back before then reads the longer ask late.
            Task {
              while askedAt == before { try? await Task.sleep(for: .milliseconds(20)) }
              motion.arrivedGrowths += 1
            }
          }
          listen("shrink-ask") { mac.ask(long: false) }
          await relay.start()
          // The fake hub answers every link as the hub does: it greets each one and answers its pings.
          // The relay drops a link after 30 s without a frame and opens another, so a slow runner that
          // stalls the app would otherwise leave "Connecting to the hub…" on screen for the rest of a test.
          while let socket = try? await connection.nextSocket() {
            // "connecting" leaves the link awaiting hello, to render the shipped connection notices on both
            // screens, until a test lets it greet.
            if gate.isOpen {
              await greet(socket)
            } else {
              Task {
                await gate.opened()
                await greet(socket)
              }
            }
          }
        }
    }
  }

  /// The app's banner over the fixture's status.
  private var banner: SyncBanner {
    SyncBanner(
      status: sync.status, relayRefused: notice == "refused" ? SyncBanner.signInRequiredMessage : nil,
      syncPaused: notice == "blocked")
  }

  /// When the thread of the approval that `grow-ask` changes last moved, by the phone's own row.
  private var askedAt: String? { model.threads.first { $0.id == "thread-1" }?.activity?.lastActivityAt }

  /// Picks a permission for a thread, as the `/` list does, whose change then fails.
  private func changeAThread(_ id: String) {
    Task { await model.setThreadRuntime(threadId: id, model: nil, permission: "read-only") }
  }

  /// Runs `action` when a test posts `com.cacheplane.b4app.layout.<name>`, a Darwin notification: a button
  /// for it would take a tap from what is under it.
  private func listen(_ name: String, _ action: @escaping @MainActor () -> Void) {
    var token: Int32 = 0
    notify_register_dispatch("com.cacheplane.b4app.layout.\(name)", &token, .main) { _ in
      MainActor.assumeIsolated(action)
    }
  }

  /// Greets a link as the hub does, answers what the phone sends on it, and prepares the fixture once.
  private func greet(_ socket: FakeHubLinkSocket) async {
    socket.deliver(
      .hello(
        protocol: 1, minClientProtocol: 1, deviceId: "phone-1", role: .client, heartbeatSeconds: 10,
        hubTime: Timestamp.now()))
    socket.deliver(
      .presence(hosts: [
        RelayHostPresence(
          deviceId: "mac-1", name: "Fixture Mac", online: notice != "host-offline",
          lastSeenAt: Timestamp.string(from: Date().addingTimeInterval(-120)))
      ]))
    listen("mac-offline") {
      socket.deliver(
        .presence(hosts: [
          RelayHostPresence(
            deviceId: "mac-1", name: "Fixture Mac", online: false, lastSeenAt: Timestamp.now())
        ]))
    }
    // The fake Mac answers a relayed Stop with the named rows `stopping`, as the Mac's reply does, and an
    // answer to a request, or a new thread's start, as `LAYOUT_ANSWER` says.
    Task { [store, mac] in
      while let frame = try? await socket.nextSent() {
        switch frame {
        case .ping: socket.deliver(.pong(hubTime: Timestamp.now()))
        case .command(let id, .backgroundTaskStop, let params, _, _):
          socket.deliver(.reply(id: id, result: Self.stopped(params, store: store)))
        case .command(let id, .requestRespond, let params, _, _):
          mac.answer(id: id, params: params, on: socket)
        case .command(let id, .threadStart, _, _, _): mac.start(id: id, on: socket)
        default: break
        }
      }
    }
    guard !gate.prepared else { return }
    gate.prepared = true
    await prepare()
  }

  /// The fixture's state that needs a settled link, set up once, after the first hello.
  private func prepare() async {
    if screen.hasPrefix("background") || screen == "tab-alert" || Self.newThreadOverTabs { await openTabs() }
    if screen == "tab-alert", ProcessInfo.processInfo.environment["LAYOUT_TAB_FRAMES"] == "1" {
      await TabFrameProbe().run(model, sync: tabSync)
    }
    if screen == "new-thread" || screen == "model-picker" || screen == "no-ready-detail" {
      _ = await model.settledLink()
      await model.openNewThread()
    }
    // "Draft the release notes" stops working and asks for an approval when a test says so, by a Darwin
    // notification: an alert over the list would take a button's tap.
    if screen == "states" {
      listen("raise-approval") { raiseApproval(false) }
      listen("raise-long-approval") { raiseApproval(true) }
      listen("raise-drawn-late") {
        buttons.drawsLate = ("thread-5", 0.25)
        raiseApproval(true)
      }
      // The raised approval goes, and the main thread is stuck as the cards are laid out without it: the rows
      // start to close up once the answers' second is over.
      listen("lower-drawn-late") {
        buttons.drawsLate = ("thread-1", 1.2)
        mac.delete("thread-5")
      }
      listen("grow-then-raise") {
        motion.onceGrowing { raiseApproval(false) }
        mac.ask(long: true)
      }
      listen("grow-then-scroll") {
        motion.onceGrowing(motion.scrollPastTheFirstCard)
        mac.ask(long: true)
      }
      // The new card's growth, which waits for the rows, is given up while it is owed.
      for (name, giveUp) in [
        ("covered", { model.requestOpenThread("thread-4") }), ("gone", { mac.delete("thread-5") }),
        ("scrolled", motion.scrollAwayAndBack), ("reduce-motion", { reduceMotion = true }),
      ] as [(String, @MainActor () -> Void)] {
        listen("raise-then-\(name)") {
          motion.onceOwed(by: "thread-5", giveUp)
          raiseApproval(true)
        }
      }
      // The main thread is stuck from before the new card may grow until after its answers' second is over.
      listen("raise-and-stall") {
        raiseApproval(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { Thread.sleep(forTimeInterval: 0.9) }
      }
    }
    // A card arriving on the "states" screen, for a recording of its hairline.
    if screen == "states",
      let delay = ProcessInfo.processInfo.environment["LAYOUT_ARRIVE_AFTER"].flatMap(Double.init)
    {
      try? await Task.sleep(for: .seconds(delay))
      raiseApproval(false)
    }
    if screen == "devices" {
      await accountAPI.setDevices([
        .init(id: "mac-00000001", name: "Fixture Mac", platform: "macos", revision: "a", isCurrent: false),
        .init(id: "old-00000002", name: "iPhone", platform: "ios", revision: "b", isCurrent: false),
        .init(id: "phone-1", name: "iPhone", platform: "ios", revision: "c", isCurrent: true),
        .init(id: "gone-00000003", name: "Revoked", platform: "ios", revokedAt: Timestamp.now()),
      ])
      _ = await model.settledLink()
      model.openSettings()
    }
    if notice == "account" {
      _ = await model.settledLink()
      var accountStatus = account.accountStatus
      accountStatus.notice =
        "The last sign-out could not reach the hub; that session was left open there."
      model.applyHostAccount(accountStatus)
    }
    if notice == "action-error", screen != "detail" {
      _ = await model.settledLink()
      model.lastError = "The requested action could not be completed."
    }
  }
}

extension LayoutApp {
  /// The new-thread screen with tabs open under it: `LAYOUT_TABS` names them.
  fileprivate static var newThreadOverTabs: Bool {
    let environment = ProcessInfo.processInfo.environment
    return environment["LAYOUT_SCREEN"] == "new-thread" && environment["LAYOUT_TABS"] != nil
  }

  /// Thread-1's id on the Background screens: as long as a real one. Swift keeps a string of more than 15
  /// bytes on the heap, and SwiftUI compares the pushed page, which holds the id, with its last value.
  fileprivate static let backgroundThread = "4F6B1C52-8D3E-4A97-B0C5-2E71D9A6F384"

  /// The Background screens' tabs, opened one after another as the owner would from the list:
  /// `LAYOUT_TABS` (thread ids, comma-separated; the last is on screen). `background` opens thread-1,
  /// thread-2 and thread-3, then thread-1 again (tabs 1, 2, 3, thread-1 on screen);
  /// `background-notification` stays at the list.
  fileprivate func openTabs() async {
    let fallback =
      screen == "tab-alert"
      ? (2...12).map { "thread-\($0)" }.joined(separator: ",")
      : screen == "background" ? "\(Self.backgroundThread),thread-2,thread-3,\(Self.backgroundThread)" : ""
    let ids = (ProcessInfo.processInfo.environment["LAYOUT_TABS"] ?? fallback)
      .split(separator: ",").map(String.init)
    guard !ids.isEmpty else {
      tabsOpened = true
      return
    }
    _ = await model.settledLink()
    for id in ids {
      model.requestOpenThread(id)
      // Bounded: a thread that never opens leaves the mark unset after this, and the tests' wait for
      // the tabs, or for the thread, fails with its own message instead of hanging the app.
      let deadline = ContinuousClock.now.advanced(by: .seconds(30))
      // The model clears the request and opens its tab on the same main-actor turn.
      // A detail alone can arrive earlier. Wait for both instead of sleeping after each tab.
      while model.pendingThreadOpen != nil || model.detail?.thread.id != id || model.selectedThreadId != id {
        guard ContinuousClock.now < deadline else { return }
        try? await Task.sleep(for: .milliseconds(50))
      }
    }
    tabsOpened = true
  }
}

extension LayoutApp {
  /// The Background screens' rows for `threadId`, timed from now: a dev server with its URL and a type
  /// check running, and a test watcher that failed.
  fileprivate static func fixtureTasks(
    threadId: String, now: Date = Date()
  ) -> [WorkspaceProtocol.BackgroundTask] {
    func ago(_ seconds: TimeInterval) -> String { Timestamp.string(from: now.addingTimeInterval(-seconds)) }
    return [
      WorkspaceProtocol.BackgroundTask(
        id: "task-dev", threadId: threadId, runtime: "claude", nativeId: "native-dev", title: "npm run dev",
        details: ["v": 1, "command": "npm run dev", "url": "http://localhost:5173"], startedAt: ago(724),
        updatedAt: ago(724)),
      WorkspaceProtocol.BackgroundTask(
        id: "task-tsc", threadId: threadId, runtime: "claude", nativeId: "native-tsc",
        title: "npx tsc --watch --noEmit", details: ["v": 1, "command": "npx tsc --watch --noEmit"],
        startedAt: ago(700), updatedAt: ago(700)),
      WorkspaceProtocol.BackgroundTask(
        id: "task-test", threadId: threadId, runtime: "claude", nativeId: "native-test",
        status: WorkspaceProtocol.BackgroundTask.State.failed.rawValue, endReason: "exited",
        title: "npm test -- --watch",
        details: ["v": 1, "command": "npm test -- --watch", "exitCode": 1], startedAt: ago(900),
        endedAt: ago(180), updatedAt: ago(180)),
    ]
  }

  /// The fake Mac's reply to a relayed `backgroundTask.stop`: the open rows it names (one by `taskId`,
  /// or a thread's with `all`) as `stopping`. The mirror's rows stay as synced; the reply is what the
  /// phone shows until a synced row is as new.
  fileprivate nonisolated static func stopped(_ params: JSONValue, store: MirrorStore) -> JSONValue {
    let params = (try? params.decode(BackgroundTaskStop.Params.self)) ?? BackgroundTaskStop.Params()
    var rows: [WorkspaceProtocol.BackgroundTask] = []
    if let taskId = params.taskId, let row = try? store.backgroundTask(id: taskId) {
      rows = [row]
    } else if params.all == true, let threadId = params.threadId {
      rows = (try? store.backgroundTasks(threadId: threadId, endedSince: "")) ?? []
    }
    let stamp = Timestamp.now()
    let stopping = rows.filter(\.isOpen).map { row in
      var row = row
      row.status = WorkspaceProtocol.BackgroundTask.State.stopping.rawValue
      row.stopRequestedAt = stamp
      row.updatedAt = stamp
      return row
    }
    return (try? JSONValue(encoding: BackgroundTaskStop.Result(tasks: stopping))) ?? .object([:])
  }
}

extension LayoutApp {
  /// The "states" screen: one thread in each state, half of them in "Layout environment" and half with no
  /// folder, made from the fixture's rows and timed from now.
  fileprivate static func states(from changes: [SyncChange], now: Date = Date()) -> [StoredChange] {
    let threads:
      [(title: String, minutes: Double, inEnvironment: Bool, turn: String, outcome: String?, read: Bool)] = [
        ("Fix the login bug", 2, true, "running", nil, false),
        ("Plan the schema migration", 11, false, "running", nil, false),
        ("Restore the backup job", 34, true, "terminal", "failed", false),
        ("Tidy the settings page", 72, true, "terminal", "completed", false),
        ("Draft the release notes", 5, true, "running", nil, false),
        ("Audit the notification flow", 8700, false, "terminal", "completed", true),
      ]
    var rows: [StoredChange] = []
    func add(_ template: Int, _ id: String, _ fields: [String: JSONValue]) {
      var value = changes[template].value!.objectValue!
      value["id"] = .string(id)
      value.merge(fields) { _, new in new }
      let seq = 1100 + rows.count
      rows.append(
        StoredChange(
          hubSeq: seq, deviceId: "mac-1", deviceSeq: seq, wall: changes[template].wall,
          table: changes[template].table, rowId: id, op: "insert", column: nil, value: .object(value)))
    }
    for (index, state) in threads.enumerated() {
      let number = index + 1
      let thread = "thread-\(number)"
      let turn = "state-turn-\(number)"
      let at = JSONValue.string(Timestamp.string(from: now.addingTimeInterval(-60 * state.minutes)))
      let times: [String: JSONValue] = ["createdAt": at, "updatedAt": at]
      let owner: [String: JSONValue] = ["threadId": .string(thread), "turnId": .string(turn)]
      add(
        1, thread,
        times.merging([
          "title": .string(state.title), "nativeThreadId": .string("native-\(thread)"),
          "environmentId": state.inEnvironment ? "project-1" : .null,
          "readTurnId": state.read ? .string(turn) : .null,
        ]) { _, new in new })
      add(
        2, turn,
        times.merging([
          "threadId": .string(thread), "operationId": .string("op-\(turn)"),
          "nativeTurnId": .string("native-\(turn)"), "status": .string(state.turn),
          "outcome": state.outcome.map(JSONValue.string) ?? .null,
        ]) { _, new in new })
      add(
        4, "state-item-\(number)",
        owner.merging([
          "nativeItemId": .string("native-item-\(number)"), "createdAt": at,
          "payload": ["text": .string("\(state.title), please.")],
        ]) { _, new in new })
      if number == 4 {
        add(
          5, "state-reply-4",
          owner.merging([
            "nativeItemId": "native-reply-4", "createdAt": at,
            "payload": ["text": .string(settingsReply)],
          ]) { _, new in new })
      }
      if number == 2 {
        add(
          8, "state-question",
          owner.merging(times) { $1 }.merging([
            "nativeRequestId": "native-question", "kind": "user_question",
            "payload": [
              "kind": "user_question", "method": "request_user_input_async", "answerable": true,
              "request": AsyncQuestions.requestPayload(
                itemId: "native-question",
                questions: [["title": "Keep the old column?", "options": ["Keep it", "Drop it"]]]),
            ],
          ]) { _, new in new })
      }
    }
    let asked = now.addingTimeInterval(-60 * threads[0].minutes)
    rows.append(
      approval(
        thread: "thread-1", at: asked, seq: 1100 + rows.count, payload: FakeMac.loginTests(long: false),
        from: changes))
    if ProcessInfo.processInfo.environment["LAYOUT_ASK_WITH_QUESTION"] == "1" {
      rows.append(
        approval(
          thread: "thread-2", at: asked, seq: 1100 + rows.count, payload: FakeMac.loginTests(long: false),
          from: changes))
    }
    let more = Int(ProcessInfo.processInfo.environment["LAYOUT_MORE_ASKS"] ?? "") ?? 0
    for (index, ask) in [
      ("-second", "git push --force origin main", "Replace the branch.")
    ].prefix(more).enumerated() {
      rows.append(
        approval(
          thread: "thread-1", suffix: ask.0, at: asked.addingTimeInterval(Double(index + 1)),
          seq: 1100 + rows.count,
          payload: [
            "answerable": true,
            "request": ["command": .string(ask.1), "cwd": "/Users/dev/app", "reason": .string(ask.2)],
          ], from: changes))
    }
    return rows
  }

  /// What "Tidy the settings page" replied.
  private static let settingsReply = "The settings are in three groups now, and the old page is gone."

  /// An approval on one of the "states" screen's threads, with the fixture's payload unless given one.
  fileprivate static func approval(
    thread: String, suffix: String = "", at: Date = Date(), seq: Int, payload: JSONValue? = nil,
    from changes: [SyncChange]
  ) -> StoredChange {
    var value = changes[8].value!.objectValue!
    let id = "state-approval-\(thread)\(suffix)"
    value["id"] = .string(id)
    value["nativeRequestId"] = .string("native-\(id)")
    value["threadId"] = .string(thread)
    value["turnId"] = .string(thread.replacing("thread-", with: "state-turn-"))
    value["createdAt"] = .string(Timestamp.string(from: at))
    value["updatedAt"] = value["createdAt"]
    if let payload { value["payload"] = payload }
    return StoredChange(
      hubSeq: seq, deviceId: "mac-1", deviceSeq: seq, wall: changes[8].wall, table: "runtimeRequests",
      rowId: id, op: "insert", column: nil, value: .object(value))
  }
}

/// A 1 pt mark that says whether the open thread counts as in front of the owner. A view of its own, so the
/// scene's root is not drawn again for it.
private struct DetailOnScreenMark: View {
  let model: WorkspaceModel

  var body: some View {
    Color.clear
      .frame(width: 1, height: 1)
      .accessibilityElement()
      .accessibilityLabel("Thread in front")
      .accessibilityValue(model.isDetailOnScreen ? "yes" : "no")
      .accessibilityIdentifier("fixture.thread-in-front")
  }
}

/// A 1 pt mark the tests find while the views read Reduce Motion as on (`LAYOUT_REDUCE_MOTION`).
private struct ReduceMotionProbe: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if reduceMotion {
      Color.clear
        .frame(width: 1, height: 1)
        .accessibilityElement()
        .accessibilityLabel("Reduce Motion")
        .accessibilityIdentifier("fixture.reduce-motion")
    }
  }
}
