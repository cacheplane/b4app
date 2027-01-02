import Foundation
import Observation
import WorkspaceClient
import WorkspaceProtocol

public enum LinkState: Sendable, Equatable {
  case connecting, ready, unavailable
}

/// What the sidebar dot says about a thread (spec 3.1: idle, running, waiting, reconnecting, error).
public enum ThreadRowState: String, Sendable, Equatable, CaseIterable {
  case idle, running, waiting, stopping, unknown, reconnecting, error

  public var label: String {
    switch self {
    case .idle: return "Idle"
    case .running: return "Running"
    case .waiting: return "Waiting for you"
    case .stopping: return "Stopping"
    case .unknown: return "Outcome unknown"
    case .reconnecting: return "Runtime offline"
    case .error: return "Connection error"
    }
  }
}

/// A page of the Settings window (the Mac) or sheet (the iPhone).
public enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
  case account, connections, servers, remoteAccess, diagnostics

  /// The pages this platform shows. "Account" comes first (sign-in plan, Task 12). "Remote access" is
  /// the Mac's: it mints the pairing code and holds itself awake, neither of which the phone does. The
  /// phone's Account page reads its host's account (Task 14).
  nonisolated public static var allCases: [SettingsPage] {
    #if os(macOS)
      [.account, .connections, .servers, .remoteAccess, .diagnostics]
    #else
      [.account, .connections, .servers, .diagnostics]
    #endif
  }

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .account: return "Account"
    case .connections: return "Connections"
    case .servers: return "B4 projects"
    case .remoteAccess: return "Remote access"
    case .diagnostics: return "Diagnostics"
    }
  }

  public var systemImage: Glyph {
    switch self {
    case .account: return .account
    case .connections: return .connections
    case .servers: return .servers
    case .remoteAccess: return .remoteAccess
    case .diagnostics: return .diagnostics
    }
  }
}

/// The open thread: cached rows from `thread.read` patched by live events.
public struct ThreadDetail: Sendable, Equatable {
  public var thread: ConversationThread
  public var turns: [Turn]
  public var items: [DisplayItem]
  public var requests: [RuntimeRequest]
  /// The thread's background tasks, sorted by `(startedAt, id)`.
  public var backgroundTasks: [BackgroundTask] = []
  /// Where the transcript is. Unless it is `local`, no items does not mean no messages.
  public var history: ThreadHistoryState = .local

  public var activeTurn: Turn? { turns.last { $0.status != .terminal } }

  /// Agents the thread's turns started that are still running, summed over its turns.
  public var openWork: Int { turns.reduce(0) { $0 + $1.openWork } }

  /// Rows in the detail's order, `(startedAt, id)`: the one sort every path uses.
  static func ordered(_ tasks: [BackgroundTask]) -> [BackgroundTask] {
    tasks.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
  }

  mutating func upsert(_ item: DisplayItem) {
    if let index = items.firstIndex(where: { $0.id == item.id }) {
      items[index] = item
    } else {
      items.append(item)
      items.sort { $0.sequence < $1.sequence }
    }
  }

  mutating func upsert(_ turn: Turn) {
    if let index = turns.firstIndex(where: { $0.id == turn.id }) {
      turns[index] = turn
    } else {
      turns.append(turn)
      turns.sort { $0.createdAt < $1.createdAt }
    }
  }
}

/// Renderer-side projection of coordinator state: snapshot first, then live events, resnapshot on
/// desync. Views never talk to the client directly.
@Observable
public final class WorkspaceModel {
  public typealias TransportProvider = @Sendable () async throws -> any WorkspaceTransport

  #if os(macOS)
    var importBrowser: ImportBrowser?
    var importPresenter: UUID?
    func unregisterImportPresenter(_ id: UUID) {
      if importBrowser?.presenter == id { importBrowser?.close() }
      if importPresenter == id { importPresenter = nil }
    }
  #endif
  public private(set) var link: LinkState = .connecting {
    didSet {
      #if os(macOS)
        if link != .ready { importBrowser?.disconnect() } else { importBrowser?.sourceChanged() }
      #endif
      // The threads came in while connecting, when no brief is read; a new connection retries failures.
      if link == .ready, oldValue != .ready {
        briefFailures = [:]
        refreshBriefs()
      }
    }
  }
  public private(set) var linkMessage: String?
  public private(set) var connections: [Connection] = [] {
    didSet {
      // A filter on a connection that is gone would hide every thread, and the menu could not show it.
      if let id = connectionFilter, connection(id: id)?.enabled != true { connectionFilter = nil }
      #if os(macOS)
        importBrowser?.sourceChanged()
      #endif
    }
  }
  /// Set only by the model itself; open to the module so a test can give a model a large list
  /// without sending it through a transport.
  public internal(set) var threads: [ConversationThread] = [] {
    didSet {
      holdSelectedState()
      holdSelectedCard()
      refreshBriefs()
      syncTabs()
      #if os(macOS)
        importBrowser?.sourceChanged()
      #endif
      forgetSeenFailuresThatEnded()
    }
  }
  public private(set) var diagnostics: DiagnosticsReport?
  public private(set) var diagnosticsError: String?
  public private(set) var diagnosticsLoading = false
  @ObservationIgnored private var diagnosticsRequest = 0
  public internal(set) var servers: [LocalServer] = []
  /// Plan readings (Codex, Claude) and token totals (B4) per connection id, from `usage.read` and
  /// `usage.changed`. Empty on the phone: usage stays on the Mac.
  public internal(set) var usage: [String: ConnectionUsage] = [:]
  /// Checks in progress that have said which try they are on, per connection id.
  public internal(set) var checks: [String: ConnectionCheck] = [:]
  /// When this window last asked for a background check of each connection.
  var lastChecked: [String: Date] = [:]
  /// Latest redacted log tail per server id, replaced on each poll.
  public private(set) var serverLogs: [String: ServerLogs.Result] = [:]
  /// A stop or restart the coordinator refused because a turn is running; the view confirms force.
  public var pendingForceStop: (serverId: String, restart: Bool, threadIds: [String])?
  public private(set) var detail: ThreadDetail? {
    didSet { settle(from: oldValue) }
  }
  /// The open thread's history as read from its Mac (`WorkspaceModel+History.swift`).
  public internal(set) var remoteHistory: RemoteHistory = .none
  /// The pages read, and the read that is out.
  @ObservationIgnored var loadedHistory: LoadedHistory?
  @ObservationIgnored var historyTask: Task<Void, Never>?
  /// Whether the open thread's Mac was online when its history was last asked for or presence last changed.
  @ObservationIgnored var historyMacOnline = false
  /// The newest page is to be read again: messages may have ended on the Mac unheard since it was read.
  @ObservationIgnored var newestHistoryOwed = false
  /// The selected thread's items as its events said them, for its reads and pages (`LiveRows`).
  @ObservationIgnored var liveRows = LiveRows()
  /// The turn of the open thread that has just ended, while its card stands still before it closes
  /// (`CardMotion.settles`).
  private(set) var settling: String?
  /// Requests answered with the buttons of the Mac thread's card: once one has gone, its reader goes on to what
  /// comes next.
  @ObservationIgnored var answeredInCard: Set<String> = []
  /// Per thread, the async questions open when the owner hid their card (in memory, this device only).
  var hiddenQuestions: [String: Set<String>] = [:]
  /// What the owner has chosen and typed on each open async question, by request id (in memory, this
  /// device only); kept across Hide and leaving the thread, dropped once the question ends here.
  var questionDrafts: [String: QuestionDraft] = [:]
  /// How far the owner has come through the questions the Mac's card asks, by request id.
  var questionProgress: [String: QuestionProgress] = [:]
  /// Whether the Mac's field answers the question its card asks.
  var draftRole = DraftRole()
  /// The open thread's streaming assistant messages, by native item id. Outside `detail`, so a delta
  /// does not reassign it and re-evaluate the whole transcript.
  public let streams: MessageStreamStore
  public private(set) var detailLoading = false
  public private(set) var busy = false
  /// Every non-terminal turn by thread id, from the snapshot and then from turn events, so the
  /// sidebar shows per-thread state without opening each thread (spec 3.1).
  public private(set) var activeTurns: [String: Turn] = [:]
  public var lastError: String? {
    didSet { if lastError == nil { (lastFailure, failedTurnId) = (nil, nil) } }
  }
  /// The typed error behind `lastError`, when the failure came from the coordinator.
  public private(set) var lastFailure: WorkspaceError?
  /// The turn that `lastError` ended, when it is one's: the Mac thread's line says it then.
  private(set) var failedTurnId: String?
  /// The threads whose runtime is trying again by itself, each with why, until its work moves on. Only for the
  /// Mac thread's card; on the phone such an error stays until it is dismissed.
  private(set) var retrying: [String: TurnFailure?] = [:]
  public var composerText = "" {
    didSet {
      if composerText != oldValue, !restoringDraft {
        remoteDraftTask?.cancel()
        if let id = detail?.thread.id { pendingDrafts[id] = DraftEdit(text: composerText) }
        lastComposerChange = now()
        scheduleDraftSave()
      }
    }
  }
  /// True only while the open thread is actually in front of the owner: the scene is active, the
  /// window is key (Mac), and the detail column is the one showing (iPhone). The views set it. A reply
  /// is marked read only while it is true, and turning true marks the open thread's latest reply read.
  public var isDetailOnScreen = false {
    didSet {
      guard isDetailOnScreen, !oldValue, let id = selectedThreadId else { return }
      visibleReadTurnId = nil
      acknowledgeOpenThread()
      Task { await markReadIfNeeded(threadId: id) }
    }
  }
  /// Whether the detail column shows: false only while a compact width (the iPhone) shows the list
  /// instead, with the open thread still selected and loaded behind it. The Mac and a regular width
  /// always show it. Unlike `isDetailOnScreen`, it stays true while the Mac's window is not key.
  /// The selected thread's hold lasts only while it is true: going back to the list releases it, and
  /// showing the detail again starts a fresh one from the thread's state now.
  public internal(set) var isDetailColumnShown = true {
    didSet {
      guard isDetailColumnShown != oldValue else { return }
      holdSelectedState(restart: true)
      if isDetailColumnShown, let id = deferredDetailRefresh {
        deferredDetailRefresh = nil
        if id == selectedThreadId { scheduleRefetch(threadId: id) }
      }
    }
  }
  /// Every environment with its folders, loaded with the threads and refreshed on `environment.changed`.
  public internal(set) var environments: [WorkEnvironment] = [] {
    didSet {
      #if os(macOS)
        importBrowser?.sourceChanged()
      #endif
    }
  }
  /// The account's view settings as stored (one synced row, read with the first snapshot and followed
  /// through `viewSettings.changed`); the defaults until read, and again once the account ends.
  public private(set) var viewSettings = ViewSettings()
  /// Counts every change to `viewSettings` (a set, an event, a read, a sign-out), so a read that was out
  /// meanwhile knows its row is older than what is shown.
  @ObservationIgnored private var viewSettingsChanges = 0
  /// Sets that are out and unanswered. A read that answers meanwhile may carry the row from before
  /// them, so it is not shown; `viewSettingsReadOwed` has it made again once they have settled.
  @ObservationIgnored private var viewSettingsSetsOut = 0
  @ObservationIgnored private var viewSettingsReadOwed = false
  /// The Settings page to show, and a counter the root view watches to open Settings (a window on the
  /// Mac, a sheet on the iPhone); a counter so asking twice opens it twice.
  public var settingsPage: SettingsPage = SettingsPage.allCases[0]
  public var settingsRequest = 0
  /// A notification or widget open waiting for the link or the phone's mirror to catch up.
  /// A later request replaces an earlier one.
  public private(set) var pendingThreadOpen: String?
  @ObservationIgnored private var threadOpenTask: Task<Void, Never>?
  static let threadOpenWait: Duration = .seconds(15)
  /// Counts every `requestOpenThread` and `openNewThread`; the root view moves the iPhone to the
  /// detail column on a change.
  public private(set) var detailRequest = 0
  /// Counts each time the open thread went away (deleted, gone from the list, or the account ended);
  /// the root view moves the iPhone back to the list on a change. A selection cleared for a new thread
  /// asks for nothing.
  public internal(set) var sidebarRequest = 0
  /// The open thread went away and nobody has opened another or asked for a new one since: the iPhone's
  /// detail column, still in sight as it slides off, draws no new-thread screen the owner did not ask for.
  private var isLeavingForList = false
  // A background rename invalidates every observer of the thread list,
  // including the pager. Publish cosmetic updates together at rest. Anything
  // affecting attention, membership, read state or the open thread goes through.
  @ObservationIgnored private var deferredRenames:
    [String: (before: ConversationThread, after: ConversationThread)] = [:]

  // During a frame-paced tap the pager flushes these after promotion,
  // including on cancellation or disappearance. Model-only opens and
  // notifications keep the immediate path.
  @ObservationIgnored private var holdingTabRenames = false

  func holdTabRenames() { holdingTabRenames = true }

  func releaseTabRenames() {
    guard holdingTabRenames else { return }
    holdingTabRenames = false
    if tabDestination == nil { publishRenames() }
  }

  private func publishRenames() {
    guard !deferredRenames.isEmpty else { return }
    let changes = deferredRenames
    deferredRenames.removeAll()
    var next = threads
    var changed = false
    for index in next.indices {
      guard let rename = changes[next[index].id], rename.before == next[index] else { continue }
      next[index] = rename.after
      changed = true
    }
    if changed { threads = next }
  }

  /// A tap moves the glass and pager first. Never persist a destination in flight.
  var tabDestination: String? {
    didSet {
      guard oldValue != tabDestination else { return }
      tabPreparation?.task.cancel()
      tabPreparation = nil
      if tabDestination == nil, !holdingTabRenames { publishRenames() }
      guard let id = tabDestination, let client else { return }
      tabPreparation = (
        client, requestTargetRevision(of: id), Task { await client.prepareThread(id: id) }
      )
    }
  }
  @ObservationIgnored private(set) var tabPreparation:
    (
      client: WorkspaceClient, revision: Int, task: Task<PreparedThread?, Never>
    )?
  /// The iPhone's open threads (`WorkspaceModel+Tabs.swift`); stored on this device on every change,
  /// never synced. Empty and untouched while `tabsEnabled` is false.
  var tabs = ThreadTabs() {
    didSet {
      if tabs != oldValue {
        if let id = tabDestination,
          !tabs.onScreen || !tabs.ids.contains(id) || tabs.current != oldValue.current
        {
          tabDestination = nil
        }
        tabs.save(to: preferences)
        neighboursChanged()
      }
    }
  }
  /// Set by the iOS root view while the width is compact (the iPhone, and an iPad at compact width);
  /// false on the Mac and at a regular width, where every tab path does nothing. Turning it on reads
  /// the stored tabs (`startTabs`) and releases the held card; turning it off holds the selected card
  /// again (`holdSelectedCard`).
  var tabsEnabled = false {
    didSet {
      guard tabsEnabled != oldValue else { return }
      holdSelectedCard(restart: true)
      tabDestination = nil
      if tabsEnabled { startTabs() }
      neighboursChanged()
    }
  }
  /// Read-only transcripts of the threads beside the current tab (`refreshNeighbours()`); only the
  /// selected thread is live. Empty while `tabsEnabled` is false.
  public internal(set) var neighbourDetails: [String: ThreadDetail] = [:]
  /// Neighbour reads started so far, and the latest whose answer each neighbour shows.
  @ObservationIgnored var neighbourReadsStarted = 0
  @ObservationIgnored var neighbourReadApplied: [String: Int] = [:]
  /// The neighbour reads out now (`readNeighbours`), and which threads they read; tests await it.
  @ObservationIgnored var neighbourRefresh: Task<Void, Never>?
  @ObservationIgnored var neighbourReadsInFlight: Set<String> = []
  /// Whether `threads` holds a snapshot of this account yet: tabs are pruned only against one.
  @ObservationIgnored var tabsHaveThreads = false
  /// The thread whose tab was on screen when its row went, until its selection is dropped: only then
  /// does its neighbour take the screen instead of the list.
  @ObservationIgnored var tabLostOnScreen: String?
  /// Counts each request to put the cursor in the new-thread composer; `NewThreadView` focuses its
  /// field on a change, as it does when it appears.
  public internal(set) var newThreadFocusRequest = 0
  /// What the detail column draws; `ThreadsView` draws exactly this, so a command that needs one of the
  /// screens (the folder panel needs the new-thread composer) asks here.
  enum DetailPane: Equatable {
    /// The Mac's environment form (D-212).
    case environment(WorkEnvironment)
    case thread(ConversationThread)
    /// A thread is selected and its row is still being read or opened.
    case opening
    /// Nothing can start a conversation yet.
    case noConnection
    case newThread
    /// Nothing: the iPhone is going back to the list from a thread that went away (`isLeavingForList`).
    case leaving
  }

  var detailPane: DetailPane {
    #if os(macOS)
      if let id = editingEnvironmentId, let environment = environments.first(where: { $0.id == id }) {
        return .environment(environment)
      }
    #endif
    if let thread = threads.first(where: { $0.id == selectedThreadId }) { return .thread(thread) }
    if selectedThreadId != nil, detailLoading || pendingThreadOpen == selectedThreadId { return .opening }
    // A notification's thread waits for the link with nothing selected.
    if tabsEnabled, isLeavingForList { return pendingThreadOpen == nil ? .leaving : .opening }
    return conversationReadyConnections.isEmpty ? .noConnection : .newThread
  }

