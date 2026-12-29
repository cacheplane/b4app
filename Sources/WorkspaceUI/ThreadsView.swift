import SwiftUI
import WorkspaceProtocol

/// The detail column: the Mac's environment form while it is open (D-212), else the selected thread, or with
/// nothing selected the new-thread composer. Until a connection is ready there is nothing to start a
/// thread on, so the pane asks for one.
struct ThreadsView: View {
  let model: WorkspaceModel

  var body: some View {
    switch model.detailPane {
    case .environment(let environment):
      #if os(macOS)
        EnvironmentForm(model: model, environment: environment)
      #else
        EmptyView()
      #endif
    case .thread(let thread):
      ThreadDetailView(model: model, thread: thread)
    case .opening:
      ProgressView("Loading thread…")
        .llaSmallMuted()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LLA.Color.bg)
        .navigationTitle("Thread")
        .accessibilityIdentifier("thread-opening")
    case .noConnection:
      LLAEmptyState(
        "Threads",
        text: model.connections.isEmpty
          ? "Add a connection to start a conversation with Codex, Claude Code, or a B4 agent."
          : "Add a ready connection to start a conversation with Codex, Claude Code, or a B4 agent."
      ) {
        Button("Add connection") { model.openSettings(.connections) }
          .buttonStyle(.llaPrimary)
          .accessibilityIdentifier("add-connection")
      }
      .navigationTitle("Threads")
    case .newThread:
      NewThreadView(model: model)
    }
  }
}

struct ThreadDetailView: View {
  let model: WorkspaceModel
  let thread: ConversationThread
  #if os(iOS)
    @State private var previews = TabPreviews()
  #else
    @State private var requestsRoom = RequestsRoom()
  #endif
  @State private var renaming = false
  @State private var deleting: ConversationThread?
  @State private var newTitle = ""
  @Environment(\.dynamicTypeSize) private var typeSize

  private var connection: Connection? { model.connection(id: thread.connectionId) }

