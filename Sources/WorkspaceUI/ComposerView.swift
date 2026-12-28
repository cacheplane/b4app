import SwiftUI
import WorkspaceProtocol

/// Draft text, Send, and Stop. One active turn per thread; the draft is kept locally, never queued
/// into the provider (spec 3.3). While a Codex or Claude Code turn runs or waits, a send joins that
/// turn (it steers it); otherwise the draft waits for the turn to finish. The field itself is
/// `ComposerField` (D-061), or on a compact width the glass cluster `GlassComposer`, whose ＋ holds the
/// picker row's menus (D-288); this view puts a thread's banners, relay lines, and turn row around it
/// and supplies send or stop as its trailing control. On the Mac the model and the permission are in the
/// field too, beside one button that is Send or Stop (`FieldPickers`, `FieldButton`), and nothing is under it.
struct ComposerView: View {
  @Bindable var model: WorkspaceModel
  // Keep the transcript out of the editor's inputs. A message edit
  // need not rebuild the glass, pickers, slash completions and send controls.
  private let thread: ConversationThread
  private let activeTurn: Turn?
  private let openWork: Int
  /// The previous draft is display-only while its title leaves the screen.
  private let frozenDraft: String?
  #if os(iOS)
    /// What waits for the owner stands over the field too, in one place with what the composer says there.
    private let docked: DockedCards?
  #else
    /// Which of the two pickers' choices wait for the next turn.
    private let nextTurn: NextTurn
    /// What the thread waits on the owner for: the card says it, and the field may answer it.
    private let pending: WorkCard.Pending
    @State private var fieldWidth: CGFloat = 0
    @State private var stopHold = StopHoldBox()
    /// Set when Stop's hold runs out, which draws the button again.
    @State private var stopHoldEnded: Date?
    /// The same, for an answer that is typed.
    @State private var answerHoldEnded: Date?
  #endif
  @FocusState private var focused: Bool
  /// The `/` completions for this thread.
  @State private var slash: SlashController
  /// Counts the times the error's details were opened, to scroll to them.
  @State private var openedDetails = 0
  /// The last error that was laid out. Another is new.
  @State private var seenError: String?
  /// How far Dynamic Type has grown the draft text; the button follows it like the field does.
  @ScaledMetric(relativeTo: .callout) private var growth: CGFloat = 1
  #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
  #endif

  #if os(iOS)
    init(
      model: WorkspaceModel, detail: ThreadDetail, frozenDraft: String? = nil, docked: DockedCards? = nil
    ) {
      self.docked = docked
      self.frozenDraft = frozenDraft
      self.model = model
      thread = detail.thread
      activeTurn = detail.activeTurn
      openWork = detail.openWork
      _slash = State(initialValue: SlashController(workspace: model, target: .thread(detail.thread.id)))
    }
  #else
    init(model: WorkspaceModel, detail: ThreadDetail, frozenDraft: String? = nil) {
      self.frozenDraft = frozenDraft
      self.model = model
      thread = detail.thread
      activeTurn = detail.activeTurn
      openWork = detail.openWork
      nextTurn = NextTurn.of(detail.thread, items: detail.items, activeTurn: detail.activeTurn)
      pending = WorkCard.Pending(detail)
      _slash = State(initialValue: SlashController(workspace: model, target: .thread(detail.thread.id)))
    }
  #endif

  /// The iPhone's glass cluster (D-288) in place of the field and the picker row: a compact width only.
  private var glass: Bool {
    #if os(iOS)
      sizeClass == .compact
    #else
      false
    #endif
  }

  /// What the round buttons are: Stop beside Send while a turn that takes a message runs or waits, or
  /// while only the agents a finished turn started still work; Stop in Send's place while any other
  /// turn is active; else Send.
  enum Controls: Equatable { case send, stop, sendAndStop }

  static func controls(activeTurn: Turn?, openWork: Int, steers: Bool) -> Controls {
    if let activeTurn { return steers && joins(activeTurn) ? .sendAndStop : .stop }
    return openWork > 0 ? .sendAndStop : .send
  }

  /// The runtime takes a message during its turn. The coordinator asks the adapter (`canSteer`); the UI
  /// cannot see that, so it goes by the connection's kind: Codex and Claude Code steer, B4 never does.
  static func steers(_ kind: ConnectionKind?) -> Bool { kind == .codex || kind == .claude }