  var newThreadViewIsShowing: Bool { detailPane == .newThread }
  /// Counts each request for the system folder panel ("Choose folder…"); `NewThreadView` opens it on a
  /// change.
  public internal(set) var chooseFolderRequest = 0
  /// The iPhone's Settings sheet.
  public var showSettingsSheet = false
  /// Set by the Settings views while they are on screen.
  public var settingsVisible = false
  @ObservationIgnored var navigationGeneration = 0
  public var selectedThreadId: String? {
    didSet {
      // An explicit open from Find can select the same thread again.
      visibleReadTurnId = nil
      if selectedThreadId != oldValue {
        navigationGeneration += 1
        forgetRemoteHistory()
        liveRows = LiveRows()
        isLeavingForList = false
        if backgroundPage != nil { backgroundPage = nil }
        if let oldValue, hiddenQuestions[oldValue] != nil { hiddenQuestions[oldValue] = nil }
        holdSelectedState(restart: true)
        holdSelectedCard(restart: true)
      }
      if selectedThreadId == nil { leaveTabsToList() }
    }
  }
  /// The most urgent state the selected thread has had since it was selected: the list orders it by
  /// the more urgent of this and its state now, so the thread being read does not move under the owner
  /// (`ListLayout.Selection`; D-208, the owner's changes). Released, and started afresh, whenever the
  /// selection changes, so every way the selection moves (a row, the composer, a delete, sign-out)
  /// moves the hold with it, and whenever the detail column comes or goes (`isDetailColumnShown`: the
  /// iPhone going back to the list); nil while the list shows instead of the detail, and while the
  /// selected thread is not in the live list (unknown yet, or archived). Only the order uses it: the
  /// mark, the badge, and the arrivals keep the real state.
  private(set) var selectionHold: ThreadState?
  /// The palette is up (⌘K and ⇧⌘P on the Mac, the list's search button on the iPhone).
  public var showSearch = false
  /// What the palette opens for, and a counter that moves an open palette to it (`presentPalette`).
  public internal(set) var palettePurpose: PalettePurpose = .find
  public internal(set) var paletteRequest = 0
  /// Counts each request to put the cursor back in the open thread's composer; `ComposerView`
  /// focuses its field on a change.
  public internal(set) var composerFocusRequest = 0
  /// The last `composerFocusRequest` a composer answered. A request made while no composer is on
  /// screen (the palette opened a thread whose view is still loading) is answered by the composer
  /// that appears next.
  @ObservationIgnored var answeredComposerFocusRequest = 0
  /// The profile menu above the sidebar's profile button.
  public var showProfileMenu = false
  public var connectionFilter: String? {
    didSet { if connectionFilter != oldValue { rebaseArrivals() } }
  }
  /// The phone's environment sheet: one environment's name and folders.
  public var environmentSheet: EnvironmentSheetRequest?
  /// The environment the Mac's form shows in the main view (`EnvironmentForm`, D-212), over whatever was
  /// there; nil shows that again. Opening a thread or the new-thread view closes it.
  public internal(set) var editingEnvironmentId: String?
  /// The iPhone's "Other ways to sign in" sheet, over the signed-out screen. On the model, like the
  /// sheets above, so the app holds a pairing link back until it closes.
  public var showSignInOptions = false
  /// Draft writes are debounced; the pending one is flushed by `persistDraftNow()`.
  public private(set) var draftSaveTask: Task<Void, Never>?
  private var restoringDraft = false
  /// Only local edits may advance a shared draft's clock. Keep an unacknowledged edit through
  /// navigation, even when the local store is temporarily unreachable.
  private struct DraftEdit {
    let id = UUID()
    let text: String
  }
  @ObservationIgnored private var pendingDrafts: [String: DraftEdit] = [:]
  /// Per model, so tests that change it cannot slow each other down (suites run in parallel).
  @ObservationIgnored public var draftSaveDelay: Duration = .milliseconds(600)
  /// A burst of events about one thread becomes one `thread.read` this long after the first. Per model,
  /// like `draftSaveDelay`, so a test that widens it does not change the window for the others.
  @ObservationIgnored public var refetchDelay: Duration = .milliseconds(200)
  /// A draft that changed elsewhere replaces the composer only when it has not been typed in for this long.
  public static var remoteDraftIdle: TimeInterval = 2
  /// The clock for relative times ("Replied 3m ago") and the composer idle rule; tests replace it.
  public var now: @Sendable () -> Date = { Date() }
  /// Each thread opened on this device, with its `lastActivityAt` when it was opened or last seen open
  /// on screen: an approve mark stops pulsing until the thread has new activity. In memory only, never
  /// synced or stored.
  private var acknowledgedActivity: [String: String] = [:]
  /// Thread id to the last activity time its card was hidden at (`dismissCard`); the card comes back
  /// when the thread has newer activity. In memory only, never synced or stored.
  var dismissedCards: [String: String] = [:]
  /// The selected thread, once it has been a card while selected: the sidebar keeps it a card while it
  /// stays selected, even once opening it (or coming back to the window) has read a failure, and
  /// releases it when the selection moves or the owner hides the card (`holdSelectedCard`). Always nil
  /// at a compact width.
  private(set) var heldCardThreadId: String?
  /// Which listed threads have just entered the top list, fed on every change to the list
  /// (`noteThreadList`). Observed, so a row redraws when its thread arrives.
  private var arrivals = ArrivalTracker()
  /// Set at launch and when the account's rows are forgotten: the next snapshot is a new list, not a
  /// change to one, so it starts the tracker afresh (decision 9: nothing traces when the list is rebuilt
  /// after sign-in), even when the settings shown just before it recorded a list with no threads.
  @ObservationIgnored private var arrivalsAwaitSnapshot = true
  /// This device's small choices (the last model and permission a new thread used); `UserDefaults`
  /// in the apps, which pass it to `init`, and in memory otherwise, so a test never shares the test
  /// runner's defaults with another. Never synced.
  @ObservationIgnored public var preferences: any LocalPreferences {
    didSet { inUse.preferences = preferences }
  }
  /// What goes wrong while the app is used, counted and kept in `preferences`.
  public let inUse: InUseRecorder

  /// Measures from now how long the main thread is held. Each app calls it once, and a test's model never
  /// does, since other tests' work would land in it. The context is read at every wait of the main loop.
  public func startStallMeter() {
    inUse.startMeter { [weak self] in self?.stallContext ?? StallContext(phase: .other, size: .upTo12) }
  }

  /// What a stall that ends now is filed under.
  var stallContext: StallContext {
    let turn = selectedThreadId.flatMap { activeTurns[$0] }
    return StallContext(
      phase: StallPhase.of(
        isOpening: inUse.isOpening, isStreaming: turn?.status == .running,
        sinceTurnEnded: inUse.sinceTurnEnded),
      size: SizeBand.of(detail?.items.count ?? 0))
  }

  /// Set after `connection.login`; the view opens it in the system browser and clears it.
  public var pendingLoginURL: URL?

  /// How the coordinator is hosted, in the app's words (M6): a LaunchAgent that needs approval, or
  /// nothing. The app sets these; the UI only shows them. The action runs when its title is shown.
  public var hostNote: String?
  public var hostActionTitle: String?
  public var hostAction: (@MainActor () async -> Void)?
  /// The coordinator version this app was built with; a running coordinator that reports another
  /// version is an upgrade left behind, and `restartCoordinator` (set by the app) replaces it.
  public var expectedCoordinatorVersion: String?
  public var restartCoordinator: (@MainActor () async -> Void)?

  /// The hub user this device is signed in as; nil reads "Not signed in".
  public var account: WorkspaceAccount?
  /// Whether this Mac is joined to a hub, and where its relay link stands, from the last `hub.status`.
  /// The "Remote access" page reads them; the phone has no such status.
  public private(set) var hubJoined = false
  public private(set) var hubLink: HubLinkStatus?
  /// How often the Mac's window asks the coordinator for its hub status while it is open.
  static let hubStatusInterval: Duration = .seconds(30)
  /// Why the hub is turning this account away, as the coordinator last reported it (`hub.status`).
  public private(set) var hubRefusal: HubRefusal?
  /// The Mac's "Keep the Mac awake" preference (on until set off), from `settings.read`.
  public private(set) var keepAwake = true
  /// `.host` when the app around the model owns the account (the phone); `refreshAccount()` then
  /// leaves it alone and `logOut()` calls `hostLogOut`.
  public var accountSource: AccountSource = .coordinator
  public var hostLogOut: (@MainActor () async -> Void)?
  /// The host's own account (the phone's `MirrorAccount`, sign-in plan Task 14). With one, a `.host`
  /// model signs in, onboards, logs out, and runs Settings → Account through it, and its root follows
  /// the account as the Mac's does; without one the workspace always shows, as before.
  public var accountHost: (any AccountHost)?

  // MARK: Signing in (sign-in plan, Task 11; the logic is in SignIn/AccountState.swift)

  /// Who is signed in, from `account.status` and then `account.changed`; the root view follows it.
  public internal(set) var accountState: AccountState = .unknown
  /// The last status the coordinator gave, for the org and the display name.
  public internal(set) var accountStatus: AccountStatus.Result?
  /// "The last sign-out could not reach the hub; …", shown until dismissed (`dismissAccountNotice`).
  public internal(set) var accountNotice: String?
  /// The sign-in screen's busy button, failure line, and "Create a new account?" question.
  public internal(set) var signInProgress = SignInProgress()
  /// Onboarding's Continue is out, and the line shown when it failed.
  public internal(set) var onboardingBusy = false
  public internal(set) var onboardingFailure: String?
  /// The flavour's site, Apple flag, and badge; the app sets it (`WorkspaceUI` cannot read `Flavor`).
  public var signInConfiguration: SignInConfiguration = .local
  #if os(macOS)
    var projectMenuStatus = ProjectMenuStatus.unavailable
    var projectSyncRequested = false
    /// Only the in-process hosted coordinator can mint a project status code.
    @ObservationIgnored public var hostedPhoneCode:
      (@Sendable (UUID, String) async throws -> HostedPhoneCode)?
  #endif
  /// Re-evaluate the app's rollout policy when the signed-in account changes.
  public var allowsProtocolExecution: (String?) -> Bool = { _ in false }
  public var allowsProtocolRelay: () -> Bool = { false }
  var macProtocolExecution: Bool { allowsProtocolExecution(accountStatus?.account?.hubURL) }
  /// A fresh connection to the coordinator for commands that must not queue behind others on the
  /// main one (`account.logout`). Nil sends them on the main connection.
  @ObservationIgnored public var sideTransportProvider: TransportProvider?
  /// How long a log-out waits for its side connection's hello before it gives up.
  @ObservationIgnored public var sideReadyTimeout: Duration = .seconds(5)
  /// Bumped by `forgetWorkspace()` whenever the signed-in account ends or changes. A read sent under
  /// an older generation belongs to that account: its answer is dropped, not stored.
  @ObservationIgnored var accountGeneration = 0
  @ObservationIgnored var accountStatusRevision = 0
  /// Routing identities only: never duplicate request payloads, answers or grants here.
  struct PendingRequestTarget: Equatable {
    let threadId: String
    let nativeRequestId: String
    let adapterGeneration: Int
    /// The coordinator holds an answer to it and takes no other (`RuntimeRequest.isAnswerKept`).
    var isAnswerKept: Bool

    init(_ request: RuntimeRequest) {
      threadId = request.threadId
      nativeRequestId = request.nativeRequestId
      adapterGeneration = request.adapterGeneration
      isAnswerKept = request.isAnswerKept
    }

    /// Whether an answer to one is an answer to the other, kept or not.
    func isSameAsk(as other: Self) -> Bool {
      threadId == other.threadId && nativeRequestId == other.nativeRequestId
        && adapterGeneration == other.adapterGeneration
    }
  }
  @ObservationIgnored var pendingRequestTargets: [String: PendingRequestTarget] = [:]
  /// Every issued read and event advances the token: an older reply cannot restore removed targets.
  @ObservationIgnored private var requestTargetRevisions: [String: Int] = [:]
  /// Each blocked thread's pending requests, for its sidebar card, and what a popover reads of the
  /// thread it shows (`WorkspaceModel+Briefs.swift`).
  var briefs: [String: StoredBrief] = [:]
  /// Per thread, bumped where one of its requests opens, resolves or expires, or an answer retires one.
  @ObservationIgnored var briefEpochs: [String: Int] = [:]
  /// The key each brief read in flight was sent at.
  @ObservationIgnored var briefReads: [String: BriefKey] = [:]
  /// The threads whose read in `briefReads` asked for details.
  @ObservationIgnored var detailedBriefReads: Set<String> = []
  /// The key a brief read failed at: not read again until the key changes or the model reconciles.
  @ObservationIgnored var briefFailures: [String: BriefKey] = [:]
  /// A thread covers the phone's list, so no brief is read; the list returning reads what changed.
  @ObservationIgnored var listCovered = false {
    didSet { if oldValue, !listCovered { refreshBriefs() } }
  }
  /// How many popovers show each thread; a thread none shows has no entry.
  @ObservationIgnored var peeks: [String: Int] = [:]
  /// The registration offered after "No passkey for …", until Create account or Cancel.
  @ObservationIgnored var pendingRegistration: PendingRegistration?
  /// The passkey this device made at sign-up, renamed once onboarding names the account.
  @ObservationIgnored var pendingRename: PendingPasskeyRename?
  // MARK: Account settings and log out (sign-in plan, Task 12; SignIn/AccountSettingsView.swift)

  /// The profile menu's "Log out of <org name>?", while it is asked.
  public internal(set) var logOutConfirmation: LogOutConfirmation?
  /// A log-out is out; the menu's Log out does nothing until it answers.
  public internal(set) var logOutInFlight = false
  /// The one line a refused log-out shows, until dismissed.
  public internal(set) var logOutFailure: String?
  public internal(set) var accountDevices: [AccountDevice]?
  public internal(set) var deviceLoadFailed = false
  public internal(set) var deviceOutcome: String?
  var deviceRequest = 0
  var loadingDevices = false
  /// The signed-in account's sign-in methods, from `account.identities`; nil until read.
  public internal(set) var identities: [AccountIdentity]?
  /// An Account page call is out (save the name, add or remove a method).
  public internal(set) var accountSettingsBusy = false
  /// The Account page's one failure line.
  public internal(set) var accountSettingsFailure: String?
  /// "Delete account…": the call is out, and the one line a refusal shows.
  public internal(set) var deleteInFlight = false
  public internal(set) var deleteFailure: String?
  /// A change whose passkey or Apple confirmation was closed or could not open: the page offers to
  /// confirm it with an operator's enrollment code instead (D-151). Never holds the code.
  public internal(set) var stepUpCodeOffer: StepUpChange?
  /// "Add your iPhone": set once after a new account finishes onboarding on the Mac, and by the views.
  public var showAddPhone = false
  /// Bumped when the account leaves `.signedIn`, so an open Settings window closes.
  public internal(set) var settingsCloseRequest = 0
  /// The phone's mirror has no joined Mac left: a notice sits above the still browsable list.
  public var hostDisconnected = false
  /// The hub refused the phone's link until the owner signs in again (the app's banner says so). The
  /// app sets it.
  public var hubLinkRefused = false
  /// The phone's account has never had a Mac (`GET /v1/devices`, read by the host): "Connect your Mac"
  /// replaces the thread list (sign-in plan, Task 15). The host sets it; false until the list is read.
  public var accountHasNoMac = false

  // MARK: The phone's relay (M8c; the logic is in SendState.swift and HostNotice.swift)

  /// The phone's sends, and the Mac's thread starts, by thread id, one per thread, until settled and
  /// shown.
  public internal(set) var pendingSends: [String: PendingSend] = [:]
  /// How many messages this app has sent in each thread in the current account workspace. The transcript
  /// goes back to the end when its thread's count rises, and for no other new turn: another device's turn
  /// leaves a reader who scrolled back where they are (D-254).
  private var ownSendCounts: [String: Int] = [:]