  var body: some View {
    VStack(spacing: 0) {
      header
      Hairline()
      // Whether its Mac can be reached; the transcript below stays browsable either way.
      if let notice = model.threadNotice(for: thread) {
        HostNotice(message: notice)
        if notice.kind != .reconnecting { Hairline() }
      }
      if pages {
        #if os(iOS)
          PagedThread(model: model, previews: previews)
        #endif
      } else if let detail = model.detail, detail.thread.id == thread.id {
        #if os(iOS)
          // The transcript scrolls on under the composer, behind the system's soft scroll edge, as in
          // Messages; a rule or a hard cut above the field is not needed.
          transcript(detail)
            .safeAreaBar(edge: .bottom, spacing: 0) { ThreadDock(model: model, detail: detail) }
        #else
          if model.drawsThreadCard {
            // The transcript goes on behind the card and the field, which are inset in it, so the end of the
            // conversation keeps its distance from the card in every frame as the card moves.
            transcript(detail)
              .safeAreaInset(edge: .bottom, spacing: 0) {
                ThreadDock(model: model, detail: detail).background(LLA.Color.bg)
                  .environment(\.requestsRoom, requestsRoom)
              }
              .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) {
                requestsRoom.measured(.column, $0)
              }
          } else {
            transcript(detail)
              .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) {
                requestsRoom.measured(.transcript, $0)
              }
            Hairline()
            ThreadDock(model: model, detail: detail).environment(\.requestsRoom, requestsRoom)
          }
        #endif
      } else if model.detailLoading {
        ProgressView("Loading thread…").llaSmallMuted().padding(LLA.Space.xxl)
        Spacer(minLength: 0)
      } else {
        Text(model.lastError ?? "Thread not loaded.").llaMuted().padding(LLA.Space.xxl)
        Spacer(minLength: 0)
      }
    }
    // The composer's `/` list, over the transcript.
    .slashCompletionsHost()
    #if os(iOS)
      .modifier(ThreadTitle(thread: thread, previews: previews))
      // A pushed detail takes the inline title (HIG, Navigation bars); the header below drops its own
      // copy, so the transcript starts under one title rather than two.
      .navigationBarTitleDisplayMode(.inline)
    #else
      .navigationTitle(thread.title.isEmpty ? "Untitled" : thread.title)
    #endif
    .task(id: thread.id) { await model.openShownThread(id: thread.id) }
    #if os(iOS)
      .toolbar {
        // One overflow menu on the phone, so the inline title keeps the bar's width (HIG, Toolbars:
        // the most important items in the bar, the rest in a More menu). The Background capsule leads
        // it as a glass shape of its own, while the open thread holds task rows.
        if model.showsBackgroundCapsule(for: thread) {
          ToolbarItem { BackgroundCapsule(model: model, thread: thread) }
          ToolbarSpacer(.fixed)
        }
        ToolbarItem {
          Menu("Thread actions", systemImage: Glyph.more.symbol) { threadActions }
          .accessibilityIdentifier("thread-actions")
        }
      }
    #endif
    .alert("Rename thread", isPresented: $renaming) {
      TextField("Title", text: $newTitle)
      Button("Rename") { Task { await model.updateThread(id: thread.id, title: newTitle) } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("The title is local to this app; the runtime's own history is not changed.")
    }
    .deleteThreadAlert(model: model, thread: $deleting)
    #if os(iOS)
      .navigationDestination(isPresented: backgroundPageOpen) {
        BackgroundPage(model: model, threadId: thread.id)
      }
    #endif
  }

  #if os(iOS)
    /// The Background page is pushed while the model says it is this thread's; leaving it closes it.
    private var backgroundPageOpen: Binding<Bool> {
      Binding(
        get: { model.backgroundPage == thread.id },
        set: { if !$0 { model.closeBackgroundPage() } })
    }
  #endif

  /// The iPhone shows the thread as one of its tabs' pages (D-288): while it is the current tab on
  /// screen and is read, or once it is.
  private var pages: Bool {
    #if os(iOS)
      return model.tabsEnabled && model.tabs.onScreen && model.tabs.current == thread.id
        && (model.detail?.thread.id == thread.id || model.detailLoading)
    #else
      return false
    #endif
  }

  private func transcript(_ detail: ThreadDetail) -> some View {
    TranscriptView(
      detail: detail, streams: model.streams, pending: model.pendingMessage(for: thread.id),
      pendingStatus: model.sendStatus(for: thread.id), sent: model.ownSends(in: thread.id),
      reveal: model.transcriptReveal, card: card(detail))
  }

  private func card(_ detail: ThreadDetail) -> CardTranscript? {
    #if os(macOS)
      return model.drawsThreadCard ? CardTranscript(detail, in: model) : nil
    #else
      return nil
    #endif
  }

  /// Rename, Pin, Archive, Delete: the items of the menu by the Mac header's title and of the phone's
  /// overflow menu. Not private, so a test can read them.
  @ViewBuilder var threadActions: some View {
    Button("Rename", systemImage: Glyph.rename.symbol) {
      newTitle = thread.title
      renaming = true
    }
    .accessibilityIdentifier("rename")
    Button(thread.pinned ? "Unpin" : "Pin", systemImage: (thread.pinned ? Glyph.unpin : .pin).symbol) {
      Task { await model.updateThread(id: thread.id, pinned: !thread.pinned) }
    }
    .accessibilityIdentifier("pin")
    Button(
      thread.archived ? "Unarchive" : "Archive",
      systemImage: (thread.archived ? Glyph.unarchive : .archive).symbol
    ) {
      Task { await model.updateThread(id: thread.id, archived: !thread.archived) }
    }
    .accessibilityIdentifier("archive")
    #if os(iOS)
      if model.tabsEnabled {
        Button("Close tab", systemImage: Glyph.close.symbol) { Task { await model.closeTab(thread.id) } }
          .accessibilityIdentifier("close-tab")
      }
      Divider()
    #endif
    Button("Delete…", systemImage: Glyph.delete.symbol, role: .destructive) { deleting = thread }
      .accessibilityIdentifier("delete")
  }

  /// Connection, kind, and directory or route; "on <device>" when the phone's mirror knows the Mac
  /// that owns the thread (the Mac itself reports none).
  private var subtitle: String {
    #if os(iOS)
      // The phone's line is short enough to read whole: the connection (its kind only when the label
      // does not already say it), the folder's name rather than its path, and the Mac.
      var parts = [connection?.label ?? "Unknown connection"]
      if let kind = connection?.kind.rawValue, kind.caseInsensitiveCompare(parts[0]) != .orderedSame {
        parts.append(kind)
      }
      if connection?.kind == .b4 {
        parts.append("route \(thread.context ?? "?")")
      } else if connection?.kind == .agentProtocol {
        if let agent = connection?.agentId, agent != parts[0] { parts.append(agent) }
      } else if let context = thread.context, !context.isEmpty {
        parts.append((context as NSString).lastPathComponent)
      }
    #else
      let place =
        connection?.kind == .b4 ? "route \(thread.context ?? "?")" : (thread.context ?? "no directory")
      var parts = [
        connection?.label ?? "Unknown connection", connection?.kind.rawValue ?? "?",
        connection?.agentId ?? place,
      ]
    #endif
    if let device = thread.ownerDeviceName, !device.isEmpty { parts.append("on \(device)") }
    return parts.joined(separator: " · ")
  }

  #if os(macOS)
    private var header: some View {
      VStack(alignment: .leading, spacing: LLA.Space.xs) {
        HStack(alignment: .firstTextBaseline, spacing: LLA.Space.m) {
          HStack(spacing: LLA.Space.s) {
            Text(thread.title.isEmpty ? "Untitled" : thread.title).llaDisplay().lineLimit(1)
              .accessibilityIdentifier("thread-title")
              // The first to give up width: a long title is cut short before anything else moves.
              .layoutPriority(-1)
            actionsMenu
          }
          if thread.archived { LLABadge("Archived") }
          Spacer(minLength: 0).layoutPriority(-2)
          turnBadge
        }
        Text(subtitle).llaSmallMuted().lineLimit(1).truncationMode(.middle)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, LLA.Space.l)
      // Over the transcript and under the search, which have the same edges.
      .transcriptColumn()
    }

    /// The thread's actions, after its title: the window has no toolbar to hold them. A plain button, so
    /// the whole 28 pt square takes the press; AppKit's borderless one is only as large as the symbol.
    private var actionsMenu: some View {
      Menu {
        threadActions
      } label: {
        GlyphImage(.more, role: .control)
          .foregroundStyle(LLA.Color.muted)
          .frame(width: TopBarButton.side, height: TopBarButton.side)
          .contentShape(Rectangle())
          .accessibilityLabel("Thread actions")
      }
      .menuIndicator(.hidden)
      .menuStyle(.button)
      .buttonStyle(.plain)
      .tint(LLA.Color.muted)
      .frame(width: TopBarButton.side, height: TopBarButton.side)
      .fixedSize()
      .help("Thread actions")
      .accessibilityLabel("Thread actions")
      .accessibilityIdentifier("thread-actions")
    }
  #else
    /// Where the thread runs and its state, under the navigation bar's title. The badges move below
    /// the line at accessibility sizes, where the line wraps instead of truncating.
    private var header: some View {
      let stacked = typeSize.isAccessibilitySize
      let layout =
        stacked
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: LLA.Space.xs))
        : AnyLayout(HStackLayout(alignment: .center, spacing: LLA.Space.s))
      return layout {
        Text(subtitle).llaSmallMuted().lineLimit(stacked ? 3 : 1).truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
        if thread.archived { LLABadge("Archived") }
        turnBadge
      }
      .padding(.horizontal, LLA.Metrics.margin)
      .padding(.vertical, LLA.Space.s)
    }
  #endif

  @ViewBuilder private var turnBadge: some View {
    if let live = model.detail, live.thread.id == thread.id, let turn = live.activeTurn {
      TurnStatusBadge(turn: turn, offline: model.activeTurnLabel(for: thread))
    }
  }
}