  /// A turn that a send can join: running or waiting for the owner, with the runtime's own id (the
  /// coordinator steers only a turn the runtime has named). One being sent, stopping, or whose outcome
  /// is unknown still refuses a send, as before.
  static func joins(_ turn: Turn) -> Bool {
    (turn.status == .running || turn.status == .waitingForUser) && turn.nativeTurnId != nil
  }

  private var steers: Bool { Self.steers(model.connection(id: thread.connectionId)?.kind) }

  /// The active turn takes what is sent now.
  private var sendJoinsTurn: Bool { activeTurn.map { steers && Self.joins($0) } ?? false }

  private var canSend: Bool {
    #if os(macOS)
      if let asked = answered { return hasText && !isAnswerHeld && model.canRespond(requestId: asked.id) }
    #endif
    return takesMessage && !model.busy && hasText
  }

  #if os(macOS)
    private var asked: CardRequest? { inView(pending.asked) }

    private func inView(_ request: RuntimeRequest?) -> CardRequest? {
      guard model.drawsThreadCard, let request else { return nil }
      return CardRequest.of(request, item: nil, asking: model.asking(in: thread))
    }

    private var fieldAsk: FieldAsk {
      FieldAsk.of(
        asked: asked, aside: inView(pending.aside), asides: pending.asides.count, takesMessages: takesMessage)
    }

    /// The question came into view a moment ago: what is typed is no answer to it yet.
    private var isAnswerHeld: Bool {
      _ = answerHoldEnded
      return model.draftRole.since.map { Date.now.timeIntervalSince($0) < AnswerHold.interval } ?? false
    }

    /// The request what is typed answers, if it does.
    private var answered: CardRequest? {
      let target = fieldAsk.target
      guard model.draftRole.answers(target) else { return nil }
      return [asked, inView(pending.aside)].compactMap { $0 }.first { $0.id == target?.requestId }
    }
  #endif

  /// The agent could take a message now.
  private var takesMessage: Bool {
    (activeTurn == nil || sendJoinsTurn)
      && thread.continuity == .available
      && model.sendBlockedReason(for: thread) == nil
  }