  /// The card's turn ended in view, and no other has the card.
  private func settle(from old: ThreadDetail?) {
    guard let old, let detail, old.thread.id == detail.thread.id,
      let turn = WorkCard.turn(in: old.turns), WorkCard.turn(in: detail.turns) == nil,
      detail.turns.contains(where: { $0.id == turn.id })
    else { return }
    settling = turn.id
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(CardMotion.settles))
      if self?.settling == turn.id { self?.settling = nil }
    }
  }

  /// The thread the palette was asked to delete, until the window it was over takes it and asks.
  var deleteRequest: ConversationThread?

  /// The thread this Mac's message is on its way in, until the coordinator has answered.
  private(set) var sendingThreadId: String?

  /// The reader pressed send in this thread, on the Mac or the phone.
  func countOwnSend(in threadId: String) { ownSendCounts[threadId, default: 0] += 1 }

  public func ownSends(in threadId: String) -> Int { ownSendCounts[threadId] ?? 0 }
  /// A `thread.start` is out, from the Mac or the phone: a second tap starts nothing until its call
  /// returns.
  public internal(set) var isStartingThread = false
  /// What a new thread's page says each time it opens.
  @ObservationIgnored let greeter = Greeter()
  /// The new-thread composer's draft, once made (`newThreadDraft`).
  @ObservationIgnored var newThreadDraftStorage: NewThreadDraft?
  /// The phone's Stop by thread id, and the answers by request id (the phone's and the Mac's), while
  /// they wait or after they failed.
  public internal(set) var stopStates: [String: ControlState] = [:]
  public internal(set) var answerStates: [String: ControlState] = [:]
  /// The phone's answers the Mac took, by request id, until the relay state ends
  /// (`WorkspaceModel+CardAnswers.swift`). Each keeps its request closed.
  var settledAnswers: [String: SettledAnswer] = [:]
  /// Marks each settled answer late, by request id.
  @ObservationIgnored var settledTimers: [String: Task<Void, Never>] = [:]
  /// Bumped by `endRelayState()`: the reply to an answer sent before then leaves no mark.
  @ObservationIgnored var relayGeneration = 0
  /// One line under the background view's header after a refused Stop, by thread; the next Stop there
  /// clears it.
  public internal(set) var backgroundTaskNotes: [String: String] = [:]
  /// The rows a Stop's reply returned, by task id: they win over a read that is older than they are.
  @ObservationIgnored var taskOverlay: [String: BackgroundTask] = [:]
  /// Task id to thread id for each Stop sent and not yet answered: a read shows those rows as stopping.
  @ObservationIgnored var pendingStops: [String: String] = [:]
  /// Thread id to the `tasksSeenAt` last sent for it, kept until its failures are seen to be 0 again.
  @ObservationIgnored var tasksSeenSent: [String: String] = [:]
  /// The last ask to show a thread's background tasks (`showBackground(threadId:)`); the Mac's shell
  /// opens its right panel on a change. Only the palette's command asks.
  public private(set) var backgroundRequest: BackgroundRequest?
  /// The thread whose Background page is pushed over it (the iPhone); nil on the Mac and whenever it is not.
  /// Cleared whenever the selection moves to another value, by a plain open (a notification's or a
  /// widget's) even of the same thread, when the iPhone returns to the list, and with the workspace.
  public internal(set) var backgroundPage: String?
  /// Whether the pending open (`pendingThreadOpen`) was a task notification's: its thread opens with the
  /// Background page pushed.
  private var pendingBackgroundOpen = false
  /// The last ask to scroll the open transcript to a background task's launching step
  /// (`revealInTranscript(_:)`). It is never cleared, so its serial counts on; the transcripts are given it
  /// only until one has answered it (`unansweredReveal`).
  public internal(set) var transcriptReveal: TranscriptReveal?
  /// The newest serial a transcript has answered (`revealed(_:_:)`). Not observed: an answer draws nothing.
  @ObservationIgnored var answeredReveal = 0
  /// Each Mac's presence by device id, from `host.presence`; only `MirrorTransport` emits it.
  public internal(set) var hostPresence: [String: HostPresence] = [:]
  /// Whether the hub has said, over the link there is now, which Macs are online. It says so once right
  /// after the link comes up; until then an empty `hostPresence` means not heard, not no Mac.
  var hostPresenceIsIn = false
  /// Counts the presence events applied, so a snapshot asked for before one does not undo it.
  @ObservationIgnored var presenceEvents = 0
  /// The phone's own hub link, from `host.presence`; nil until reported (always, on the Mac).
  public internal(set) var hubLinkPhase: HubLinkStatus.State?
  /// Bumped when a phase may have changed with time alone, so views reading `hostPhase` redraw.
  var presenceRevision = 0
  /// The clock the send and presence timers sleep on, read with `now`; tests replace both.
  @ObservationIgnored public var clock: any Clock<Duration> = ContinuousClock()
  /// Counts the phone's link coming up, so a lost send's reply can tell it already came back.
  @ObservationIgnored var linkGeneration = 0
  /// Where the latest snapshot left the event stream.
  @ObservationIgnored private(set) var snapshotPosition: (epoch: String, sequence: Int)?
  @ObservationIgnored var sendTimer: Task<Void, Never>?
  @ObservationIgnored var phaseTimer: Task<Void, Never>?

  /// Whether the profile menu offers Log out.
  public var canLogOut: Bool {
    account != nil && (accountSource == .coordinator || accountHost != nil || hostLogOut != nil)
  }

  public var versionMismatch: String? {
    guard let expected = expectedCoordinatorVersion, let running = diagnostics?.coordinator.version,
      running != expected
    else { return nil }
    return "The running coordinator is \(running); this app is \(expected)."
  }

  private let transportProvider: TransportProvider
  var client: WorkspaceClient?
  private var connectTask: Task<Void, Never>?
  /// Connects again after the coordinator's connection closed (`reconnectAfterClose`).
  private var reconnectTask: Task<Void, Never>?
  /// Callers of `settledLink()` waiting for the link to leave `.connecting`.
  @ObservationIgnored private var linkWaiters: [CheckedContinuation<LinkState, Never>] = []
  @ObservationIgnored private var lastComposerChange = Date.distantPast
  // internal for tests
  @ObservationIgnored private(set) var remoteDraftTask: Task<Void, Never>?
  /// Threads whose draft may have changed elsewhere since it was last read. Kept until a read lands, so a
  /// change that met an unanswered save is read once the save is acknowledged.
  @ObservationIgnored private var draftReadsOwed: Set<String> = []
  /// Threads with a `thread.read` already scheduled; further events inside the window join it.
  // internal for tests
  @ObservationIgnored var refetchTasks: [String: Task<Void, Never>] = [:]
  /// The reads of a thread that are out, by the order they were asked for (`WorkspaceModel+ThreadReads.swift`).
  @ObservationIgnored var threadReadsOut: [Int: ThreadReadOut] = [:]
  @ObservationIgnored var threadReadCount = 0
  /// Where this model is in the client's event stream: the last event `observe` took, or the hello's place
  /// before the first, and the epoch those numbers belong to. 0 and nil before the client's hello.
  @ObservationIgnored private(set) var appliedSequence = 0
  @ObservationIgnored private(set) var streamEpoch: String?
  /// How many snapshots are out, and what was said meanwhile, for them.
  @ObservationIgnored var snapshotsOut = 0
  @ObservationIgnored var heardForSnapshots: [(word: HeardWord, sequence: Int)] = []
  /// How many `server.list` are out, what was said of each server meanwhile, and the servers that were removed
  /// (`WorkspaceModel+Servers.swift`).
  @ObservationIgnored var serverListsOut = 0
  @ObservationIgnored var heardForServerLists: [String: LocalServer] = [:]
  @ObservationIgnored var removedServerIds: Set<String> = []
  @ObservationIgnored private var deferredDetailRefresh: String?
  private enum RefetchPhase { case reading, changedDuringRead }
  @ObservationIgnored private var refetchPhase: [String: RefetchPhase] = [:]
  /// Suppress duplicate events and refetches during this viewing only. Another device can mark
  /// the very same turn unread before the owner next opens the thread or returns to this window.
  @ObservationIgnored private var visibleReadTurnId: String?
  /// Threads the owner marked unread while open; they stay unread until the thread is opened again
  /// or a new reply finishes.
  @ObservationIgnored private var unreadHold: Set<String> = []
  /// Threads deleted here or elsewhere: nothing about them is shown again, whatever arrives later.
  @ObservationIgnored private(set) var deletedThreadIds: Set<String> = []

  /// Speaks to VoiceOver (`Announcement`); tests replace it to hear what would be said.
  @ObservationIgnored var announce: @MainActor (String) -> Void = { Announcement.post($0) }
  /// The keys of what has been announced, so a repeated event is heard once.
  @ObservationIgnored var announced: Set<String> = []

  public init(
    transportProvider: @escaping TransportProvider, accountSource: AccountSource = .coordinator,
    preferences: any LocalPreferences = InMemoryPreferences(),
    streams: MessageStreamStore = MessageStreamStore()
  ) {
    self.transportProvider = transportProvider
    self.accountSource = accountSource
    self.preferences = preferences
    inUse = InUseRecorder(preferences: preferences)
    self.streams = streams
    streams.onEndBurst = { [inUse] in inUse.endBurst(characters: $0) }
    streams.onShown = { [weak self] in
      guard let self else { return }
      self.inUse.textShown(threadId: self.detail?.thread.id)
    }
  }

  /// Unarchived threads under the connection filter: approve, reply, failed, finished, working, and
  /// quiet, pinned first and then newest activity first inside each (`Attention.ordered`).
  public var orderedThreads: [ConversationThread] { Attention.ordered(filtered(archived: false)) }

  /// The selected thread and its hold, as the list ranks rows by them.
  var listSelection: ListLayout.Selection? {
    selectedThreadId.map { ListLayout.Selection(threadId: $0, held: selectionHold) }
  }

  /// Keeps `selectionHold` the most urgent state the selected thread has had since it was selected;
  /// `restart` (a new selection, or none) releases the old hold first. Releasing a hold moves rows but
  /// changes no thread's state, so the arrival tracker is not told and nothing traces.
  private func holdSelectedState(restart: Bool = false) {
    var hold = restart ? nil : selectionHold
    if !isDetailColumnShown {
      hold = nil
    } else if let id = selectedThreadId, let thread = threads.first(where: { $0.id == id }) {
      // An archived thread is out of the live list: its hold ends, and starts again if it comes back.
      hold = thread.archived ? nil : min(hold ?? state(of: thread), state(of: thread))
    }
    if hold != selectionHold { selectionHold = hold }
  }

  /// Takes the card hold whenever the selected thread is a card, on a new selection and on every change
  /// to the list; `restart` (a new selection, or none, or a change of width) releases the old hold first.
  /// Only a change of selection, hiding the card (`releaseHeldCard`) or turning compact releases it, so a
  /// failure that lands on the selected thread while the window is inactive keeps its card once the owner
  /// comes back and reads it. At a compact width (`tabsEnabled`) nothing is held: the thread covers the
  /// list, so its card cannot leave from under the finger.
  private func holdSelectedCard(restart: Bool = false) {
    var held = restart ? nil : heldCardThreadId
    if held == nil, !tabsEnabled, let id = selectedThreadId,
      let thread = threads.first(where: { $0.id == id }),
      SidebarLayout.isCard(thread, dismissed: dismissedCardIds, heldCard: nil)
    {
      held = id
    }
    if held != heldCardThreadId { heldCardThreadId = held }
  }

  /// Releases the card hold on the thread, if it holds that one: the owner hid its card.
  func releaseHeldCard(_ threadId: String) {
    if heldCardThreadId == threadId { heldCardThreadId = nil }
  }

  /// Ends the thread's arrival now: hiding its card is the owner's own action, so no light laps the row
  /// it becomes.
  func endArrival(_ threadId: String) {
    arrivals.end(threadId)
  }

  public func state(of thread: ConversationThread) -> ThreadState { Attention.state(of: thread) }

  private func filtered(archived: Bool) -> [ConversationThread] {
    threads.filter { $0.archived == archived }
      .filter { connectionFilter == nil || $0.connectionId == connectionFilter }
  }

  /// One line under a thread's title saying why it sits where it does. Approve and reply threads name
  /// the request kind when the thread is open (the list's `activity` only counts requests). `timed` false
  /// leaves out when a turn failed or ended.
  public func reasonLine(for thread: ConversationThread, timed: Bool = true) -> String {
    let state = Attention.state(of: thread)
    switch state {
    case .approve, .reply:
      let pending = detail.flatMap { $0.thread.id == thread.id ? $0.requests : nil }?
        .filter { $0.state == .pending }.min { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
      switch pending?.kind {
      case .commandApproval?, .fileChangeApproval?, .toolPermission?: return "Waiting for your approval"
      case .userQuestion?, .elicitation?: return "Has a question for you"
      // The kind is known only for the open thread; another approve thread still says approval.
      case .unknown?, nil: return state == .approve ? "Waiting for your approval" : "Waiting for your input"
      }
    case .failed, .finished:
      let when = timed ? relative(thread.activity?.lastActivityAt) : ""
      // Failed, read or not; a finished turn was stopped or replied.
      let word =
        state == .failed ? "Failed" : thread.activity?.latestTurnOutcome == .cancelled ? "Stopped" : "Replied"
      return when.isEmpty ? word : "\(word) \(when)"
    case .working:
      // The phone does not call a turn on an offline Mac working; its state stays as synced.
      return activeTurnLabel(for: thread) ?? "Working"
    case .quiet:
      if let activity = thread.activity, activity.latestTurnId != nil || activity.hasMessagesWithoutTurn {
        return "Read"
      }
      return "No messages yet"
    }
  }

  private func relative(_ timestamp: String?) -> String {
    BackgroundTaskTileModel.relative(timestamp, now: now())
  }

  /// Sidebar state for one thread: the connection's availability wins over an idle thread, and a
  /// non-terminal turn wins over both (spec 3.1 indicators).
  public func threadState(_ thread: ConversationThread) -> ThreadRowState {
    if let turn = activeTurns[thread.id] {
      switch turn.status {
      case .submitting, .running: return .running
      case .waitingForUser: return .waiting
      case .stopping: return .stopping
      case .reconciling: return .unknown
      case .terminal: break
      }
    }
    switch connection(id: thread.connectionId)?.status {
    case .offline?, .connecting?: return .reconnecting
    case .error?, .incompatible?: return .error
    default: return .idle
    }
  }

  public func connection(id: String) -> Connection? { connections.first { $0.id == id } }

  /// The connections Settings lists and checks. A removed project's are disabled (D-231): they are kept
  /// for their threads, and there is nothing to set up or check on them.
  public var enabledConnections: [Connection] { connections.filter(\.enabled) }

  /// Connections that can start a thread right now.
  public var conversationReadyConnections: [Connection] {
    connections.filter {
      ($0.enabled && $0.status == .ready && $0.kind.usesHarnessControls) || canUseProtocol($0)
    }
  }

  public func connect() {
    threadOpenTask?.cancel()
    threadOpenTask = nil
    connectTask?.cancel()
    link = .connecting
    linkMessage = nil
    connectTask = Task { [transportProvider] in
      do {
        // Replaced before it began: the provider is not asked (the phone's host keeps the newest
        // transport it made, which must be the newer connect's).
        if Task.isCancelled { return }
        let transport = try await transportProvider()
        // A connect replaced by a newer one (`reconnect()`) leaves the link to it.
        if Task.isCancelled {
          await transport.close()
          return
        }
        let client = WorkspaceClient(transport: transport)
        self.client = client
        // Numbers of the old stream say nothing of the new one. Forgotten here and not at the hello: a read or
        // a page can be asked for through this client before its hello, and is then placed before all of it.
        heardForSnapshots = []
        streamEpoch = nil
        appliedSequence = 0
        liveRows = LiveRows()
        forgetPagePlaces()
        inUse.watch(client)
        let hello = try await client.ready()
        // From the hello, not from `covered`: a reconnect reads the open thread before `observe` begins.
        // A connect replaced while it waited must not renumber the newer one.
        if self.client === client {
          streamEpoch = hello.epoch
          appliedSequence = hello.sequence
        }
        // Subscribed before the first snapshot, so nothing emitted after it is lost (presence
        // included); the events the snapshot already covers are skipped in `observe`.
        let events = await client.events()
        // So is the repair's signal: a gap found while that snapshot is out waits for `observe`.
        let desync = await client.desync()
        // Who is signed in comes first: nothing of a store is read, or shown, before it is known.
        try await readAccountState(client)
        try Task.checkCancellation()
        guard self.client === client else { return }
        if showsStore {
          try await refreshSnapshot(settingsFirst: true)
          await refreshAccount()
        }
        let covered = snapshotPosition ?? (hello.epoch, hello.sequence)
        try Task.checkCancellation()
        link = .ready
        settleLink()
        // Not awaited: a slow `thread.read` must not hold up `observe` (events, desync handling).
        openRequestedThread()
        await observe(client, events: events, desync: desync, covered: covered)
      } catch {
        guard !Task.isCancelled else { return }
        link = .unavailable
        linkMessage = Self.describe(error)
        settleLink()
      }
    }
  }

  /// The link once `connect()` has settled: `.ready` after the first snapshot is in, or `.unavailable`
  /// with `linkMessage` saying why. Returns at once when the link is not `.connecting`.
  public func settledLink() async -> LinkState {
    if link != .connecting { return link }
    return await withCheckedContinuation { linkWaiters.append($0) }
  }

  private func settleLink() {
    let waiters = linkWaiters
    linkWaiters = []
    for waiter in waiters { waiter.resume(returning: link) }
  }

  /// The waits before each attempt to connect again after the coordinator's connection closed; the
  /// last repeats until one succeeds, the owner presses Retry, or the model disconnects.
  static let reconnectDelays: [Duration] = [.milliseconds(250), .seconds(1), .seconds(2), .seconds(5)]

  /// Connect again on a fresh transport, closing the old client once the new connection takes over.
  /// The root does not pass through "unavailable" on the way (the phone, after its account changed).
  func reconnect() {
    let old = client
    client = nil
    connect()
    Task { await old?.close() }
  }

  /// Whether the store is read: someone is signed in, or a host that owns no sign-in shows it always.
  var showsStore: Bool { (accountSource == .host && accountHost == nil) || accountState == .signedIn }

  public func disconnect() async {
    #if os(macOS)
      importBrowser?.disconnect()
    #endif
    threadOpenTask?.cancel()
    threadOpenTask = nil
    reconnectTask?.cancel()
    reconnectTask = nil
    connectTask?.cancel()
    await client?.close()
    client = nil
    endRelayState()
    link = .unavailable
    settleLink()
  }

  /// Open a notification or widget's thread after the link is ready. A new thread may reach the
  /// phone's mirror after its notification, so missing phone reads wait briefly for sync to catch up.
  /// `background` is a task notification's open: the thread opens with its Background page pushed.
  public func requestOpenThread(_ id: String, background: Bool = false) {
    detailRequest += 1
    stopThreadOpen()
    lastError = nil
    pendingThreadOpen = id
    pendingBackgroundOpen = background
    openRequestedThread()
  }

  /// Back while a notification's thread is still syncing cancels that open, rather than letting a
  /// late read or timeout change the screen the owner chose.
  public func cancelThreadOpen() {
    guard let id = pendingThreadOpen else { return }
    stopThreadOpen()
    dropSelection(of: id)
  }

  func stopThreadOpen(keepingTabDestination: Bool = false) {
    if !keepingTabDestination { tabDestination = nil }
    navigationGeneration += 1
    threadOpenTask?.cancel()
    threadOpenTask = nil
    pendingThreadOpen = nil
    pendingBackgroundOpen = false
  }

  private func openRequestedThread() {
    guard link == .ready, let id = pendingThreadOpen else { return }
    threadOpenTask?.cancel()
    let clock: any Clock<Duration> = self.clock
    openRequestedThread(id: id, clock: clock)
  }

  private func openRequestedThread<C: Clock<Duration>>(id: String, clock: C) {
    let generation = accountGeneration
    threadOpenTask = Task { [weak self] in
      guard let self else { return }
      if let current = detail, current.thread.id != id { await saveDraft(threadId: current.thread.id) }
      guard !Task.isCancelled, pendingThreadOpen == id, generation == accountGeneration else { return }
      editingEnvironmentId = nil
      selectedThreadId = id
      unreadHold.remove(id)
      let deadline = clock.now.advanced(by: Self.threadOpenWait)
      while !Task.isCancelled, pendingThreadOpen == id, generation == accountGeneration {
        if await loadDetail(id: id) {
          guard !Task.isCancelled, pendingThreadOpen == id, generation == accountGeneration else { return }
          let background = pendingBackgroundOpen
          pendingThreadOpen = nil
          pendingBackgroundOpen = false
          threadOpenTask = nil
          openTab(id, from: .explicit)
          // A plain open shows the transcript, so it drops a page already up over this same thread.
          backgroundPage = background ? id : nil
          await markReadIfNeeded(threadId: id)
          return
        }
        guard !Task.isCancelled, pendingThreadOpen == id, generation == accountGeneration else { return }
        if clock.now >= deadline {
          pendingThreadOpen = nil
          pendingBackgroundOpen = false
          threadOpenTask = nil
          dropSelection(of: id)
          lastError = "This thread is unavailable. Check your connection and try again."
          return
        }
        // Capture an absolute wake-up before suspension: a clock advance between the check and
        // registering a relative sleep must not park this request beyond its original deadline.
        let retryAt = min(deadline, clock.now.advanced(by: .milliseconds(250)))
        do { try await clock.sleep(until: retryAt, tolerance: nil) } catch { return }
      }
    }
  }

  /// Asks for the thread's background tasks: the Mac's shell opens its right panel on "tasks". Counted,
  /// so asking twice asks twice.
  public func showBackground(threadId: String) {
    backgroundRequest = BackgroundRequest(threadId: threadId, serial: (backgroundRequest?.serial ?? 0) + 1)
    #if os(iOS)
      openBackgroundPage(threadId: threadId)
    #endif
  }

  /// Moves the iPhone to the thread column (the root view watches `detailRequest`).
  func showDetailColumn() { detailRequest += 1 }

  /// Open Settings, at `page` when given.
  public func openSettings(_ page: SettingsPage? = nil) {
    if let page { settingsPage = page }
    settingsRequest += 1
  }

  /// Ask the coordinator which hub user it has joined as. A failure keeps the account as it was.
  public func refreshAccount() async {
    guard accountSource == .coordinator, accountState == .signedIn, let client else { return }
    let generation = accountGeneration
    guard let status = try? await client.request(HubStatus.self, EmptyParams()),
      generation == accountGeneration
    else { return }
    account = WorkspaceAccount(status: status, profile: accountStatus?.account)
    hubJoined = status.joined
    hubLink = status.link
    hubRefusal = status.refusal.flatMap(HubRefusal.init(rawValue:))
    // A status read never clears the notice: only `account.dismissNotice` does.
    if status.notice != nil { accountNotice = SignInCopy.sessionLeftOpen }
  }

  // MARK: - Remote access (the Mac)

  /// A phone can be paired: the coordinator is up and this Mac has joined a hub.
  public var canPair: Bool { link == .ready && hubJoined }

  /// Read the hub status and the preferences the "Remote access" page shows. A failure keeps what the
  /// page showed.
  public func refreshRemoteAccess() async {
    let generation = accountGeneration
    await refreshAccount()
    guard generation == accountGeneration, let client else { return }
    if let settings = try? await client.request(SettingsRead.self, EmptyParams()),
      generation == accountGeneration
    {
      keepAwake = settings.keepAwake
    }
  }

  /// Turn "Keep the Mac awake" on or off. The value shown follows the coordinator's answer, so a
  /// refusal leaves the old one and sets `lastError`.
  public func setKeepAwake(_ enabled: Bool) async {
    let generation = accountGeneration
    guard
      let settings = await perform({ client in
        try await client.request(
          SettingsUpdate.self, SettingsUpdate.Params(keepAwake: enabled), options: Self.mutation())
      }), generation == accountGeneration
    else { return }
    keepAwake = settings.keepAwake
    await refreshAccount()
  }

  /// Mint a pairing code. The code is returned to the caller and kept nowhere here: it lives in the
  /// pairing sheet's state only while the sheet is open (D-058). Sent without an `operationId`, so the
  /// coordinator has nothing to cache. Throws what the coordinator refused with.
  public func pair() async throws -> HubPair.Result {
    guard let client else { throw WorkspaceError(.endpointUnavailable, "Coordinator is not connected.") }
    return try await client.request(HubPair.self, EmptyParams())
  }

  /// Where the latest code stands; nil when the coordinator could not be asked.
  public func pairStatus() async -> HubPairStatus.Result? {
    guard let client else { return nil }
    return try? await client.request(HubPairStatus.self, EmptyParams())
  }

  /// Unlink the phone (through `hostLogOut`), or on the Mac remove this Mac from the account
  /// (`removeThisMac`). The Mac's profile menu logs out with `requestLogOut` instead.
  public func logOut() async {
    if accountSource == .host {
      _ = await logOut(stopWork: false)
      return
    }
    await removeThisMac()
  }

  /// "Remove this Mac from your account" (Remote access): `hub.leave` revokes this Mac's device at the
  /// hub and signs it out. A failure keeps the account and sets `lastError`.
  public func removeThisMac() async {
    // The sign-out that follows forgets the composer; its text is saved first, as at a log-out.
    await persistDraftNow()
    guard
      await perform({ client in
        try await client.request(HubLeave.self, EmptyParams(), options: Self.mutation())
      }) != nil
    else { return }
    await refreshAccount()
  }

  /// Whether the Settings pages can show: someone is signed in (or the host owns the account). When
  /// it turns false an open Settings window closes (`settingsCloseRequest`) and shows a placeholder.
  public var settingsAvailable: Bool {
    (accountSource == .host && accountHost == nil) || accountState == .signedIn
  }

  /// `settingsFirst` (the connect path only) reads the view settings after the snapshot answers and shows
  /// them before its threads, so the list never draws once with the defaults (D-208's follow-up). Not
  /// before the snapshot: a change another device made before the snapshot's sequence is never replayed
  /// as an event, so an earlier read could keep the settings from before it. Only while connecting:
  /// there nothing else touches the model during the read (`observe` has not started and the link is
  /// not ready), while any other refresh (an event's, a removed server's) must apply its snapshot without
  /// waiting, or a thread made meanwhile would be overwritten by the older list.
  ///
  /// Events go on being applied while the request is out. Only the repair after a gap holds them
  /// (`repairAfterGap`): `listsIn` is called once the snapshot's lists and presence are applied, before the
  /// reads that follow, and not at all when the snapshot is dropped or fails.
  public func refreshSnapshot(settingsFirst: Bool = false, listsIn: () -> Void = {}) async throws {
    guard let client else { return }
    let generation = accountGeneration
    let heardPresence = presenceEvents
    let asked = inUse.snapshotAsked()
    beginSnapshot()
    defer { endSnapshot() }
    var snapshot = try await client.request(EventsSnapshot.self, EmptyParams())
    // An old connection's answer must not replace the new one's lists.
    guard generation == accountGeneration, self.client === client else { return }
    inUse.snapshotAnswered(asked: asked)
    // A read that fails, or that a set overtook, is left to `refreshViewSettings` below, as before.
    var settingsShown = false
    if settingsFirst {
      let settingsChanges = viewSettingsChanges
      let earlySettings = try? await client.request(ViewSettingsGet.self, EmptyParams())
      guard generation == accountGeneration, self.client === client else { return }
      if let earlySettings, viewSettingsSetsOut == 0, settingsChanges == viewSettingsChanges {
        showViewSettings(earlySettings)
        settingsShown = true
      }
    }
    // One taken later was shown while this one was out, and its caller reads the rest.
    if link == .ready, let shown = snapshotPosition, shown.epoch == snapshot.epoch,
      shown.sequence > snapshot.sequence
    {
      return
    }
    snapshotPosition = (snapshot.epoch, snapshot.sequence)
    snapshot = upToDate(snapshot)
    tabsHaveThreads = true
    let filterBefore = connectionFilter
    connections = snapshot.connections
    let listedThreadIds = Set(snapshot.threads.filter { $0.userDeletedAt == nil }.map(\.id))
    for id in Set(threads.map(\.id)).union(requestTargetRevisions.keys) where !listedThreadIds.contains(id) {
      requestTargetRevisions[id, default: 0] += 1
    }
    deferredRenames.removeAll()
    threads = snapshot.threads
    // A thread deleted while its event could not be heard is only missing here.
    streams.documents.keepOnly(threadIds: listedThreadIds)
    // One still being started may not be listed yet.
    inUse.turnsKept(of: listedThreadIds.union(pendingSends.keys))
    pendingRequestTargets = pendingRequestTargets.filter { listedThreadIds.contains($0.value.threadId) }
    // A filter cleared with its connection was rebased on the threads from before this snapshot.
    if arrivalsAwaitSnapshot || connectionFilter != filterBefore {
      arrivals.reset()
      arrivalsAwaitSnapshot = false
    }
    noteThreadList()
    // The open thread went while the link was down: nothing stays selected. A start still settling
    // is kept; its thread may not be in the list yet.
    if let id = selectedThreadId, !threads.contains(where: { $0.id == id }), pendingSends[id] == nil,
      pendingThreadOpen != id
    {
      dropSelection(of: id)
    }
    activeTurns = Dictionary(
      snapshot.activeTurns.map { ($0.threadId, $0) }, uniquingKeysWith: { _, new in new })
    resolvePendingSends(with: snapshot.activeTurns)
    // Events bring all the presence a snapshot holds, so once one was applied since this was asked for, the
    // snapshot can only be behind them. While connecting, this client's events have not been applied yet,
    // so its first snapshot always counts.
    if let presence = snapshot.presence, link != .ready || presenceEvents == heardPresence {
      applyPresence(presence)
    }
    listsIn()
    await refreshServers()
    guard generation == accountGeneration else { return }
    if !settingsShown {
      await refreshViewSettings()
      guard generation == accountGeneration else { return }
    }
    await refreshEnvironments()
    guard generation == accountGeneration else { return }
    // On a ready link the cursor follows the stream by itself. The answer can overtake events that the
    // snapshot counts, and moved on to it the cursor would drop them as duplicates.
    let cursorEpoch = await client.currentCursor.epoch
    if link != .ready || cursorEpoch != snapshot.epoch {
      await client.resetCursor(epoch: snapshot.epoch, sequence: snapshot.sequence)
    }
    // The snapshot cursor covers missed draft events: the thread in the composer, behind another pane too,
    // and the one being opened are owed a read, under the same guards as for a live update.
    for id in [detail?.thread.id, selectedThreadId].compactMap(\.self) { draftReadsOwed.insert(id) }
    if let id = selectedThreadId, detail != nil { await loadDetail(id: id) }
    if generation == accountGeneration, self.client === client, let id = detail?.thread.id,
      draftReadsOwed.contains(id)
    {
      reloadRemoteDraftIfIdle(threadId: id)
    }
    if tabsEnabled, generation == accountGeneration { readNeighbours(neighbourIds) }
    await refreshUsage()
  }

  public func refreshDiagnostics() async {
    guard let client else {
      diagnosticsError = "Coordinator is not connected."
      return
    }
    diagnosticsRequest += 1
    let request = diagnosticsRequest
    diagnosticsLoading = true
    defer {
      if diagnosticsRequest == request { diagnosticsLoading = false }
    }
    do {
      let report = try await client.request(
        DiagnosticsRead.self, EmptyParams(), options: RequestOptions(timeout: .seconds(60)))
      guard diagnosticsRequest == request, self.client === client else { return }
      diagnostics = report
      diagnosticsError = nil
    } catch {
      guard diagnosticsRequest == request, self.client === client else { return }
      diagnosticsError = Self.describe(error)
    }
  }

  // MARK: - Managed servers

  public func server(id: String) -> LocalServer? { servers.first { $0.id == id } }

  private static let serverOperation: Duration = .seconds(150)

  public func addServer(
    projectPath: String, name: String?, mode: LocalServerLaunchMode, envFilePath: String?, port: Int?
  ) async {
    _ = await perform {
      let result = try await $0.request(
        ServerAdd.self,
        ServerAdd.Params(
          projectPath: projectPath, name: name, launchMode: mode, envFilePath: envFilePath, port: port),
        options: Self.mutation(timeout: Self.serverOperation))
      self.show(result.server, isAnswer: true)
      return result.server
    }
  }

  public func startServer(id: String) async {
    _ = await perform {
      let result = try await $0.request(
        ServerStart.self, ServerRef(serverId: id), options: Self.mutation(timeout: Self.serverOperation))
      self.show(result.server, isAnswer: true)
      return result.server
    }
  }

  public func inspectServer(id: String) async {
    _ = await perform {
      let result = try await $0.request(
        ServerInspect.self, ServerRef(serverId: id), options: Self.mutation(timeout: Self.serverOperation))
      self.show(result.server, isAnswer: true)
      return result.server
    }
  }

  public func stopServer(id: String, force: Bool = false) async {
    await lifecycle(ServerStop.self, id: id, force: force, restart: false)
  }

  public func restartServer(id: String, force: Bool = false) async {
    await lifecycle(ServerRestart.self, id: id, force: force, restart: true)
  }

  /// Take a project off this Mac (D-231). The card has confirmed it, running turn and all, so it is
  /// forced; the connections it disables come with the snapshot.
  public func removeServer(id: String) async {
    let removed = await perform {
      try await $0.request(
        ServerRemove.self, ServerLifecycleParams(serverId: id, force: true),
        options: Self.mutation(timeout: Self.serverOperation))
    }
    guard removed != nil else { return }
    forget(serverId: id)
    try? await refreshSnapshot()
  }

  /// What the card asks before removing a project: what goes, what stays, and a running turn if any.
  public func removeConfirmation(for server: LocalServer) -> (title: String, message: String) {
    let routes = Set(connections.filter { $0.localServerId == server.id }.map(\.id))
    let running = threads.contains { routes.contains($0.connectionId) && activeTurns[$0.id] != nil }
    var message =
      "Its server is stopped and its agents are disconnected. Their threads stay and can be read, but not continued. Nothing in the project's folder is changed."
    if running { message += " A running turn will be lost." }
    return ("Remove \"\(server.name)\"?", message)
  }

  private func forget(serverId: String) {
    servers.removeAll { $0.id == serverId }
    removedServerIds.insert(serverId)
    serverLogs[serverId] = nil
    if pendingForceStop?.serverId == serverId { pendingForceStop = nil }
  }

  private func lifecycle<C: WorkspaceCommand>(_ command: C.Type, id: String, force: Bool, restart: Bool) async
  where C.Params == ServerLifecycleParams, C.Result == ServerAdd.Result {
    guard let client else {
      sayNotConnected()
      return
    }
    busy = true
    defer { busy = false }
    do {
      let result = try await client.request(
        command, ServerLifecycleParams(serverId: id, force: force ? true : nil),
        options: Self.mutation(timeout: Self.serverOperation))
      show(result.server, isAnswer: true)
      lastError = nil
    } catch {
      let failure = WorkspaceError.from(error)
      if failure.details?["reason"]?.stringValue == "turn_active" {
        pendingForceStop = (
          id, restart, failure.details?["threadIds"]?.arrayValue?.compactMap(\.stringValue) ?? []
        )
      } else {
        lastError = Self.describe(error)
      }
    }
  }

  public func refreshServerLogs(id: String, lines: Int = 200) async {
    guard let client else { return }
    let previous = serverLogs[id]
    guard
      let result = try? await client.request(
        ServerLogs.self, ServerLogs.Params(serverId: id, lines: lines, afterOffset: previous?.offset))
    else { return }
    if var previous, result.offset >= previous.offset, !result.truncated {
      previous.lines = Array((previous.lines + result.lines).suffix(lines))
      previous.offset = result.offset
      serverLogs[id] = previous
    } else {
      serverLogs[id] = result
    }
  }

  // MARK: - Connections

  @discardableResult
  public func addConnection(
    kind: ConnectionKind, label: String? = nil, executablePath: String? = nil, url: String? = nil,
    route: String? = nil, authReference: String? = nil, serverId: String? = nil
  ) async
    -> Connection?
  {
    await perform {
      let result = try await $0.request(
        ConnectionAdd.self,
        ConnectionAdd.Params(
          kind: kind, label: label, executablePath: executablePath, url: url, route: route,
          authReference: authReference, serverId: serverId),
        options: Self.mutation(timeout: .seconds(60)))
      self.merge(result.connection)
      if result.connection.status != .ready, let message = result.inspection.message {
        self.lastError = message
      }
      return result.connection
    }
  }

  public func inspectConnection(id: String) async {
    _ = await perform {
      let result = try await $0.request(
        ConnectionInspect.self, ConnectionInspect.Params(connectionId: id),
        options: Self.mutation(timeout: .seconds(60)))
      self.merge(result.connection)
      return result.connection
    }
  }

  public func login(connectionId: String) async {
    _ = await perform {
      let result = try await $0.request(
        ConnectionLogin.self, ConnectionLogin.Params(connectionId: connectionId), options: Self.mutation())
      self.pendingLoginURL = URL(string: result.authUrl)
      return result
    }
  }

  // MARK: - Threads

  /// The empty pane is the new-thread composer: keep the open thread's unsent text, select nothing,
  /// start in `environmentId` when given, and put the cursor in the composer's field.
  /// The pane changes first; the text is saved after, so the phone does not wait on the relay to move.
  public func openNewThread(environmentId: String? = nil) async {
    await openNewThread { draft in if let environmentId { draft.selectEnvironment(environmentId) } }
  }

  /// From a "By environment" heading: the composer starts in the group's environment, or with no folder
  /// under "No folder".
  func openNewThread(in group: ListLayout.Group) async {
    await openNewThread { draft in
      if let id = group.environmentId { draft.selectEnvironment(id) } else { draft.selectNoFolder() }
    }
  }

  private func openNewThread(preselect: (NewThreadDraft) -> Void) async {
    stopThreadOpen()
    editingEnvironmentId = nil
    let open = detail?.thread.id
    selectedThreadId = nil
    isLeavingForList = false
    preselect(newThreadDraft)
    newThreadFocusRequest += 1
    detailRequest += 1
    if let open { await saveDraft(threadId: open) }
  }

  public func openThread(id: String, from source: OpenSource = .explicit) async {
    await openThread(id: id, from: source, whilePresented: nil)
  }

  /// A draft write can outlive its window, selection, link or account. Only the initiating
  /// navigation can install the new detail and acknowledge its activity.
  @discardableResult
  func openThread(id: String, from source: OpenSource, whilePresented: (() -> Bool)?) async -> Bool {
    // During an outgoing draft save, keep the pager on the page it just reached.
    let landing = source == .tab && tabDestination == id
    stopThreadOpen(keepingTabDestination: landing)
    let generation = accountGeneration
    let originalClient = client
    let ticket = navigationGeneration
    func current() -> Bool {
      !Task.isCancelled && generation == accountGeneration && client === originalClient
        && (whilePresented?() ?? true) && !deletedThreadIds.contains(id)
    }
    guard current() else { return false }
    let span = inUse.openPressed(threadId: id)
    defer { inUse.openLeft(span, superseded: selectedThreadId != id) }
    // On a retry the selection already moved after a successful draft write,
    // but the previous detail can still be on screen until the read succeeds.
    if let currentDetail = detail, currentDetail.thread.id != id,
      whilePresented == nil || selectedThreadId == currentDetail.thread.id
    {
      let stamp = lastComposerChange
      if whilePresented != nil {
        cancelPendingDraftSave()
        guard await writeDraft(threadId: currentDetail.thread.id, using: client),
          stamp == lastComposerChange
        else { return false }
      } else {
        await saveDraft(threadId: currentDetail.thread.id)
      }
      guard current(), ticket == navigationGeneration else { return false }
      inUse.openReached(.draftSaved, span)
    }
    guard !landing || tabDestination == id else { return false }
    var prepared: PreparedThread?
    if landing, let preparation = tabPreparation, preparation.client === client {
      // Join a slow read only once the pager is idle. Recheck after suspension,
      // including Back or a tab that disappeared without another open.
      let result = await preparation.task.value
      guard current(), ticket == navigationGeneration, tabDestination == id else { return false }
      if preparation.revision == requestTargetRevision(of: id) { prepared = result }
    }
    editingEnvironmentId = nil
    openTab(id, from: source)
    selectedThreadId = id
    let opening = navigationGeneration
    unreadHold.remove(id)
    let loaded = await loadDetail(
      id: id, whilePresented: whilePresented, prepared: prepared, span: span)
    guard loaded, current(), opening == navigationGeneration, selectedThreadId == id,
      whilePresented == nil || detail?.thread.id == id
    else { return false }
    if let at = threads.first(where: { $0.id == id })?.activity?.lastActivityAt,
      acknowledgedActivity[id] != at
    {
      acknowledgedActivity[id] = at
    }
    await markReadIfNeeded(threadId: id)
    return current() && opening == navigationGeneration && selectedThreadId == id
  }

  /// Whether the thread was opened on this device since its latest activity. The open thread counts
  /// while its detail is in front of the owner, so a request arriving on it does not pulse; a selected
  /// thread behind the phone's list or in an inactive window still does.
  public func isAcknowledged(_ thread: ConversationThread) -> Bool {
    if isDetailOnScreen, selectedThreadId == thread.id { return true }
    guard let at = thread.activity?.lastActivityAt else { return false }
    return acknowledgedActivity[thread.id] == at
  }

  /// While the open thread is on screen, records its current activity as seen, so it stays
  /// acknowledged after the owner moves on. Called on every change to the list and when the detail
  /// comes on screen.
  private func acknowledgeOpenThread() {
    guard isDetailOnScreen, let id = selectedThreadId,
      let at = threads.first(where: { $0.id == id })?.activity?.lastActivityAt
    else { return }
    acknowledgedActivity[id] = at
  }

  /// The thread's arrival in the top list while it lasts: its row slides in and its edge is traced.
  public func arrival(for thread: ConversationThread) -> Arrival? {
    arrivals.arrival(for: thread.id, at: now())
  }

  /// Feeds the tracker the states of the list as it now shows (`orderedThreads`, under the filters).
  /// Called once per change to `threads`. `asBaseline` records the list without tracing anything: the
  /// owner's own action (Mark as Unread, a mark-read rollback, unarchiving) or a change to which
  /// threads the filter shows is not an arrival, and another thread's live trace goes on.
  private func noteThreadList(asBaseline: Bool = false) {
    acknowledgeOpenThread()
    let states = Dictionary(
      filtered(archived: false).map { ($0.id, state(of: $0)) }, uniquingKeysWith: { first, _ in first })
    if asBaseline {
      arrivals.record(states, at: now())
    } else {
      _ = arrivals.update(states, at: now())
    }
  }

  /// A filter change shows another list, not a changed one: the tracker starts afresh from it, so
  /// nothing traces now and a thread that changes under the new filter still does.
  private func rebaseArrivals() {
    arrivals.reset()
    noteThreadList()
  }

  /// `span` is the open this read is for, nil when it refreshes the open thread.
  @discardableResult private func loadDetail(
    id: String, whilePresented: (() -> Bool)? = nil, prepared: PreparedThread? = nil,
    span: InUseRecorder.OpenMark? = nil
  ) async -> Bool {
    guard let client else { return true }
    let openInterval = TranscriptSignposts.begin("open")
    defer { openInterval.end() }
    detailLoading = true
    defer { detailLoading = false }
    let generation = accountGeneration
    let opening = navigationGeneration
    func currentRead() -> Bool {
      !Task.isCancelled && generation == accountGeneration && selectedThreadId == id
        && self.client === client && (whilePresented?() ?? true)
        && (whilePresented == nil || opening == navigationGeneration)
    }
    requestTargetRevisions[id, default: 0] += 1
    let requestRevision = requestTargetRevisions[id, default: 0]
    let markerAtStart = actionThread(id: id)?.readTurnId
    let asked = beginThreadRead(of: id)
    defer { endThreadRead(asked) }
    do {
      let mark = inUse.readAsked(threadId: id)
      let ready = prepared?.activate(id: id)
      var read: ThreadRead.Result
      if let ready {
        read = ready.read
      } else {
        let readInterval = TranscriptSignposts.begin("read")
        defer { readInterval.end() }
        read = try await client.request(
          ThreadRead.self, ThreadRead.Params(threadId: id), options: RequestOptions(timeout: .seconds(60)))
        readInterval.end(read.items.count)
      }
      inUse.openReached(.read, span)
      guard currentRead() else { return true }
      // Deleted while this read was out (a refresh can start just before a delete): stay closed.
      guard !deletedThreadIds.contains(id), read.thread.id == id, read.thread.userDeletedAt == nil else {
        return true
      }
      // The saved draft is restored only when switching threads, and before the detail is published
      // so the composer is live only once it is settled. A refresh of the open thread (snapshot,
      // wake, a connection change) keeps whatever is being typed: restoring from disk there would
      // overwrite it, and the save already scheduled would then persist the overwrite.
      if detail?.thread.id != id {
        // From here a change is owed a read of its own: this one may be answered from before it.
        draftReadsOwed.remove(id)
        var failed = false
        let draft: Draft?
        if let ready {
          draft = ready.draft
        } else if whilePresented != nil {
          draft = try await client.request(DraftRead.self, DraftRead.Params(threadId: id)).draft
        } else {
          let answer = try? await client.request(DraftRead.self, DraftRead.Params(threadId: id))
          failed = answer == nil
          draft = answer?.draft
        }
        inUse.openReached(.draftRead, span)
        guard currentRead(), !deletedThreadIds.contains(id) else { return true }
        // Another load of this thread can have opened it during the read: the composer's text stays.
        let opened = detail?.thread.id == id
        if opened || failed || pendingDrafts[id] != nil { draftReadsOwed.insert(id) }
        // The composer turns to another thread: a read of the one before must not land in it.
        remoteDraftTask?.cancel()
        let text = opened ? composerText : pendingDrafts[id]?.text ?? draft?.text ?? ""
        if composerText != text {
          restoringDraft = true
          composerText = text
          restoringDraft = false
        }
      }
      guard !deletedThreadIds.contains(id), read.thread.id == id, read.thread.userDeletedAt == nil else {
        return true
      }
      read = upToDate(read, asked: asked)
      let requests = projectRequests(read, revision: requestRevision)
      let thread = mergingReadMarker(read.thread, markerAtStart: markerAtStart)
      let next = ThreadDetail(
        thread: thread, turns: read.turns, items: read.items, requests: requests,
        backgroundTasks: readBackgroundTasks(read.backgroundTasks, threadId: id), history: read.history)
      // A reload of the open thread mid-reply keeps the text streamed so far: the next delta appends
      // to it, and only a completion or the turn's end ends it, as without the reload.
      keepStreams(from: detail, to: next)
      let before = detail?.thread.id == id ? detail?.turns : nil
      // After the last `await`, so what arrived while the draft was read counts too.
      inUse.readLanded(mark)
      detail = next
      openInterval.end(next.items.count)
      inUse.openPublished(span, items: next.items.count, prepared: ready != nil)
      followHistory(read.history, retrying: true)
      if let before { readHistoryIfATurnEnded(since: before) }
      if draftReadsOwed.contains(id) { reloadRemoteDraftIfIdle(threadId: id) }
      store(thread)
      note(.row(thread), at: read.position?.sequence)
      resolvePendingSends(with: read.turns)
      prunePendingSends()
      let active = read.turns.last { $0.status != .terminal }
      if activeTurns[id] != active { activeTurns[id] = active }
      if lastError != nil || lastFailure != nil { lastError = nil }
    } catch {
      guard currentRead() else { return true }
      if whilePresented != nil { return false }
      if startedThreadMissing(threadId: id, error: error) || deletedThreadIds.contains(id) { return true }
      // A push can precede the phone's first pull of a new thread. Only external phone opens wait;
      // an ordinary read (or a Mac read) keeps its existing not-found behavior.
      if relaysThroughHub, pendingThreadOpen == id, WorkspaceError.from(error).code == .notFound {
        return false
      }
      // Gone (a notification or widget row for a thread deleted since): nothing stays selected.
      if WorkspaceError.from(error).code == .notFound { dropSelection(of: id) }
      lastError = Self.describe(error)
    }
    return true
  }

  public func saveDraft(threadId: String) async {
    _ = await writeDraft(threadId: threadId, using: client)
  }

  private func writeDraft(
    threadId: String, using client: WorkspaceClient?, timeout: Duration = .seconds(30)
  ) async -> Bool {
    guard let edit = pendingDrafts[threadId] else { return true }
    guard let client,
      let saved = try? await client.request(
        DraftSave.self, .init(threadId: threadId, text: edit.text),
        options: Self.mutation(timeout: timeout)
      ).draft,
      saved.threadId == threadId, saved.text == edit.text,
      pendingDrafts[threadId]?.id == edit.id
    else { return false }
    pendingDrafts[threadId] = nil
    if draftReadsOwed.contains(threadId) { reloadRemoteDraftIfIdle(threadId: threadId) }
    return true
  }

  /// Empties the kept draft of a thread that is not open, unless it has become another than `text`.
  func forgetDraft(threadId: String, of text: String) async {
    guard detail?.thread.id != threadId, !deletedThreadIds.contains(threadId),
      pendingDrafts[threadId].map({ $0.text == text }) ?? true
    else { return }
    pendingDrafts[threadId] = DraftEdit(text: "")
    await saveDraft(threadId: threadId)
  }

  /// Save the open thread's draft shortly after typing stops, so a crash or Quit keeps the text.
  private func scheduleDraftSave() {
    draftSaveTask?.cancel()
    guard let threadId = detail?.thread.id else { return }
    let delay = draftSaveDelay
    draftSaveTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, let self, self.detail?.thread.id == threadId else { return }
      await self.saveDraft(threadId: threadId)
      if !Task.isCancelled { self.draftSaveTask = nil }
    }
  }

  /// Drop the debounced draft write; the caller saves the text itself.
  func cancelPendingDraftSave() {
    draftSaveTask?.cancel()
    draftSaveTask = nil
  }

  /// Retry unsaved edits, including a previous thread whose navigation flush failed.
  public func persistDraftNow() async {
    await persistDrafts(using: client)
  }

  func persistDrafts(using client: WorkspaceClient?, timeout: Duration = .seconds(30)) async {
    cancelPendingDraftSave()
    let generation = accountGeneration
    for (id, edit) in pendingDrafts {
      guard generation == accountGeneration else { return }
      if pendingDrafts[id]?.id == edit.id {
        _ = await writeDraft(threadId: id, using: client, timeout: timeout)
      }
    }
  }

  /// Deliberate reconciliation of one thread: unresolved turn, native history, continuity.
  public func reconcileThread(id: String) async {
    let client = self.client
    let generation = accountGeneration
    requestTargetRevisions[id, default: 0] += 1
    let requestRevision = requestTargetRevisions[id, default: 0]
    let mark = inUse.readAsked(threadId: id)
    let asked = beginThreadRead(of: id)
    defer { endThreadRead(asked) }
    let read: ThreadRead.Result? = await perform {
      try await $0.request(
        ThreadReconcile.self, ThreadReconcile.Params(threadId: id),
        options: Self.mutation(timeout: .seconds(60)))
    }
    guard var read, !Task.isCancelled, generation == accountGeneration, self.client === client,
      !deletedThreadIds.contains(id), read.thread.id == id, read.thread.userDeletedAt == nil,
      actionThread(id: id) != nil
    else { return }
    read = upToDate(read, asked: asked)
    let requests = projectRequests(read, revision: requestRevision)
    threads.removeAll { $0.id == read.thread.id }
    threads.insert(read.thread, at: 0)
    noteThreadList()
    if detail?.thread.id == id {
      let next = ThreadDetail(
        thread: read.thread, turns: read.turns, items: read.items, requests: requests,
        backgroundTasks: readBackgroundTasks(read.backgroundTasks, threadId: id), history: read.history)
      keepStreams(from: detail, to: next)
      inUse.readLanded(mark)
      detail = next
    }
    activeTurns[id] = read.turns.last { $0.status != .terminal }
  }

  public func updateThread(id: String, title: String? = nil, pinned: Bool? = nil, archived: Bool? = nil) async
  {
    _ = await perform {
      try await $0.request(
        ThreadUpdate.self,
        ThreadUpdate.Params(threadId: id, title: title, pinned: pinned, archived: archived),
        options: Self.mutation()
      ).thread
    }
  }

  // MARK: - View settings

  public func setArrangement(_ arrangement: ViewSettings.Arrangement) async {
    await setViewSetting(\.arrangement, arrangement, ViewSettingsSet.Params(arrangement: arrangement))
  }

  public func setShowArchived(_ showArchived: Bool) async {
    await setViewSetting(\.showArchived, showArchived, ViewSettingsSet.Params(showArchived: showArchived))
  }

  /// One setting, written optimistically (decision 12): shown at once, then sent with only that field.
  /// The answer's row may predate a later set or a change from elsewhere, so only this field is taken
  /// from it, and only while the field still shows this write's value; the other fields are left to
  /// their own writes and to the events. A refusal puts the old value back on the same terms and says
  /// why on the sidebar's error line.
  private func setViewSetting<Value: Equatable>(
    _ field: WritableKeyPath<ViewSettings, Value>, _ value: Value, _ params: ViewSettingsSet.Params
  ) async {
    let generation = accountGeneration
    let old = viewSettings[keyPath: field]
    var shown = viewSettings
    shown[keyPath: field] = value
    showViewSettings(shown)
    viewSettingsSetsOut += 1
    let stored = await perform {
      try await $0.request(ViewSettingsSet.self, params, options: Self.mutation())
    }
    // The account ended meanwhile: its counters were reset with it, and this answer is nobody's.
    guard generation == accountGeneration else { return }
    viewSettingsSetsOut -= 1
    if viewSettings[keyPath: field] == value {
      var settled = viewSettings
      settled[keyPath: field] = stored?[keyPath: field] ?? old
      showViewSettings(settled)
    }
    // A read answered while this was out and was held back: make it now.
    if viewSettingsSetsOut == 0, viewSettingsReadOwed {
      viewSettingsReadOwed = false
      await refreshViewSettings()
    }
  }

  /// Read the account's view settings, with each snapshot (connect, reconnect, sign-in, desync). A read
  /// that fails keeps what is shown (the defaults, on a first connect) and never holds the list back.
  /// A read that a set or an event overtook is not shown, since its row is older than what they
  /// showed; it is made again (a few times at most), so the fields they did not touch still load. A read
  /// that answers while a set is out waits for the set and is made again then.
  /// After the last try an overtaken read is given up: the next snapshot reads again.
  func refreshViewSettings() async {
    let generation = accountGeneration
    for _ in 0..<Self.viewSettingsReadTries {
      let changes = viewSettingsChanges
      guard let client, let settings = try? await client.request(ViewSettingsGet.self, EmptyParams()),
        generation == accountGeneration
      else { return }
      if viewSettingsSetsOut > 0 {
        viewSettingsReadOwed = true
        return
      }
      if changes == viewSettingsChanges {
        showViewSettings(settings)
        return
      }
    }
  }

  private static let viewSettingsReadTries = 3

  /// A new arrangement, or archived threads shown or hidden, is another list rather than a changed one:
  /// the arrival tracker starts afresh from it, as on a filter change.
  private func showViewSettings(_ settings: ViewSettings) {
    viewSettingsChanges += 1
    guard settings != viewSettings else { return }
    viewSettings = settings
    rebaseArrivals()
  }

  // MARK: - Environments

  public func refreshEnvironments() async {
    let generation = accountGeneration
    guard let client, let list = try? await client.request(EnvironmentList.self, EmptyParams()),
      generation == accountGeneration
    else { return }
    environments = list.environments
    // The form's environment went (deleted here or from the phone, or emptied by a move): show what was there.
    if let editing = editingEnvironmentId, !environments.contains(where: { $0.id == editing }) {
      editingEnvironmentId = nil
    }
    // A thread whose environment went is now under "No folder": regrouped, not arrived.
    noteThreadList(asBaseline: true)
  }

  /// Open the Mac's environment form in the main view; Done (`closeEnvironmentForm`) shows what was there.
  public func openEnvironmentForm(id: String) {
    navigationGeneration += 1
    editingEnvironmentId = id
  }

  public func closeEnvironmentForm() {
    editingEnvironmentId = nil
  }

  /// Save an edit of `environment`, the Mac's form or the phone's sheet. A name alone is a rename (on the
  /// phone written to the mirror at once and queued for the hub, so it works with the Mac offline); a
  /// folder change goes to the Mac with the name in one update, which the Mac validates. The failure is
  /// the caller's to show, never `lastError`.
  func editEnvironment(
    _ environment: WorkEnvironment, name: String, addFolders: [String] = [], removeFolders: [String] = []
  ) async -> Result<WorkEnvironment, WorkspaceError> {
    if addFolders.isEmpty, removeFolders.isEmpty {
      guard name != environment.name else { return .success(environment) }
      return await environmentEdit(.environmentRename) {
        try await $0.request(
          EnvironmentRename.self, EnvironmentRename.Params(environmentId: environment.id, name: name),
          options: $1
        ).environment
      }
    }
    return await environmentEdit(.environmentUpdate) {
      try await $0.request(
        EnvironmentUpdate.self,
        EnvironmentUpdate.Params(
          environmentId: environment.id, name: name == environment.name ? nil : name,
          addFolders: addFolders.isEmpty ? nil : addFolders,
          removeFolders: removeFolders.isEmpty ? nil : removeFolders),
        options: $1
      ).environment
    }
  }

  /// Delete an environment on its Mac (from the phone, through the hub): its threads move to "No folder".
  /// Nil when it went; otherwise why not, for the caller to show.
  @discardableResult
  func deleteEnvironment(id: String) async -> WorkspaceError? {
    guard let client else { return WorkspaceError(.endpointUnavailable, "Coordinator is not connected.") }
    do {
      _ = try await client.request(
        EnvironmentDelete.self, EnvironmentDelete.Params(environmentId: id),
        options: Self.mutation(timeout: Self.relayTimeout(for: .environmentDelete)))
    } catch {
      return WorkspaceError.from(error)
    }
    environments.removeAll { $0.id == id }
    if editingEnvironmentId == id { editingEnvironmentId = nil }
    return nil
  }

  /// One environment command whose failure the caller shows itself; the environment it returns joins the
  /// list until the synced rows (or `environment.changed`) replace it.
  private func environmentEdit(
    _ method: WorkspaceProtocol.Method,
    _ body: (WorkspaceClient, RequestOptions) async throws -> WorkEnvironment
  ) async -> Result<WorkEnvironment, WorkspaceError> {
    guard let client else {
      return .failure(WorkspaceError(.endpointUnavailable, "Coordinator is not connected."))
    }
    do {
      let environment = try await body(client, Self.mutation(timeout: Self.relayTimeout(for: method)))
      merge(environment)
      return .success(environment)
    } catch {
      return .failure(WorkspaceError.from(error))
    }
  }

  func merge(_ environment: WorkEnvironment) {
    if let index = environments.firstIndex(where: { $0.id == environment.id }) {
      environments[index] = environment
    } else {
      environments.append(environment)
    }
  }

  // MARK: - Read state

  /// Mark the thread unread again (spec: context menu on the Mac, swipe on the phone).
  public func markUnread(id: String) async {
    let previous = threads.first { $0.id == id }?.readTurnId
    unreadHold.insert(id)
    if selectedThreadId == id { visibleReadTurnId = nil }
    setReadTurn(threadId: id, turnId: nil, ownAction: true)
    let result: ConversationThread? = await perform {
      try await $0.request(
        ThreadMarkRead.self, ThreadMarkRead.Params(threadId: id, turnId: nil), options: Self.mutation()
      ).thread
    }
    if let result {
      store(result)
    } else {
      unreadHold.remove(id)
      setReadTurn(threadId: id, turnId: previous, ownAction: true)
    }
  }

  /// When the open thread's latest turn is finished and is not the one marked read, mark it read:
  /// once per turn while it stays visible. Nothing is sent for a turn still running, and
  /// nothing while the thread is not on screen (spec "Read state": the reply must be seen); the
  /// detail stays loaded behind the iPhone's list and the Mac's inactive window, so loaded is not seen.
  private func markReadIfNeeded(threadId: String) async {
    guard isDetailOnScreen, selectedThreadId == threadId else { return }
    guard let detail, detail.thread.id == threadId, !unreadHold.contains(threadId) else { return }
    guard let latest = detail.turns.max(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }),
      latest.status == .terminal
    else { return }
    let readTurnId = threads.first { $0.id == threadId }?.readTurnId ?? detail.thread.readTurnId
    guard visibleReadTurnId != latest.id, let client else { return }
    visibleReadTurnId = latest.id
    guard readTurnId != latest.id else { return }
    setReadTurn(threadId: threadId, turnId: latest.id)
    do {
      let result = try await client.request(
        ThreadMarkRead.self, ThreadMarkRead.Params(threadId: threadId, turnId: latest.id),
        options: Self.mutation())
      store(result.thread)
    } catch {
      // Not sent after all: the dot comes back and a later open may try again.
      if selectedThreadId == threadId, visibleReadTurnId == latest.id { visibleReadTurnId = nil }
      if threads.first(where: { $0.id == threadId })?.readTurnId == latest.id {
        setReadTurn(threadId: threadId, turnId: readTurnId, ownAction: true)
      }
    }
  }

  /// Set the read marker on the list row and the open detail at once, so the row's state changes
  /// before the coordinator has answered. `ownAction` (Mark as Unread and the rollbacks) moves the row
  /// without tracing it.
  private func setReadTurn(threadId: String, turnId: String?, ownAction: Bool = false) {
    if let index = threads.firstIndex(where: { $0.id == threadId }) {
      threads[index].readTurnId = turnId
      noteThreadList(asBaseline: ownAction)
    }
    if detail?.thread.id == threadId { detail?.thread.readTurnId = turnId }
  }

  /// A detail load and a refresh can overlap. When a snapshot still has the marker it started
  /// with, keep a read or unread change that arrived while the request was in flight.
  private func mergingReadMarker(_ snapshot: ConversationThread, markerAtStart: String?) -> ConversationThread
  {
    guard snapshot.readTurnId == markerAtStart, let current = actionThread(id: snapshot.id) else {
      return snapshot
    }
    var thread = snapshot
    thread.readTurnId = current.readTurnId
    return thread
  }

  /// Put a fresher copy of a thread into the list (and the open detail), keeping the `activity` and
  /// owner name an event payload may lack.
  func store(_ thread: ConversationThread) {
    deferredRenames[thread.id] = nil
    if thread.userDeletedAt != nil || deletedThreadIds.contains(thread.id) {
      return forget(threadId: thread.id)
    }
    var fresh = thread
    // Archiving or unarchiving moves a thread into or out of a list; it does not arrive.
    var moved = false
    if let index = threads.firstIndex(where: { $0.id == thread.id }) {
      fresh = fresh.filled(from: threads[index])
      moved = threads[index].archived != fresh.archived
      if threads[index] == fresh {
        if detail?.thread.id == thread.id, detail?.thread != fresh { detail?.thread = fresh }
        return
      }
      if let destination = tabDestination, fresh.id != selectedThreadId, fresh.id != destination,
        fresh.title != threads[index].title
      {
        var renamed = threads[index]
        renamed.title = fresh.title
        renamed.updatedAt = fresh.updatedAt
        if renamed == fresh {
          deferredRenames[fresh.id] = (threads[index], fresh)
          return
        }
      }
      threads[index] = fresh
    } else {
      threads.append(fresh)
    }
    noteThreadList(asBaseline: moved)
    if detail?.thread.id == thread.id { detail?.thread = fresh }
  }

  /// Drop a deleted thread everywhere: the list, its running turn and send state, and the open detail,
  /// whose unsent text is discarded rather than saved or sent.
  func forget(threadId: String) {
    if pendingThreadOpen == threadId { stopThreadOpen() }
    pendingDrafts[threadId] = nil
    draftReadsOwed.remove(threadId)
    deletedThreadIds.insert(threadId)
    // Before the list changes: a pending send keeps its thread's tab (`syncTabs`), so cleared later the
    // shown tab would not give way to its neighbour.
    pendingSends[threadId] = nil
    inUse.turnsForgotten(of: threadId)
    threads.removeAll { $0.id == threadId }
    noteThreadList()
    activeTurns[threadId] = nil
    pendingRequestTargets = pendingRequestTargets.filter { $0.value.threadId != threadId }
    requestTargetRevisions[threadId, default: 0] += 1
    stopStates[threadId] = nil
    backgroundTaskNotes[threadId] = nil
    tasksSeenSent[threadId] = nil
    taskOverlay = taskOverlay.filter { $0.value.threadId != threadId }
    pendingStops = pendingStops.filter { $0.value != threadId }
    refetchTasks.removeValue(forKey: threadId)?.cancel()
    refetchPhase[threadId] = nil
    unreadHold.remove(threadId)
    neighbourDetails[threadId] = nil
    if detail?.thread.id == threadId {
      draftSaveTask?.cancel()
      draftSaveTask = nil
      detail = nil
      streams.reset()
      restoringDraft = true
      composerText = ""
      restoringDraft = false
    }
    streams.documents.forget(threadId: threadId)
    dropSelection(of: threadId)
  }

  /// The selected thread is gone: select nothing, and send the iPhone back to the list.
  private func dropSelection(of threadId: String) {
    guard selectedThreadId == threadId else { return }
    if let landing = tabLanding(afterLosing: threadId) {
      selectedThreadId = landing
      let generation = accountGeneration
      Task {
        // Opened only if nothing else was chosen meanwhile, in the same account.
        guard generation == accountGeneration, selectedThreadId == landing else { return }
        await openThread(id: landing, from: .tab)
      }
      return
    }
    selectedThreadId = nil
    isLeavingForList = true
    sidebarRequest += 1
  }

  // MARK: - Keeping rows current

  /// Changes the open thread's task rows when `threadId` is the open thread.
  func patchBackgroundTasks(of threadId: String, _ change: ([BackgroundTask]) -> [BackgroundTask]) {
    guard var current = detail, current.thread.id == threadId else { return }
    current.backgroundTasks = change(current.backgroundTasks)
    detail = current
  }

  /// Changes the open thread's items when `threadId` is the open thread.
  func patchItems(of threadId: String, _ change: ([DisplayItem]) -> [DisplayItem]) {
    guard var current = detail, current.thread.id == threadId else { return }
    current.items = change(current.items)
    detail = current
  }

  /// Re-read one thread shortly after an event about it, so its `activity` (and the open thread's
  /// turns and requests) are current. The first event opens a window; the rest join its one read.
  func scheduleRefetch(threadId: String) {
    if refetchTasks[threadId] != nil {
      // Events before the read starts share it. Events during a read need
      // one more pass, even if the last update arrived just before it ended.
      if refetchPhase[threadId] != nil { refetchPhase[threadId] = .changedDuringRead }
      return
    }
    let delay = refetchDelay
    refetchTasks[threadId] = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled, let self else { return }
      self.refetchPhase[threadId] = .reading
      await self.refetch(threadId: threadId)
      guard !Task.isCancelled else { return }
      self.refetchTasks[threadId] = nil
      if self.refetchPhase.removeValue(forKey: threadId) == .changedDuringRead {
        self.scheduleRefetch(threadId: threadId)
      }
    }
  }

  private func refetch(threadId: String) async {
    let generation = accountGeneration
    let neighbourSerial = beginNeighbourRead()
    requestTargetRevisions[threadId, default: 0] += 1
    let requestRevision = requestTargetRevisions[threadId, default: 0]
    // A thread that is not the open one is peeked: on the phone an ordinary read would move the relay
    // watch (and the live overlay) off the open thread.
    let markerAtStart = actionThread(id: threadId)?.readTurnId
    guard let client else { return }
    let peek = threadId != selectedThreadId || (tabsEnabled && !isDetailColumnShown)
    if peek && threadId == selectedThreadId { deferredDetailRefresh = threadId }
    let preview = peek && tabs.onScreen && isDetailColumnShown && neighbourIds.contains(threadId)
    // A peek never lands in the open thread, so it is not counted.
    let mark = inUse.readAsked(threadId: threadId)
    let asked = beginThreadRead(of: threadId)
    defer { endThreadRead(asked) }
    var read: ThreadRead.Result
    do {
      if peek {
        let scope = ThreadPeek(
          itemLimit: preview ? Self.previewItemLimit : 0, pendingOperationId: pendingSends[threadId]?.id)
        read = try await client.peekThread(id: threadId, scope: scope)
      } else {
        let readInterval = TranscriptSignposts.begin("read")
        defer { readInterval.end() }
        read = try await client.request(
          ThreadRead.self, .init(threadId: threadId), options: RequestOptions(timeout: .seconds(60)))
        readInterval.end(read.items.count)
      }
    } catch { return }
    guard !Task.isCancelled, generation == accountGeneration, self.client === client,
      !deletedThreadIds.contains(threadId), read.thread.id == threadId, read.thread.userDeletedAt == nil,
      actionThread(id: threadId) != nil
    else { return }
    // Navigation started its own load. A late summary must never replace
    // a live transcript, a newly mounted preview, or the latest request targets.
    if peek && selectedThreadId == threadId && isDetailColumnShown {
      if requestTargetRevision(of: threadId) == requestRevision { scheduleRefetch(threadId: threadId) }
      return
    }
    // A peek's turns are only some of the thread's, and none is shown as the open thread's.
    if !peek { read = upToDate(read, asked: asked) }
    let requests = projectRequests(read, revision: requestRevision)
    let thread = mergingReadMarker(read.thread, markerAtStart: markerAtStart)
    if preview && neighbourIds.contains(threadId) {
      showNeighbour(
        ThreadDetail(
          thread: thread, turns: read.turns, items: read.items, requests: requests,
          backgroundTasks: ThreadDetail.ordered(read.backgroundTasks), history: read.history),
        for: threadId, serial: neighbourSerial)
    }
    if !peek, var current = detail, current.thread.id == threadId, selectedThreadId == threadId {
      let before = current.turns
      current.turns = read.turns
      current.items = read.items
      current.history = read.history
      current.requests = requests
      current.backgroundTasks = readBackgroundTasks(read.backgroundTasks, threadId: threadId)
      // No turn runs any more: a stream whose `turn.finished` never arrived does not stay live. A
      // read issued before the running turn was known lacks it, and says nothing about it.
      if current.activeTurn == nil, !predatesRunningTurn(threadId, turns: read.turns) {
        streams.turnFinished()
      }
      inUse.readLanded(mark)
      detail = current
      followHistory(read.history, retrying: false)
      readHistoryIfATurnEnded(since: before)
      activeTurns[threadId] = read.turns.last { $0.status != .terminal }
      prunePendingSends()
    }
    resolvePendingSends(with: read.turns)
    store(thread)
    note(.row(thread), at: read.position?.sequence)
    if !peek { await markReadIfNeeded(threadId: threadId) }
  }

  /// A single change can be the last one the hub sends. Defer the read until typing stops
  /// instead of dropping that change. A later keystroke or newer notification supersedes it, and a read
  /// that cannot be made or shown now stays owed. Another pane over the thread does not stop it: the
  /// composer is still this thread's.
  private func reloadRemoteDraftIfIdle(threadId: String) {
    draftReadsOwed.insert(threadId)
    guard let client, detail?.thread.id == threadId else { return }
    remoteDraftTask?.cancel()
    let generation = accountGeneration
    let delay = Self.remoteDraftIdle - max(0, now().timeIntervalSince(lastComposerChange))
    let idle = delay > 0 ? sleeper(.seconds(delay)) : nil
    remoteDraftTask = Task { [weak self] in
      try? await idle?()
      guard !Task.isCancelled, let self, self.client === client,
        self.accountGeneration == generation, self.detail?.thread.id == threadId,
        self.pendingDrafts[threadId] == nil,
        let read = try? await client.request(DraftRead.self, DraftRead.Params(threadId: threadId)),
        !Task.isCancelled, self.client === client, self.accountGeneration == generation,
        self.detail?.thread.id == threadId
      else { return }
      self.draftReadsOwed.remove(threadId)
      guard let draft = read.draft, draft.threadId == threadId, self.composerText != draft.text else {
        return
      }
      self.restoringDraft = true
      self.composerText = draft.text
      self.restoringDraft = false
      if !draft.text.isEmpty { self.draftRole.putBack() }
    }
  }

  // MARK: - Turns and requests

  /// `allowRestart` is the owner's consent to restart Claude Code for this send, after a refusal that
  /// asked for it (`restart_required`).
  public func send(allowRestart: Bool = false) async {
    guard let detail, runtimeUnavailableReason(for: detail.thread) == nil else { return }
    // The phone: through the hub, with the send's state kept until the Mac's answer (SendState.swift).
    if relaysThroughHub {
      await relaySend(threadId: detail.thread.id, allowRestart: allowRestart)
      return
    }
    let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    let span = UUID().uuidString
    inUse.sendPressed(
      span, threadId: detail.thread.id, kind: connection(id: detail.thread.connectionId)?.kind)
    let generation = accountGeneration
    composerText = ""
    countOwnSend(in: detail.thread.id)
    sendingThreadId = detail.thread.id
    defer { if sendingThreadId == detail.thread.id { sendingThreadId = nil } }
    let sent: TurnSend.Result? = await perform {
      try await $0.request(
        TurnSend.self,
        TurnSend.Params(
          threadId: detail.thread.id, text: text, allowRestart: allowRestart ? true : nil),
        options: Self.mutation(timeout: .seconds(90)))
    }
    if let sent {
      inUse.sendAccepted(span, turnId: sent.turn.id, joined: sent.itemId != nil)
    } else {
      inUse.sendRefused(span)
    }
    // A refusal can already have a terminal turn (for example, a stopped B4 endpoint). Keep the
    // input for deliberate recovery even when no active turn remains; never overwrite newer text.
    if sent == nil, generation == accountGeneration,
      selectedThreadId == detail.thread.id, self.detail?.thread.id == detail.thread.id,
      !deletedThreadIds.contains(detail.thread.id), composerText.isEmpty
    {
      composerText = text
      draftRole.putBack()
    }
  }

  public func stop() async {
    guard let detail, canStop(detail.thread) else { return }
    if relaysThroughHub {
      await relayStop(threadId: detail.thread.id)
      return
    }
    let threadId = detail.thread.id
    let generation = accountGeneration
    let target: String?
    if connection(id: detail.thread.connectionId)?.kind == .agentProtocol {
      guard let active = detail.activeTurn else { return }
      target = active.id
    } else {
      target = nil
    }
    let result = await perform {
      try await $0.request(
        TurnInterrupt.self, TurnInterrupt.Params(threadId: threadId, expectedTurnId: target),
        options: Self.mutation()
      ).turn
    }
    // Completion can beat Stop. Refresh the actual outcome without retrying the interruption.
    if let target, let result, result.id == target, result.status == .terminal,
      generation == accountGeneration, selectedThreadId == threadId, self.detail?.activeTurn?.id == target
    {
      await loadDetail(id: threadId)
    }
  }

  // MARK: - Lifecycle (spec 10.3)

  /// What the coordinator is running now, for the Quit choice. Nil when the coordinator is unreachable.
  public func activeWork(timeout: Duration = .seconds(10)) async -> WorkspaceActiveWork.Result? {
    guard let client else { return nil }
    return try? await client.request(
      WorkspaceActiveWork.self, EmptyParams(), options: RequestOptions(timeout: timeout))
  }

  /// Stop owned local work (local turns, owned servers); remote runs are detached, not cancelled.
  public func stopLocalWork() async -> WorkspaceStopLocalWork.Result? {
    await perform {
      try await $0.request(
        WorkspaceStopLocalWork.self, EmptyParams(), options: Self.mutation(timeout: .seconds(90)))
    }
  }

  /// After the Mac wakes: fresh snapshot, then ask every runtime about every unresolved turn. Nothing
  /// is re-sent.
  public func reconcileAfter(_ reason: String) async {
    guard showsStore else { return }
    briefFailures = [:]
    defer { refreshBriefs() }
    try? await refreshSnapshot()
    guard let client else { return }
    _ = try? await client.request(
      WorkspaceReconcile.self, WorkspaceReconcile.Params(reason: reason),
      options: Self.mutation(timeout: .seconds(120)))
    if let id = selectedThreadId, detail != nil { await loadDetail(id: id) }
  }

  /// The next action for the last failure, in the context of the open thread's connection.
  public var remediation: Remediation? {
    guard let failure = lastFailure else { return nil }
    let connection = detail.flatMap { self.connection(id: $0.thread.connectionId) }
    return Remediation.for(failure, connection: connection)
  }

  /// Carry out a remediation's action. Each one is an ordinary command the user could issue by hand.
  public func perform(_ action: Remediation.Action) async {
    switch action {
    case .none: break
    case .signIn(let connectionId): await login(connectionId: connectionId)
    case .openConnections: openSettings(.connections)
    case .openServers: openSettings(.servers)
    case .newThread: await openNewThread(environmentId: detail?.thread.environmentId)
    case .checkAgain:
      if let id = detail?.thread.id { await reconcileThread(id: id) }
      // Reconciliation clears the notice on success and supplies the current failure otherwise.
      return
    case .restartAndSend:
      // The second send reports its own failure; clearing `lastError` after it would erase that.
      await send(allowRestart: true)
      return
    case .abandonTurn: if let id = detail?.thread.id { await abandonTurn(threadId: id) }
    }
    if case .none = action { return }
    lastError = nil
  }

  /// Deliberate recovery for an outcome-unknown turn (spec 10.1.4). Nothing is re-sent.
  public func abandonTurn(threadId: String) async {
    guard let thread = actionThread(id: threadId), canAbandon(thread) else { return }
    _ = await perform {
      try await $0.request(
        TurnAbandon.self, TurnInterrupt.Params(threadId: threadId), options: Self.mutation()
      )
      .turn
    }
  }

  public func respond(requestId: String, decision: RuntimeDecision) async {
    await answerRequest(RequestRespond.Params(requestId: requestId, decision: decision))
  }

  /// Whether the coordinator took it. The phone's answer is settled by its rows and says nothing here.
  @discardableResult public func answer(requestId: String, answers: [String: [String]]) async -> Bool {
    await answerRequest(RequestRespond.Params(requestId: requestId, answers: answers))
  }

  /// Decline a request: for a Codex async question, Dismiss (nothing is sent to Codex).
  public func decline(requestId: String) async {
    await answerRequest(RequestRespond.Params(requestId: requestId, decline: true))
  }

  /// One answer to a runtime request: through the hub on the phone, else straight to the coordinator.
  @discardableResult private func answerRequest(_ params: RequestRespond.Params) async -> Bool {
    guard canRespond(requestId: params.requestId) else { return false }
    if relaysThroughHub {
      await relayRespond(params)
      return false
    }
    return await localRespond(params)
  }

  /// The Mac's answer. Its progress and refusal are kept on the request (`answerStates`), which the
  /// thread's card and the list's card both draw. A refusal writes neither `lastError` nor
  /// `lastFailure`: the window's notice takes its words from one and its fix from the other, so both
  /// stay on whatever failure they described. A request another surface answered first
  /// (`staleRuntimeRequest`) says nothing.
  private func localRespond(_ params: RequestRespond.Params) async -> Bool {
    let id = params.requestId
    guard let client else {
      sayNotConnected()
      return false
    }
    let context = requestReplyContext(requestId: id)
    let generation = accountGeneration
    answerStates[id] = .waiting
    busy = true
    defer { busy = false }
    do {
      let answered = try await client.request(RequestRespond.self, params, options: Self.mutation()).request
      answerStates[id] = nil
      // A reply for an account that has left says nothing about this one.
      guard generation == accountGeneration else { return false }
      // What is wrong with the open thread is said beside the request, and is not settled by its answer.
      if detail?.thread.id != answered.threadId { lastError = nil }
      settle(answered, context: context)
      keepAnswer(answered, context: context)
      return true
    } catch {
      let error = WorkspaceError.from(error)
      guard generation == accountGeneration, error.code != .staleRuntimeRequest else {
        answerStates[id] = nil
        return false
      }
      refuseAnswer(requestId: id, .failed(Self.describe(error)), for: error)
      return false
    }
  }

  /// Transient routing identity for this local call, without retaining the request's payload.
  private struct RequestReplyContext {
    let requestId: String
    let target: PendingRequestTarget
    let accountGeneration: Int
    let client: WorkspaceClient?
    let connectionId: String
    let threadNativeScope: String?
    let connectionKind: ConnectionKind
    let connectionNativeScope: String?
  }

  private func requestReplyContext(requestId: String) -> RequestReplyContext? {
    guard let target = pendingRequestTargets[requestId], let thread = actionThread(id: target.threadId),
      let connection = connection(id: thread.connectionId)
    else { return nil }
    return RequestReplyContext(
      requestId: requestId, target: target, accountGeneration: accountGeneration, client: client,
      connectionId: thread.connectionId, threadNativeScope: thread.nativeScope,
      connectionKind: connection.kind, connectionNativeScope: connection.nativeScope)
  }

  /// A matching terminal reply retires the authoritative identity even after selection changes.
  /// Events and replacement generations may win the race; they must remain untouched (D-253).
  private func settle(_ request: RuntimeRequest?, context: RequestReplyContext?) {
    guard let request, request.state != .pending, let context,
      request.id == context.requestId, request.threadId == context.target.threadId,
      request.nativeRequestId == context.target.nativeRequestId,
      request.adapterGeneration == context.target.adapterGeneration,
      context.accountGeneration == accountGeneration, let capturedClient = context.client,
      client === capturedClient, !relaysThroughHub,
      !deletedThreadIds.contains(context.target.threadId),
      let thread = actionThread(id: context.target.threadId), thread.userDeletedAt == nil,
      thread.connectionId == context.connectionId, thread.nativeScope == context.threadNativeScope,
      let connection = connection(id: context.connectionId),
      connection.kind == context.connectionKind, connection.kind == .codex || connection.kind == .claude,
      connection.nativeScope == context.connectionNativeScope,
      let target = pendingRequestTargets[context.requestId], target.threadId == context.target.threadId,
      target.nativeRequestId == context.target.nativeRequestId,
      target.adapterGeneration == context.target.adapterGeneration
    else { return }
    requestTargetRevisions[target.threadId, default: 0] += 1
    pendingRequestTargets[context.requestId] = nil
    questionProgress[context.requestId] = nil
    bumpBriefEpoch(target.threadId)
    if detail?.thread.id == target.threadId, detail?.thread.connectionId == context.connectionId,
      detail?.thread.nativeScope == context.threadNativeScope
    {
      detail?.requests.removeAll {
        $0.id == context.requestId && $0.threadId == target.threadId
          && $0.nativeRequestId == target.nativeRequestId && $0.adapterGeneration == target.adapterGeneration
      }
    }
    refreshBriefs()
  }

  /// The coordinator only keeps this Agent Protocol prompt's answer, until the turn's others have theirs.
  /// The reply's copy takes the place of those read before, in the thread and in its brief, so the prompt
  /// is closed and the card goes on to the next one at once, without waiting for a read.
  private func keepAnswer(_ request: RuntimeRequest?, context: RequestReplyContext?) {
    guard let request, request.isAnswerKept, request.state == .pending, let context,
      request.id == context.requestId, let capturedClient = context.client, client === capturedClient,
      let target = pendingRequestTargets[request.id], target.isSameAsk(as: context.target),
      target.isSameAsk(as: PendingRequestTarget(request))
    else { return }
    let threadId = target.threadId
    requestTargetRevisions[threadId, default: 0] += 1
    pendingRequestTargets[request.id] = PendingRequestTarget(request)
    if let index = briefs[threadId]?.requests.firstIndex(where: { $0.id == request.id }) {
      briefs[threadId]?.requests[index] = request
    }
    if detail?.thread.id == threadId,
      let index = detail?.requests.firstIndex(where: { $0.id == request.id })
    {
      detail?.requests[index] = request
    }
  }

  // MARK: - Internals

  static func mutation(timeout: Duration = .seconds(30)) -> RequestOptions {
    RequestOptions(operationId: UUID().uuidString.lowercased(), timeout: timeout)
  }

  /// Nothing was sent. An earlier failure goes first: its words and its fix are shown in place of
  /// `lastError`'s while it stands.
  private func sayNotConnected() {
    (lastFailure, failedTurnId) = (nil, nil)
    lastError = "Coordinator is not connected."
  }

  func perform<T: Sendable>(_ body: (WorkspaceClient) async throws -> T) async -> T? {
    guard let client else {
      sayNotConnected()
      return nil
    }
    busy = true
    defer { busy = false }
    do {
      let value = try await body(client)
      lastError = nil
      return value
    } catch {
      let failure = WorkspaceError.from(error)
      (lastFailure, failedTurnId) = (failure, SendRules.failedTurn(of: failure))
      lastError = Self.describe(error)
      return nil
    }
  }

  func merge(_ connection: Connection) {
    if ConnectionSummary.usesCodexAPI(connection) { usage[connection.id] = nil }
    if let index = connections.firstIndex(where: { $0.id == connection.id }) {
      connections[index] = connection
    } else {
      connections.append(connection)
    }
  }

  /// `covered` is the first snapshot's position: events at or before it are already in the snapshot
  /// (presence too, which the phone's snapshot carries). While a repair's snapshot is out the events wait
  /// in their stream, and then all of them are applied in order. Those a later snapshot already counts are
  /// not skipped, since a text delta is in no snapshot, but they leave its lists alone (`isInSnapshot`).
  private func observe(
    _ client: WorkspaceClient, events: AsyncStream<EventEnvelope>, desync: AsyncStream<DesyncReason>,
    covered: (epoch: String, sequence: Int)
  ) async {
    let hold = EventHold()
    let desyncTask = Task { @MainActor in
      // Why the signal came is not read: `gaps` and `epochChanges` already say which it was.
      for await _ in desync {
        self.inUse.repairTaken()
        // One at a time: the signals of a repair's own time wait in the stream as one.
        await self.repairAfterGap(client, hold: hold)
      }
    }
    for await envelope in events {
      await hold.wait()
      // No `await` from here to `apply`. A client replaced meanwhile has nothing more to say.
      if Task.isCancelled || self.client !== client { break }
      appliedSequence = envelope.sequence
      if envelope.epoch == covered.epoch, envelope.sequence <= covered.sequence { continue }
      apply(envelope.event, at: envelope.sequence, inSnapshot: isInSnapshot(envelope))
    }
    inUse.collect()
    desyncTask.cancel()
    // A client replaced by `reconnect()` or `disconnect()` says nothing about the link now.
    if link == .ready, self.client === client {
      link = .unavailable
      linkMessage = "Coordinator connection closed."
      reconnectAfterClose()
    }
  }

  /// This viewer missed events: one fresh snapshot, asked for again after each of `reconnectDelays` in
  /// turn while it fails, since no later event would signal again. The runtimes are not asked, as they
  /// are after a wake: the coordinator lost nothing. `hold` keeps the events from before the request until
  /// the lists are in, or an older snapshot could undo what was heard meanwhile; it ends with each attempt.
  private func repairAfterGap(_ client: WorkspaceClient, hold: EventHold) async {
    var attempt = 0
    while !Task.isCancelled, self.client === client, showsStore {
      briefFailures = [:]
      do {
        hold.hold()
        defer { hold.release() }
        try await refreshSnapshot(listsIn: { hold.release() })
        refreshBriefs()
        return
      } catch {
        let delay = Self.reconnectDelays[min(attempt, Self.reconnectDelays.count - 1)]
        do { try await clock.sleep(for: delay) } catch { return }
        attempt += 1
      }
    }
  }

  /// The coordinator went away under a ready link (it restarted, was updated, or exited): connect
  /// again after each of `reconnectDelays` in turn, the last repeating, until a connect is ready. A
  /// Retry pressed meanwhile, or any other connect, ends the attempts once the link is ready;
  /// `disconnect()` ends them at once.
  private func reconnectAfterClose() {
    reconnectTask?.cancel()
    let clock = self.clock
    reconnectTask = Task { [weak self] in await self?.reconnectAttempts(clock: clock) }
  }

  private func reconnectAttempts<C: Clock<Duration>>(clock: C) async {
    var attempt = 0
    while !Task.isCancelled {
      let delay = Self.reconnectDelays[min(attempt, Self.reconnectDelays.count - 1)]
      do { try await clock.sleep(until: clock.now.advanced(by: delay), tolerance: nil) } catch { return }
      switch link {
      case .ready: return
      case .connecting: break
      case .unavailable: connect()
      }
      if await settledLink() == .ready || Task.isCancelled { return }
      attempt += 1
    }
  }

  /// `sequence` is the event's position. Without one it is newer than every snapshot's rows, but an item is
  /// heard at `appliedSequence`: its row is always written, and the next read decides. With `inSnapshot` the
  /// shown snapshot already counts the event (`isInSnapshot`), which then changes no row, connection or
  /// running turn of the lists, and does everything else it does. A snapshot lists no items, so an item is
  /// heard as any other.
  func apply(_ event: AdapterEvent, at sequence: Int = .max, inSnapshot: Bool = false) {
    if let threadId = event.threadId, deletedThreadIds.contains(threadId) { return }
    inUse.heard(event)
    // Before `applyToDetail`, which gives up while the thread is still opening.
    let item = hearItem(of: event, at: sequence)
    switch event.kind {
    case .threadUpdated:
      if let thread = try? event.payload["thread"]?.decode(ConversationThread.self) {
        // A deletion does more than take the row out of the list.
        if !inSnapshot || thread.userDeletedAt != nil { store(thread) }
        note(.row(thread), at: sequence)
        if detail?.thread.id == thread.id || selectedThreadId == thread.id {
          reloadRemoteDraftIfIdle(threadId: thread.id)
        }
        scheduleRefetch(threadId: thread.id)
      }
    case .backgroundTaskChanged, .backgroundTaskRemoved:
      applyBackgroundTask(event)
    case .environmentChanged:
      Task { await refreshEnvironments() }
    case .viewSettingsChanged:
      if let settings = try? event.payload["settings"]?.decode(ViewSettings.self) {
        showViewSettings(settings)
      }
    case .serverChanged:
      if let server = try? event.payload["server"]?.decode(LocalServer.self) { show(server) }
    case .serverRemoved:
      if let id = event.payload["serverId"]?.stringValue {
        // Removed from the CLI or another window: its connections are disabled, so refetch them.
        if servers.contains(where: { $0.id == id }) { Task { try? await refreshSnapshot() } }
        // One not shown yet too: a list that is out can still bring it.
        forget(serverId: id)
      }
    case .usageChanged:
      applyUsage(event)
    case .connectionChanged:
      if inSnapshot { break }
      noteCheck(event)
      // One thread's process that exited (Claude) says a status that its connection never had.
      if event.nativeIds["threadId"] == nil { note(.connection(event), at: sequence) }
      // A change made elsewhere (a rename, a new key) carries the whole connection.
      if let connection = try? event.payload["connection"]?.decode(Connection.self) { merge(connection) }
      // A connection this client has not seen (added by the CLI or another window): refetch.
      if !connections.contains(where: { $0.id == event.connectionId }) {
        Task { try? await refreshSnapshot() }
      }
      if let index = connections.firstIndex(where: { $0.id == event.connectionId }) {
        connections[index].follow(event)
      }
    case .hostPresence:
      applyPresence(event)
    case .accountChanged:
      if accountSource == .coordinator, let status = try? event.payload.decode(AccountStatus.Result.self) {
        applyAccountStatus(status)
      }
    case .turnAcknowledged, .turnStateChanged, .turnFinished:
      if let threadId = event.threadId, let said = try? event.payload["turn"]?.decode(Turn.self) {
        let turn = newest(said, of: threadId)
        noteTurns([turn], of: threadId)
        note(.turn(turn, threadId: threadId), at: sequence)
        if turn.status != .terminal {
          if !inSnapshot { activeTurns[threadId] = turn }
        } else if activeTurns[threadId].map({ $0.id == turn.id }) ?? true {
          // Only a turn's own end clears it: another turn's end (or its open-work update) must not.
          activeTurns[threadId] = nil
          stopStates[threadId] = nil
        }
        resolvePendingSends(with: [turn])
      }
      applyToDetail(event)
      if let threadId = event.threadId {
        scheduleRefetch(threadId: threadId)
        if event.kind == .turnFinished, connections.first(where: { $0.id == event.connectionId })?.kind == .b4
        {
          Task { await refreshUsage() }
        }
        if event.kind == .turnFinished, detail?.thread.id == threadId {
          unreadHold.remove(threadId)
          Task { await markReadIfNeeded(threadId: threadId) }
        }
      }
    case .runtimeRequestOpened, .runtimeRequestResolved, .runtimeRequestExpired:
      if applyRequestTarget(event) {
        applyToDetail(event)
        if let threadId = event.threadId { bumpBriefEpoch(threadId) }
        refreshBriefs()
      }
      if let threadId = event.threadId { scheduleRefetch(threadId: threadId) }
    default:
      applyToDetail(event, item: item)
    }
  }

  /// The revision decision and request projection happen together after every await in the read.
  /// The read's turns and items are already settled (`upToDate(_:asked:)`); what a stale one must not do is
  /// restore settled request cards.
  private func projectRequests(_ read: ThreadRead.Result, revision: Int) -> [RuntimeRequest] {
    let id = read.thread.id
    guard requestTargetRevisions[id, default: 0] == revision else {
      if let detail, detail.thread.id == id { return detail.requests }
      return requestsStillTargeted(read)
    }
    recordRequestTargets(of: id, from: read.requests)
    return read.requests
  }

  /// A current read's pending requests of the thread replace the thread's request targets.
  func recordRequestTargets(of threadId: String, from requests: [RuntimeRequest]) {
    pendingRequestTargets = pendingRequestTargets.filter { $0.value.threadId != threadId }
    for request in requests where request.threadId == threadId && request.state == .pending {
      pendingRequestTargets[request.id] = PendingRequestTarget(request)
    }
    forgetEndedQuestions()
  }

  /// An answer that was begun, and may be secret, goes with its request, whoever ended that.
  private func forgetEndedQuestions() {
    guard !questionProgress.isEmpty else { return }
    let open = questionProgress.filter { pendingRequestTargets[$0.key] != nil }
    if open.count != questionProgress.count { questionProgress = open }
  }

  /// A read's pending requests that this client still knows as pending (a request event came while the
  /// read was out, so the read may be stale).
  private func requestsStillTargeted(_ read: ThreadRead.Result) -> [RuntimeRequest] {
    let id = read.thread.id
    return read.requests.filter { request in
      guard request.state == .pending, request.threadId == id,
        let target = pendingRequestTargets[request.id]
      else { return false }
      return target.threadId == id && target.nativeRequestId == request.nativeRequestId
        && target.adapterGeneration == request.adapterGeneration
    }
  }

  /// How many request events (or request-bearing reads) a thread has seen; a read taken at one value
  /// is current only while it holds.
  func requestTargetRevision(of threadId: String) -> Int { requestTargetRevisions[threadId, default: 0] }

  /// A neighbour's requests (`refreshNeighbours`), projected as `projectRequests` does but recording
  /// nothing: a neighbour read must not move the request targets the live thread relies on.
  func neighbourRequests(_ read: ThreadRead.Result, revision: Int) -> [RuntimeRequest] {
    requestTargetRevisions[read.thread.id, default: 0] == revision
      ? read.requests : requestsStillTargeted(read)
  }

  /// Background threads have the same identity lifecycle as the selected thread. Native ids are
  /// scoped to their adapter generation; an old resolution cannot remove a new pending request.
  /// The accepted context also gates visible cards, so rejected events cannot split the two views.
  private func applyRequestTarget(_ event: AdapterEvent) -> Bool {
    guard let threadId = event.threadId, !deletedThreadIds.contains(threadId),
      let thread = actionThread(id: threadId), thread.connectionId == event.connectionId
    else { return false }
    let request = try? event.payload["runtimeRequest"]?.decode(RuntimeRequest.self)
    if let request, request.threadId != threadId { return false }
    requestTargetRevisions[threadId, default: 0] += 1
    if let request {
      if event.kind == .runtimeRequestOpened, request.state == .pending {
        pendingRequestTargets[request.id] = PendingRequestTarget(request)
      } else if let target = pendingRequestTargets[request.id], target.threadId == threadId,
        target.nativeRequestId == request.nativeRequestId,
        target.adapterGeneration == request.adapterGeneration
      {
        pendingRequestTargets[request.id] = nil
      }
    } else if event.kind != .runtimeRequestOpened, let nativeId = event.nativeIds["requestId"] {
      pendingRequestTargets = pendingRequestTargets.filter {
        $0.value.threadId != threadId || $0.value.nativeRequestId != nativeId
          || $0.value.adapterGeneration != event.adapterGeneration
      }
    }
    forgetEndedQuestions()
    return true
  }

  /// `item` is what an item event carries (`hearItem`).
  private func applyToDetail(_ event: AdapterEvent, item heard: HeardItem? = nil) {
    if !relaysThroughHub, noteRetry(event) { return }
    guard var current = detail, event.threadId == current.thread.id else { return }
    // Not for each token of a reply, which would flood a recording.
    let applyInterval = event.kind == .messageDelta ? nil : TranscriptSignposts.begin("apply", event.kind)
    defer { applyInterval?.end() }
    if let spoken = Announcement.of(event), announced.insert(spoken.key).inserted { announce(spoken.text) }
    switch event.kind {
    case .messageDelta:
      // The stream is outside `detail`: a token re-evaluates only the row that reads it.
      if let itemId = event.nativeIds["itemId"], let delta = event.payload["delta"]?.stringValue {
        // Before the append, inside which text that is not paced is shown.
        if !delta.isEmpty {
          inUse.deltaHeard(
            threadId: current.thread.id, turnId: event.turnId, paced: streams.pacing == .paced)
        }
        streams.append(delta, to: itemId)
      }
      // For cost only: `detail` is unchanged, and not assigning it keeps a token from re-evaluating
      // the transcript (no test can see this return go).
      return
    case .messageStarted, .messageCompleted, .toolStarted, .toolCompleted:
      if let (item, isCovered) = heard {
        // Only the row is the read's: the read says nothing of the live text, which still ends here.
        if !isCovered { current.upsert(item) }
        if event.kind == .messageCompleted, event.payload["unfinished"]?.boolValue == true {
          inUse.liveTextCut()
        }
        if event.kind == .messageCompleted, let nativeId = item.nativeItemId {
          streams.complete(nativeId, finalText: item.payload["text"]?.stringValue ?? "")
        }
      }
    case .turnAcknowledged, .turnStateChanged, .turnFinished:
      if event.kind == .turnFinished { inUse.turnEnded() }
      if let turn = try? event.payload["turn"]?.decode(Turn.self) {
        current.upsert(newest(turn, of: current.thread.id))
      }
      // The turn's end, or a turn event that leaves no turn running (its `turn.finished` was lost).
      if (event.kind == .turnFinished && current.activeTurn == nil)
        || (current.activeTurn == nil && !predatesRunningTurn(current.thread.id, turns: current.turns))
      {
        if event.kind == .turnFinished { TranscriptSignposts.event("turn-ended") }
        streams.turnFinished()
      }
    case .runtimeRequestOpened:
      if let request = try? event.payload["runtimeRequest"]?.decode(RuntimeRequest.self),
        request.state == .pending, !current.requests.contains(where: { $0.id == request.id })
      {
        current.requests.append(request)
      }
    case .runtimeRequestResolved, .runtimeRequestExpired:
      if let request = try? event.payload["runtimeRequest"]?.decode(RuntimeRequest.self) {
        current.requests.removeAll {
          $0.id == request.id && $0.nativeRequestId == request.nativeRequestId
            && $0.adapterGeneration == request.adapterGeneration
        }
      } else if let nativeId = event.nativeIds["requestId"] {
        current.requests.removeAll {
          $0.nativeRequestId == nativeId && $0.adapterGeneration == event.adapterGeneration
        }
      }
    case .adapterError:
      // The code picks the remedy (an expired sign-in offers Sign in); the runtime's words go to Details.
      let message = event.payload["message"]?.stringValue ?? "The runtime reported an error."
      let code = event.payload["errorCode"]?.stringValue.flatMap(ErrorCode.init(rawValue:)) ?? .internalError
      lastFailure = WorkspaceError(code, message, details: ["nativeMessage": .string(message)])
      // A stop that failed, and a warning about how the account pays, are not how the turn ends.
      let isTurns = event.payload["backgroundTaskId"] == nil && code != .authModeConflict
      failedTurnId = isTurns ? event.turnId : nil
      lastError = message
    default:
      break
    }
    let turns = detail?.turns ?? []
    detail = current
    readHistoryIfATurnEnded(since: turns)
    prunePendingSends()
  }

  /// Keeps that a thread's runtime is trying again, until something else of its work arrives. True for an event
  /// that says nothing more.
  private func noteRetry(_ event: AdapterEvent) -> Bool {
    guard let id = event.threadId else { return false }
    switch event.kind {
    case .adapterError where event.payload["willRetry"]?.boolValue == true:
      retrying[id] = .some(
        event.payload[TurnFailure.payloadKey]?.stringValue.flatMap(TurnFailure.init(rawValue:)))
      return true
    case .turnAcknowledged, .messageStarted, .messageDelta, .messageCompleted, .toolStarted, .toolCompleted,
      .toolOutputDelta, .runtimeRequestOpened, .turnFinished, .adapterError:
      if retrying[id] != nil { retrying[id] = nil }
    default: break
    }
    return false
  }

  /// The streams of the open thread, as `detail` changes from `old` to `new`: another thread (or none)
  /// forgets them; the same thread keeps them while its turn runs, and once no turn runs the stored
  /// items' texts win, as when the turn's end arrives.
  private func keepStreams(from old: ThreadDetail?, to new: ThreadDetail) {
    if old?.thread.id != new.thread.id {
      streams.reset()
    } else if new.activeTurn == nil, !predatesRunningTurn(new.thread.id, turns: new.turns) {
      streams.turnFinished()
    }
  }

  /// Whether the model knows a running turn of the thread that `turns` does not hold: a read issued
  /// before that turn began and landing after its first deltas, which must not end its streams.
  private func predatesRunningTurn(_ threadId: String, turns: [Turn]) -> Bool {
    guard let running = activeTurns[threadId] else { return false }
    return !turns.contains { $0.id == running.id }
  }

  /// Everything of an account that is no longer the signed-in one: no row, filter, pending send (they
  /// hold message text), or timer of it may stay, or write into the next account's store.
  func forgetWorkspace() {
    #if os(macOS)
      HostedCodeReference.eraseAll(for: self)
      projectMenuStatus = .unavailable
      projectSyncRequested = false
      importBrowser?.close()
    #endif
    stopThreadOpen()
    accountGeneration += 1
    heardForSnapshots = []
    onboardingBusy = false
    accountSettingsBusy = false
    deleteInFlight = false
    pendingRequestTargets = [:]
    requestTargetRevisions = [:]
    forgetBriefs()
    greeter.forget()
    ownSendCounts = [:]
    retrying = [:]
    remoteDraftTask?.cancel()
    remoteDraftTask = nil
    draftReadsOwed.removeAll()
    pendingDrafts.removeAll()
    draftSaveTask?.cancel()
    draftSaveTask = nil
    for task in refetchTasks.values { task.cancel() }
    refetchTasks = [:]
    refetchPhase = [:]
    deferredDetailRefresh = nil
    visibleReadTurnId = nil
    unreadHold = []
    endRelayState()
    inUse.turnsForgotten()
    isStartingThread = false
    forgetNewThreadDraft()
    connectionFilter = nil
    showViewSettings(ViewSettings())
    viewSettingsSetsOut = 0
    viewSettingsReadOwed = false
    pendingForceStop = nil
    backgroundTaskNotes = [:]
    taskOverlay = [:]
    pendingStops = [:]
    tasksSeenSent = [:]
    backgroundPage = nil
    dismissedCards = [:]
    questionDrafts = [:]
    questionProgress = [:]
    draftRole = DraftRole()
    acknowledgedActivity = [:]
    connections = []
    // Before the rows go, so emptying them prunes nothing into the store first.
    forgetTabs()
    deferredRenames.removeAll()
    threads = []
    environments = []
    servers = []
    heardForServerLists = [:]
    removedServerIds = []
    serverLogs = [:]
    activeTurns = [:]
    detail = nil
    streams.reset()
    streams.documents.removeAll()
    selectedThreadId = nil
    sidebarRequest += 1
    // An open request of the account that left must not move the next sign-in to an empty thread
    // column (the root view acts on `detailRequest` when it mounts) or open a thread of the old one.
    detailRequest = 0
    pendingThreadOpen = nil
    // With no thread open, clearing the composer schedules no draft save.
    composerText = ""
    account = nil
    hubJoined = false
    hubLink = nil
    hubRefusal = nil
    diagnosticsRequest += 1
    diagnosticsLoading = false
    diagnosticsError = nil
    diagnostics = nil
    environmentSheet = nil
    editingEnvironmentId = nil
    showSearch = false
    showProfileMenu = false
    lastError = nil
    showAddPhone = false
    logOutConfirmation = nil
    logOutFailure = nil
    deviceRequest += 1
    accountDevices = nil
    loadingDevices = false
    deviceLoadFailed = false
    deviceOutcome = nil
    identities = nil
    accountSettingsFailure = nil
    deleteFailure = nil
    stepUpCodeOffer = nil
    pendingRename = nil
    // Last, after the filters' resets above: the next account's first snapshot traces nothing.
    arrivals.reset()
    arrivalsAwaitSnapshot = true
  }

  static func describe(_ error: any Error) -> String {
    let failure = WorkspaceError.from(error)
    return "\(failure.message) [\(failure.code.rawValue)]"
  }
}