#if os(iOS)
  /// Keep navigation bar layout out of the editor's draft restoration.
  /// Only the title waits for the page. Commands always use the live ID.
  private struct ThreadTitle: ViewModifier {
    let thread: ConversationThread
    let previews: TabPreviews

    func body(content: Content) -> some View {
      let title =
        previews.titleTransfer.flatMap { $0.destination == thread.id ? $0.previous : nil }
        ?? thread.title
      content.navigationTitle(title.isEmpty ? "Untitled" : title)
    }
  }

  /// The paging surface has a stable identity across navigation title and
  /// toolbar updates. Only the editor can change whether paging is enabled.
  private struct PagedThread: View {
    let model: WorkspaceModel
    let previews: TabPreviews
    @State private var composing = false

    var body: some View {
      ThreadPager(model: model, previews: previews, composing: composing)
        // A tap on the thread puts the keyboard away, so the strip is one tap from the draft: a drag
        // has nothing to pull on a short transcript, or with a hardware keyboard. The thread's own
        // buttons and links keep their taps.
        .tapPutsKeyboardAway(while: composing)
        .safeAreaBar(edge: .bottom, spacing: 0) {
          VStack(spacing: 0) {
            PageComposer(model: model, previews: previews)
            ThreadTabStrip(model: model, hidden: composing)
              .padding(.horizontal, LLA.Metrics.margin)
              .padding(.bottom, composing ? 0 : LLA.Space.s)
              .frame(maxWidth: LLA.Metrics.column)
          }
          .background { BarScrim() }
        }
        .onPreferenceChange(ComposerFocusKey.self) { composing = $0 }
    }
  }

  private struct PageComposer: View {
    let model: WorkspaceModel
    let previews: TabPreviews

    var body: some View {
      if let live = model.detail, model.tabs.current == live.thread.id {
        let outgoing = previews.outgoing(for: live.thread.id)
        let waiting = outgoing != nil || model.tabDestination != nil
        ThreadDock(model: model, detail: outgoing?.previous ?? live, frozenDraft: outgoing?.draft)
          .allowsHitTesting(!waiting)
          .accessibilityHidden(waiting)
      } else {
        let thread = model.threads.first { $0.id == model.tabs.current }
        let connection = thread.flatMap { model.connection(id: $0.connectionId) }
        LoadingComposer(placeholder: connection.map { "Message \($0.label)" } ?? "Message")
          .padding(.horizontal, LLA.Metrics.margin)
          .padding(.vertical, LLA.Space.s)
          .frame(maxWidth: LLA.Metrics.column)
      }
    }
  }