  private var hasText: Bool {
    !(frozenDraft ?? model.composerText).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// The phone's Mac is offline or left the hub: the field is off, and its notice is the reason.
  private var unreachable: String? { model.controlsDisabledReason(for: thread) }

  /// The error the notice over the field says, unless the continuity banner already does.
  private var shownError: String? {
    Remediation.coveredByContinuity(model.lastFailure, continuity: thread.continuity) ? nil : model.lastError
  }

  var body: some View {
    #if os(iOS)
      FieldFirst {
        overField
        field
      }
    #else
      field
    #endif
  }

  /// The field and its choices; on the Mac also what the composer says over them.
  private var field: some View {
    VStack(alignment: .leading, spacing: LLA.Space.s) {
      #if os(macOS)
        notices
      #endif
      if glass {
        // The iPhone (D-288): the field and the picker row's menus in one glass cluster.
        #if os(iOS)
          GlassComposer(
            text: frozenDraft.map { .constant($0) } ?? $model.composerText,
            placeholder: placeholder, focused: $focused,
            onSlashKey: {
              frozenDraft == nil && slash.handle($0, text: $model.composerText) { chooseSlash() }
            },
            onReturn: { if canSend { send() } }, onSwipe: { side in Task { await model.moveTab(side) } },
            fieldDisabled: unreachable != nil, sharesRoom: shownError != nil || typeSize.isAccessibilitySize
          ) {
            ComposerPickerMenu(model: model, .thread(thread))
          } trailing: {
            sendOrStop
          }
          .slashCompletions(slash, placement: .above) { chooseSlash() }
          // The pager above does not page while the draft is being written.
          .preference(key: ComposerFocusKey.self, value: focused)
        #endif
      } else {
        #if os(macOS)
          // A hidden question's button, over the field: nothing is under it.
          if !model.drawsThreadCard, model.isQuestionCardHidden(threadId: thread.id) {
            QuestionChip(model: model, threadId: thread.id)
          }
        #endif
        ComposerField(
          text: $model.composerText, placeholder: placeholder, focused: $focused,
          measuresTrailing: Self.pickersInField,
          onSlashKey: { slash.handle($0, text: $model.composerText) { chooseSlash() } },
          onReturn: { if canSend { send() } }
        ) {
          #if os(macOS)
            HStack(spacing: LLA.Space.s) {
              FieldPickers(
                model: model, thread: thread, fieldWidth: fieldWidth, around: aroundPickers,
                turnRuns: activeTurn != nil, nextTurn: nextTurn, onChoice: { model.composerFocusRequest += 1 }
              )
              fieldButton
            }
          #else
            sendOrStop
          #endif
        }
        #if os(macOS)
          .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { fieldWidth = $0 }
          .task(id: stopHold.value.turnedAt) {
            guard let until = stopHold.value.until else { return }
            try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)))
            if !Task.isCancelled { stopHoldEnded = until }
          }
        #endif
        .slashCompletions(slash, placement: .above) { chooseSlash() }
        .disabled(unreachable != nil)
        #if os(iOS)
          // The iPad: the picker row, which names the place and the provider too.
          if model.isQuestionCardHidden(threadId: thread.id) {
            QuestionChip(model: model, threadId: thread.id)
          }
          ComposerPickerRow(model: model, .thread(thread))
        #endif
      }
    }
    .padding(.horizontal, LLA.Metrics.margin)
    .padding(.top, LLA.Space.s)
    .padding(.bottom, Self.bottomPadding)
    .frame(maxWidth: LLA.Metrics.column)
    .frame(maxWidth: .infinity)
    .onChange(of: frozenDraft ?? model.composerText) { old, new in slash.textChanged(from: old, to: new) }
    .onChange(of: thread.id, initial: true) { _, id in slash.target = .thread(id) }
    #if os(macOS)
      .onChange(of: DraftKey(target: fieldAsk.target, hasText: hasText), initial: true) { old, key in
        // The same twice is this field appearing: what it holds then was not typed for the question here, though
        // it may have been before the thread was left.
        if old == key { model.draftRole = DraftRole() }
        model.draftRole.note(key.target, hasText: key.hasText)
      }
      .task(id: model.draftRole.since) {
        guard let since = model.draftRole.since else { return }
        let left = AnswerHold.interval - Date.now.timeIntervalSince(since)
        try? await Task.sleep(for: .seconds(max(0, left)))
        if !Task.isCancelled { answerHoldEnded = since }
      }
    #endif
    // The palette closed, a command finished, or a menu under the field took a choice: writing resumes
    // where it was.
    .task(id: model.composerFocusRequest) {
      // Also on appearing: the request may be older than this view (the palette opened this thread).
      guard model.answeredComposerFocusRequest != model.composerFocusRequest else { return }
      model.answeredComposerFocusRequest = model.composerFocusRequest
      // The field may not take the cursor yet: it is still being laid out, or the closing palette's
      // field still has it. Ask until it does, for a third of a second at most.
      for _ in 0..<7 where !focused {
        focused = true
        try? await Task.sleep(for: .milliseconds(50))
      }
    }
  }

  #if os(macOS)
    private struct DraftKey: Equatable {
      var target: FieldAsk.Target?
      var hasText: Bool
    }
  #endif

  /// Pick the selected completion; a pick may clear the token from the draft or put the slash back.
  private func chooseSlash() {
    Task {
      switch await slash.choose() {
      case .text(let text): model.composerText = text
      case .send(let text):
        // A runtime command is a message. While a turn runs it waits in the draft, never a stop, and
        // never joins the turn: a runtime refuses a command mid-turn.
        model.composerText = text
        if canSend, activeTurn == nil {
          await model.send()
        } else {
          model.composerText = text + " "
          model.draftRole.putBack()
        }
      case nil: break
      }
    }
  }

  // MARK: Metrics

  static let line = ComposerField<EmptyView>.line
  static let control = ComposerField<EmptyView>.control
  static let textLeading = ComposerField<EmptyView>.textLeading

  private var scale: CGFloat { ComposerField<EmptyView>.scale(growth) }
  private var controlSize: CGFloat { Self.control * scale }

  #if os(iOS)
    private static let bottomPadding = LLA.Space.s
    private static let pickersInField = false
  #else
    private static let bottomPadding = LLA.Space.l
    private static let pickersInField = true

    /// What of the field's row is neither text nor picker: the text's leading inset, the gaps on both sides
    /// of the pickers, the button and its inset.
    private var aroundPickers: CGFloat {
      Self.textLeading + 2 * LLA.Space.s + (Self.control + ComposerField<EmptyView>.inset) * scale
    }
  #endif

  /// "Message Codex": the connection's label, or plain "Message", which is all the Mac says. On the phone,
  /// why it cannot send instead while its Mac is offline (the field is then off).
  private var placeholder: String {
    if let reason = unreachable { return reason }
    #if os(macOS)
      return fieldAsk.placeholder
    #else
      return model.connection(id: thread.connectionId).map { "Message \($0.label)" } ?? "Message"
    #endif
  }

  // MARK: Send and stop

  /// While completions show, Return picks one: a typed slash is never sent, and never stops a turn.
  private var chooseButton: some View {
    Button(slash.selected?.primary ?? "Choose", systemImage: Glyph.choose.symbol) { chooseSlash() }
      .buttonStyle(ComposerCircleStyle(diameter: controlSize, glyph: 13 * scale))
      .disabled(slash.selected?.isAvailable != true)
      .accessibilityIdentifier("slash-choose")
  }

  #if os(macOS)
    /// The Mac's one round button (`FieldButton`).
    @ViewBuilder private var fieldButton: some View {
      let button = FieldButton.of(
        FieldButton.Input(
          hasText: hasText, takesMessage: takesMessage || answered != nil, busy: model.busy,
          sending: model.sendingThreadId == thread.id, works: activeTurn != nil || openWork > 0,
          canStop: canStop))
      // Read here, so that the button is drawn again when the hold ends.
      let _ = stopHoldEnded
      let _ = stopHold.note(button, threadId: thread.id)
      if slash.isShowing {
        chooseButton
      } else {
        switch button {
        case .send: sendButton
        case .stop(let enabled): stopButton(disabled: !enabled || stopHold.holds)
        }
      }
    }

    /// There is something to stop, and it can be named.
    private var canStop: Bool {
      model.canStop(thread)
        && activeTurn.map { $0.nativeTurnId != nil && $0.status != .stopping && $0.status != .reconciling }
          ?? true
    }
  #endif

  /// Send, or Stop while a turn runs: one round button in the same place, as in ChatGPT.
  @ViewBuilder private var sendOrStop: some View {
    if slash.isShowing {
      chooseButton
    } else {
      switch Self.controls(activeTurn: activeTurn, openWork: openWork, steers: steers) {
      case .stop:
        stopButton(
          disabled: activeTurn.map {
            $0.nativeTurnId == nil || $0.status == .stopping || $0.status == .reconciling
              || !model.canStop(thread)
          } ?? true)
      case .sendAndStop:
        HStack(spacing: LLA.Space.s) {
          stopButton(
            disabled: !model.canStop(thread) || activeTurn.map { $0.nativeTurnId == nil } == true)
          sendButton
        }
      case .send:
        HStack(spacing: LLA.Space.s) { sendButton }
      }
    }
  }

  private func stopButton(disabled: Bool) -> some View {
    Button("Stop", systemImage: Glyph.stop.symbol) { Task { await model.stop() } }
      .buttonStyle(ComposerCircleStyle(diameter: controlSize, glyph: 11 * scale))
      .disabled(disabled)
      .accessibilityIdentifier("stop")
  }

  private var sendButton: some View {
    Button("Send", systemImage: Glyph.send.symbol, action: send)
      .buttonStyle(ComposerCircleStyle(diameter: controlSize, glyph: 15 * scale))
      .disabled(!canSend)
      .accessibilityIdentifier("send")
  }

  private func send() {
    guard frozenDraft == nil else { return }
    #if os(macOS)
      if let asked = answered, let question = asked.question {
        Task { await model.giveTyped(question, requestId: asked.id) }
        return
      }
    #endif
    Task { await model.send() }
  }

  // MARK: Above the field

  /// What the field cannot say itself: an error, the phone's relay, why nothing can be sent, the running turn.
  /// The Mac's card says all but the phone's part (`CardProblem`).
  @ViewBuilder private var notices: some View {
    if model.drawsThreadCard {
      relayLines
    } else {
      ownNotices
    }
  }

  @ViewBuilder private var ownNotices: some View {
    if let error = shownError {
      ThreadErrorNotice(error: error, failure: model.lastFailure, remedy: model.remediation) { action in
        Task { await model.perform(action) }
      } dismiss: {
        model.lastError = nil
      } detailsOpened: {
        openedDetails += 1
      }
      .id(ThreadErrorNotice.id)
    }
    relayLines
    if let reason = model.runtimeUnavailableReason(for: thread) {
      Text(reason)
        .llaCaption()
        .lineLimit(2)
        .padding(.horizontal, Self.textLeading)
        .accessibilityLabel(reason)
        .accessibilityIdentifier(
          model.connection(id: thread.connectionId)?.kind == .b4
            ? "historical-read-only-reason" : "runtime-unavailable-reason")
      if WorkspaceDevice.managesWorkspace {
        Button("Open Connections") { model.openSettings(.connections) }
          .buttonStyle(.llaLink)
          .padding(.horizontal, Self.textLeading)
      }
    }
    if let turn = activeTurn { turnRow(turn) }
  }

  #if os(iOS)
    /// The requests, then what the composer says, from the error, its first part, down: each scrolls in its share
    /// of the room, or all of it in one (`OverField`).
    private var overField: some View {
      ScrollViewReader { scroll in
        OverField {
          docked
          Group(subviews: notices) { parts in
            if !parts.isEmpty {
              SharedRoom {
                ScrollView {
                  VStack(alignment: .leading, spacing: LLA.Space.s) { parts }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Inside, so that a card's border is whole.
                    .padding(.horizontal, LLA.Metrics.margin)
                    .padding(.top, LLA.Space.s)
                    .padding(.bottom, 1)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicatorsFlash(trigger: shownError)
              }
              .padding(.bottom, -1)
              .frame(maxWidth: LLA.Metrics.column)
              .frame(maxWidth: .infinity)
              .dockedError(isNew: shownError != nil && shownError != seenError)
            }
          }
        }
        .onChange(of: openedDetails) {
          withAnimation { scroll.scrollTo(ThreadErrorNotice.detailsID, anchor: .top) }
        }
        // A new error is seen once it is laid out: in the scroll of its own place, and in the one around all
        // (`DockedDrawing.move`).
        .task(id: shownError) {
          seenError = shownError
          guard shownError != nil else { return }
          scroll.scrollTo(ThreadErrorNotice.id, anchor: .top)
        }
      }
    }
  #endif

  /// The line above the field while a turn is active, in the thread header's words: what is sent now
  /// joins a turn that takes a message (`steers`, running or waiting), else the draft waits for it.
  static func turnNote(for status: TurnStatus, steers: Bool) -> String {
    let state =
      switch status {
      case .submitting: "A turn is being sent."
      case .running: "A turn is running."
      case .waitingForUser: "The turn is waiting for you."
      case .stopping: "A turn is stopping."
      case .reconciling: "A turn's outcome is unknown."
      case .terminal: "A turn is finishing."
      }
    if steers, status == .running || status == .waitingForUser { return state + " What you send joins it." }
    return state + " Your draft stays here until it finishes."
  }

  /// The note for `turn`: it says the message joins only a turn that takes one (`joins`), as Send does.
  static func turnNote(for turn: Turn, steers: Bool) -> String {
    turnNote(for: turn.status, steers: steers && joins(turn))
  }

  /// What the running turn means for the draft, and the reconcile pair when its outcome is unknown.
  /// The words line up with the text inside the field.
  private func turnRow(_ turn: Turn) -> some View {
    // Two lines at most on the Mac, whose smallest window must still fit the detail
    // (`DetailMinimumSizeTests`); the phone wraps it whole, for large text.
    let words =
      model.activeTurnLabel(for: thread) ?? Self.turnNote(for: turn, steers: steers)
    let text = Text(words)
      .llaCaption()
      #if os(macOS)
        .lineLimit(2)
      #else
        .fixedSize(horizontal: false, vertical: true)
      #endif
    return Group {
      if turn.status == .reconciling {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: LLA.Space.s) {
            text
            Spacer(minLength: LLA.Space.s)
            reconcileButtons
          }
          VStack(alignment: .leading, spacing: LLA.Space.s) {
            text
            HStack(spacing: LLA.Space.s) { reconcileButtons }
          }
        }
      } else {
        text
      }
    }
    .padding(.horizontal, Self.textLeading)
  }

  @ViewBuilder private var reconcileButtons: some View {
    Button("Check again") { Task { await model.reconcileThread(id: thread.id) } }
      .buttonStyle(.llaSecondary)
      .disabled(model.busy)
      .accessibilityIdentifier("check-again")
    Button("Abandon turn", role: .destructive) {
      Task { await model.abandonTurn(threadId: thread.id) }
    }
    .buttonStyle(.llaDanger)
    .disabled(model.busy || !model.canAbandon(thread))
    .help("Give up on this turn's unknown outcome so the thread can take a new message. Nothing is re-sent.")
    .accessibilityIdentifier("abandon")
  }

  /// The phone's relay, in one caption line each: Stop waiting for the Mac or not confirmed, and a
  /// refused send's reason in place of its message (which the transcript no longer shows).
  @ViewBuilder private var relayLines: some View {
    // Visible whether or not there is a draft, while the phone's own link is down.
    if let connecting = model.hubLinkNotice {
      relayLine(connecting, danger: false, waiting: true).accessibilityIdentifier("hub-link")
    }
    if let stop = model.stopStates[thread.id] {
      relayLine(stop.label, danger: stop != .waiting, waiting: stop == .waiting)
        .accessibilityIdentifier("stop-state")
    }
    if case .refused? = model.pendingSends[thread.id]?.state,
      let reason = model.sendStatus(for: thread.id)
    {
      relayLine(reason, danger: true, waiting: false).accessibilityIdentifier("send-refused")
      if model.canRestartAndSend(threadId: thread.id) {
        Button("Restart and send") { Task { await model.send(allowRestart: true) } }
          .buttonStyle(.llaLink)
          .disabled(
            model.busy || model.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          )
          .accessibilityIdentifier("restart-and-send")
      }
    }
  }

  private func relayLine(_ text: String, danger: Bool, waiting: Bool) -> some View {
    HStack(spacing: LLA.Space.s) {
      if waiting { ProgressView().controlSize(.mini).accessibilityHidden(true) }
      Text(text)
        .font(LLAFont.caption)
        .foregroundStyle(danger ? LLA.Color.danger : LLA.Color.muted)
        .fixedSize(horizontal: false, vertical: true)
    }
    // The phone already gets its page gutter from ComposerView; do not add it a second time.
    #if os(macOS)
      .padding(.horizontal, Self.textLeading)
    #endif
    .accessibilityElement(children: .combine)
  }

}