#endif

private struct ThreadDock: View {
  let model: WorkspaceModel
  let detail: ThreadDetail
  var frozenDraft: String? = nil
  #if os(macOS)
    @Environment(\.requestsRoom) private var requestsRoom
  #endif

  /// Pending requests, the continuity banner, and the composer, under the transcript.
  var body: some View {
    let docked = DockedCards(
      model: model, thread: detail.thread, requests: RuntimeRequestList.docked(detail.requests))
    ThreadControls(
      prioritizingRecovery: !model.drawsThreadCard && model.lastError != nil
        && !Remediation.coveredByContinuity(model.lastFailure, continuity: detail.thread.continuity)
    ) {
      #if os(iOS)
        // One place over the field with what the composer says there (`OverField`).
        ComposerView(model: model, detail: detail, frozenDraft: frozenDraft, docked: docked)
      #else
        if model.drawsThreadCard {
          // Another thread's card is another card: it is there at once, and its folds and its hold are its own.
          ThreadCardView(model: model, detail: detail).id(detail.thread.id)
        } else {
          docked
        }
        ComposerView(model: model, detail: detail, frozenDraft: frozenDraft)
          .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { requestsRoom?.measured(.field, $0) }
      #endif
    }
  }
}

/// What waits for the owner between the transcript and the composer. Its answers are held for a moment whenever
/// the cards, the continuity banner or the error under them change (`AnswerHold`), as the thread list holds its
/// cards'. A line under them that comes or goes, or a draft that grows, moves them by that much and holds nothing,
/// unless a scroll around them then moves itself, or they go into one scroll or out of it (`DockedScroll`).
struct DockedCards: View {
  let model: WorkspaceModel
  let thread: ConversationThread
  let requests: [RuntimeRequest]
  @Environment(\.requestsRoom) private var requestsRoom
  /// By the scroll around them all.
  @Environment(\.answersHeld) private var heldAround
  @State private var hold = AnswerHoldBox(interval: AnswerHold.interval)
  /// The change whose hold has run out: set only to draw the cards again with their buttons live.
  @State private var holdEnded: Date?