/// The composer's round button: an ink circle (32 pt at the default text size) with the symbol in the
/// background colour, and a target 12 pt larger (44 pt). Disabled, it recedes to a raised-surface circle with a ghost symbol rather than a
/// faded ink one, so it reads as unavailable, not pressed.
struct ComposerCircleStyle: ButtonStyle {
  let diameter: CGFloat
  /// The symbol's point size: 15 for the arrow, 11 for the stop square, which reads larger.
  let glyph: CGFloat
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    Self.face(configuration.label, diameter: diameter, glyph: glyph, enabled: isEnabled)
      .opacity(configuration.isPressed ? 0.75 : 1)
      .contentShape(Circle().inset(by: -(ComposerView.line - ComposerView.control) / 2))
  }

  /// The circle alone, for a field that only looks like the composer (the iPhone list's "New thread").
  static func face(_ label: some View, diameter: CGFloat, glyph: CGFloat, enabled: Bool) -> some View {
    label
      .labelStyle(.iconOnly)
      .font(.system(size: glyph, weight: GlyphRole.controlOnFill(glyph).spec.weight))
      .foregroundStyle(enabled ? LLA.Color.bg : LLA.Color.ghost)
      .frame(width: diameter, height: diameter)
      .background(Circle().fill(enabled ? LLA.Color.ink : LLA.Color.surfaceRaised))
  }
}