  #if os(iOS)
    /// The lists of requests are the first to give way (`SharedRoom`), then what the composer says over its field.
    private static let listPriority = -1.0
  #else
    private static let listPriority = 0.0
  #endif

  var body: some View {
    // Codex's async questions, raised over the composer until hidden into its bar.
    let questions =
      model.isQuestionCardHidden(threadId: thread.id) ? [] : model.asyncQuestions(threadId: thread.id)
    Group {
      if !requests.isEmpty {
        RuntimeRequestList(model: model, requests: requests)
          #if os(macOS)
            // Reserve the recovery row's height when continuity also needs attention. The requests
            // already scroll; the composer and recovery actions must still fit the smallest window.
            // Once the column has been measured, the list's own cap leaves the banner its height.
            .frame(
              maxHeight: thread.continuity == .available || requestsRoom?.cap != nil
                ? nil : LLA.Metrics.requestsMaxHeight - LLA.Metrics.control - LLA.Space.l
            )
          #endif
          .layoutPriority(Self.listPriority)
        Hairline()
      }
      if thread.continuity != .available {
        ContinuityBanner(model: model, thread: thread)
      }
      if !questions.isEmpty {
        AsyncQuestionCard(model: model, threadId: thread.id).layoutPriority(Self.listPriority)
      }
    }
    .environment(\.answersHeld, held(questions))
    .redraws(atEndOf: hold, ended: $holdEnded)
  }

  private func held(_ questions: [RuntimeRequest]) -> Bool {
    _ = holdEnded
    let all = requests + questions
    hold.note(
      .docked(
        all, answers: all.map { model.shownAnswerState(requestId: $0.id)?.label },
        continuity: thread.continuity, error: model.lastError))
    return hold.holds || heldAround
  }
}

/// Reserve the controls' bounded ideal height before the flexible transcript takes the rest.
/// A priority inside the error card alone cannot affect this outer allocation boundary.
struct ThreadControls<Content: View>: View {
  var prioritizingRecovery: Bool
  @ViewBuilder var content: () -> Content

  var body: some View {
    VStack(spacing: 0) { content() }
      .layoutPriority(prioritizingRecovery ? 1 : 0)
  }
}

/// Spec 3.3: when the native session is gone or belongs to another identity, keep the cached view,
/// say so, and offer a new thread. The composer stays disabled.
struct ContinuityBanner: View {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread

  var body: some View {
    LLACard(fill: .surface) {
      VStack(alignment: .leading, spacing: LLA.Space.m) {
        VStack(alignment: .leading, spacing: LLA.Space.xs) {
          Text("Continuation is unavailable").font(LLAFont.bodyStrong).foregroundStyle(LLA.Color.ink)
          Text(explanation).llaSmallMuted()
        }
        RecoveryNoticeActions {
          Button("Check again") { Task { await model.reconcileThread(id: thread.id) } }
            .buttonStyle(.llaSecondary)
            .disabled(model.busy)
          Button("New thread") { Task { await model.openNewThread(environmentId: thread.environmentId) } }
            .buttonStyle(.llaPrimary)
            .disabled(model.newThreadEntryReason != nil)
        }
      }
    }
    .padding(.horizontal, LLA.Metrics.margin)
    .padding(.top, LLA.Space.l)
    .frame(maxWidth: LLA.Metrics.column)
    .frame(maxWidth: .infinity)
    .accessibilityIdentifier("continuity-banner")
  }

  private var explanation: String {
    ContinuityWords.explanation(thread, nowAs: model.connection(id: thread.connectionId)?.nativeScope)
  }
}

/// Why a thread is no longer the runtime's, or the account's, to go on with.
enum ContinuityWords {
  static func explanation(_ thread: ConversationThread, nowAs scope: String?) -> String {
    switch thread.continuity {
    case .available: return ""
    case .missing:
      return
        "The runtime no longer has this thread's native session. The cached transcript stays; nothing was re-sent."
    case .identityChanged:
      return
        "This thread was created under \(thread.nativeScope); the connection is now \(scope ?? "another identity"). Old threads are never retargeted to a different account or server."
    }
  }
}

struct TurnStatusBadge: View {
  let turn: Turn
  /// "Not confirmed while your Mac is offline" in place of the status and its spinner: the phone does
  /// not show a turn on an unreachable Mac as working.
  var offline: String? = nil

  var body: some View {
    HStack(spacing: 6) {
      if Self.showsWorkingMark(status: turn.status, offline: offline != nil) {
        ThreadMark(state: .working).accessibilityHidden(true)
      }
      Text(text).lineLimit(1).fixedSize()
    }
    .font(LLAFont.caption)
    .foregroundStyle(turn.status == .waitingForUser ? LLA.Color.accent : LLA.Color.ink)
    .padding(.horizontal, 10)
    .padding(.vertical, 4)
    .background(Capsule().fill(LLA.Color.surface))
    .accessibilityIdentifier("turn-status")
  }

  /// The working mark stands before the words while a turn is submitting, running or stopping on a
  /// reachable Mac.
  static func showsWorkingMark(status: TurnStatus, offline: Bool) -> Bool {
    !offline && (status == .running || status == .submitting || status == .stopping)
  }

  private var text: String {
    if let offline { return offline }
    switch turn.status {
    case .submitting: return "Sending…"
    case .running: return "Running"
    case .waitingForUser: return "Waiting for you"
    case .stopping: return "Stopping…"
    case .reconciling: return "Outcome unknown"
    case .terminal: return turn.outcome?.rawValue ?? "finished"
    }
  }
}

#if os(iOS)
  /// The fade behind the iPhone's composer and tab strip (D-288): the transcript blurs and sinks into
  /// the page's colour as it passes under them, as under the system's soft scroll edge, so the glass
  /// and the strip's muted titles are read over a quiet ground and not over sharp text. It starts a
  /// little above the bar and runs to the bottom of the screen.
  private struct BarScrim: View {
    private static let lead: CGFloat = 28

    var body: some View {
      ZStack {
        Rectangle().fill(.ultraThinMaterial)
          .mask(fade(to: 1, by: 0.35))
        fade(to: 0.8, by: 0.5)
      }
      .padding(.top, -Self.lead)
      .ignoresSafeArea(edges: .bottom)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }

    /// Clear at the top, `opacity` of the page's colour from `stop` of the way down.
    private func fade(to opacity: Double, by stop: Double) -> LinearGradient {
      LinearGradient(
        stops: [
          .init(color: LLA.Color.bg.opacity(0), location: 0),
          .init(color: LLA.Color.bg.opacity(opacity), location: stop),
          .init(color: LLA.Color.bg.opacity(opacity), location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }
  }
#endif
