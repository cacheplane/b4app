import SwiftUI
import UniformTypeIdentifiers
import WorkspaceProtocol

/// A new thread from a blank composer (the new-thread composer spec, "The Mac" and "The iPhone"):
/// a headline, the field, the row of choices under it (small menus, `ComposerChoicesRow`, on the Mac and the
/// iPhone; on the iPad the picker row), and the draft's start status. Nothing exists until Send, which creates the
/// thread, starts its first turn, and opens it. The draft is the device's one `newThreadDraft`, so
/// its text and choices outlive this screen.
///
/// The Mac (and any regular width) centres the headline and the field in the reading column, the
/// headline centred over the field (the thread list and environments design, "Starting a thread");
/// a compact width pins them to the bottom, the field in glass (`GlassComposer`, D-288), above the keyboard
/// or, while it is down, the open tabs, under the "New thread" title. There a tap or a drag down on the empty
/// space or the headline puts the keyboard away, and it stays away until the field is tapped. The Mac's
/// folder opens the place palette over this view, which it veils.
struct NewThreadView: View {
  @Bindable var model: WorkspaceModel
  @FocusState private var focused: Bool
  /// The `/` completions for the draft.
  @State private var slash: SlashController
  /// Where the field's words end, from this view's top: the horizon stays clear of them.
  @State private var contentBottom: CGFloat?
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  #if os(macOS)
    @State private var placesOpen: Bool
    @State private var choosingFolder = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.floatsPalettes) private var floatsPalettes
  #endif
  /// How far Dynamic Type has grown the draft text; the send button follows it like the field does.
  @ScaledMetric(relativeTo: .callout) private var growth: CGFloat = 1
  #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The phone's "Start in" sheet, opened from the row's folder.
    @State private var showingPlaces = false
  #endif

  /// The words over the field.
  static let headline = "Let's get started"

  /// `placesOpen` shows the place palette from the start (the Mac; for snapshots).
  init(model: WorkspaceModel, placesOpen: Bool = false) {
    self.model = model
    _slash = State(initialValue: SlashController(workspace: model, target: .draft))
    #if os(macOS)
      _placesOpen = State(initialValue: placesOpen)
    #endif
  }

  private var draft: NewThreadDraft { model.newThreadDraft }

  var body: some View {
    let draft = self.draft
    VStack(spacing: 0) {
      if let notice {
        hostNotice(notice)
        if notice.kind != .reconnecting { Hairline() }
      }
      #if os(iOS)
        if compact {
          // Takes only the room every other part leaves, as a `Spacer` does.
          puttingKeyboardAway(Color.clear.background { horizonOverWords(draft) })
            .accessibilityHidden(true).layoutPriority(-1)
          // Whole, on one line, or not at all: the field, its choices and the notice have the room first.
          let headline = heading.padding(.horizontal, LLA.Metrics.margin)
          ViewThatFits(in: .vertical) {
            puttingKeyboardAway(headline)
            puttingKeyboardAway(headline.lineLimit(1))
            Color.clear.frame(height: 0).accessibilityHidden(true)
          }
          .frame(maxWidth: LLA.Metrics.column)
          .layoutPriority(-0.75)
        }
      #endif
      if !compact { Spacer(minLength: 0) }
      composer(draft)
        .padding(.horizontal, LLA.Metrics.margin)
        .padding(.bottom, compact ? LLA.Space.s : 0)
        .frame(maxWidth: LLA.Metrics.column)
        .onGeometryChange(for: CGFloat.self) {
          $0.frame(in: .named(Self.space)).maxY
        } action: {
          contentBottom = $0
        }
      if !compact { Spacer(minLength: 0) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .coordinateSpace(.named(Self.space))
    .background { if !compact { horizon(draft) } }
    .background(LLA.Color.bg)
    .slashCompletionsHost()
    #if os(macOS)
      .blur(radius: placesOpen ? 8 : 0)
      // Under the palette the composer takes no keys (Tab cannot reach it) and is not read out.
      .disabled(placesOpen)
      .accessibilityHidden(placesOpen)
      .overlay { if placesOpen { places(draft) } }
      // In the app the palette itself is in a panel over the veil, so a short window does not cut it.
      .background(
        FloatingPanel(
          isPresented: placesOpen && floatsPalettes,
          size: CGSize(width: PlacePaletteView.width, height: PlacePaletteView.fullHeight),
          placement: .centered, cornerRadius: PlacePaletteView.radius, continuousCorners: false,
          dismissesOnResign: !choosingFolder, dismiss: { closePlaces() }
        ) {
          PlacePaletteView(
            model: model, draft: draft, close: closePlaces, chooseFolder: { choosingFolder = true })
        }
      )
      .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: placesOpen)
      // Search opens over this view: the palette gives way and leaves the focus to it.
      .onChange(of: model.showSearch) { _, shown in if shown { placesOpen = false } }
      .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
        guard case .success(let url) = result else { return }
        draft.chooseFolder(NewThreadDraft.folderPath(of: url))
        focused = true
      }
    #endif
    .navigationTitle("New thread")
    #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
    #endif
    // The draft may have been made before the environments and connections loaded, or its choice may have
    // gone away since: keep what is still offered and fill in the rest.
    .onAppear {
      draft.refreshChoices()
      focused = true
    }
    .onChange(of: model.environments) { draft.refreshChoices() }
    .onChange(of: model.connections) { draft.refreshChoices() }
    // ⌘N, the top bar's New thread, or "New thread here": an open palette gives way to the composer.
    .onChange(of: model.newThreadFocusRequest) {
      #if os(macOS)
        // The palette's dismissal asks for focus as it closes; the folder panel it opened keeps it
        // until the importer answers.
        if choosingFolder { return }
        placesOpen = false
      #endif
      focused = true
    }
    #if os(macOS)
      // The panel closing by a choice, a failure or a cancel returns the cursor to the field.
      .onChange(of: choosingFolder) { _, open in if !open { focused = true } }
      // The "Choose folder…" command: the panel is this view's own, so the places list gives way.
      // No `initial: true`, on purpose: a view made after an old request must not open the panel.
      .onChange(of: model.chooseFolderRequest) {
        placesOpen = false
        choosingFolder = true
      }
    #endif
    // A start accepted later (a retry, a lookup) did not open its thread; open it now.
    .onChange(of: draft.finished) { _, finished in
      guard finished else { return }
      #if os(macOS)
        placesOpen = false
      #endif
      Task { await draft.openStartedThread() }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("new-thread")
  }

  private static let space = "new-thread"

  private func horizon(_ draft: NewThreadDraft) -> some View {
    GeometryReader { room in
      NewThreadHorizon(
        top: HorizonPlace.top(
          height: room.size.height, contentBottom: contentBottom,
          contrast: contrast == .increased, reduceTransparency: reduceTransparency),
        isShown: draft.text.isEmpty)
    }
  }

  #if os(iOS)
    /// The iPhone's: in the empty space itself, so it moves with the words as the keyboard comes and goes.
    private func horizonOverWords(_ draft: NewThreadDraft) -> some View {
      GeometryReader { room in
        NewThreadHorizon(
          top: HorizonPlace.top(
            over: room.size, contrast: contrast == .increased, reduceTransparency: reduceTransparency),
          isShown: draft.text.isEmpty, shaded: false)
      }
    }
  #endif

  #if os(macOS)
    /// The veil (the window colour at 60% over the blurred view; a click on it closes) and the palette
    /// centred on it, rising in and leaving faster.
    private func places(_ draft: NewThreadDraft) -> some View {
      ZStack {
        LLA.Color.bg.opacity(0.6)
          .contentShape(Rectangle())
          .onTapGesture { closePlaces() }
          .accessibilityHidden(true)
          .transition(reduceMotion ? .identity : .opacity)
        if !floatsPalettes {
          PlacePaletteView(
            model: model, draft: draft, close: closePlaces, chooseFolder: { choosingFolder = true }
          )
          // Its top stays put while the filter shortens the list.
          .frame(height: PlacePaletteView.fullHeight, alignment: .top)
          .transition(
            reduceMotion
              ? .identity
              : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 10)).combined(with: .scale(scale: 0.98))
                  .animation(.easeOut(duration: 0.2)),
                removal: .opacity.animation(.easeIn(duration: 0.12))))
        }
      }
    }

    private func closePlaces() {
      placesOpen = false
      focused = true
    }
  #endif

  #if os(iOS)
    /// At the accessibility text sizes the phone's three lines of choices are the room the `/` list needs over
    /// the field, and it lists the same choices: they step aside while it shows. With the keyboard down there
    /// is room for both.
    private var choicesStepAside: Bool { typeSize.isAccessibilitySize && focused }

    /// The empty space and the headline: the two places with nothing to press. Everything else on the screen
    /// lies beside or over them, never inside, so it keeps its own touches.
    private func puttingKeyboardAway(_ content: some View) -> some View {
      content
        .contentShape(Rectangle())
        .tapPutsKeyboardAway(while: focused)
        .dragDownPutsKeyboardAway(while: focused)
    }
  #endif

  private var compact: Bool {
    #if os(iOS)
      sizeClass == .compact
    #else
      false
    #endif
  }

  /// The phone's notice about the Mac that owns the environment: offline, left the hub, or reconnecting.
  private var notice: HostNoticeMessage? { draft.environment.flatMap(model.startNotice(for:)) }

  /// On the phone it takes the room the composer leaves. With too little it scrolls there, so the field stays over
  /// the keyboard, and a tap on it puts the keyboard away, since no empty space is left for that. Why a start
  /// failed is the newer word: with that under the choices this has only what is left, however little.
  @ViewBuilder private func hostNotice(_ notice: HostNoticeMessage) -> some View {
    #if os(iOS)
      if compact {
        SharedRoom(least: draft.statusIsFailure ? 0 : SharedRoom.least) {
          ViewThatFits(in: .vertical) {
            HostNotice(message: notice)
            ScrollView { HostNotice(message: notice) }.tapPutsKeyboardAway(while: focused)
          }
        }
        .layoutPriority(-0.5)
      } else {
        HostNotice(message: notice)
      }
    #else
      HostNotice(message: notice)
    #endif
  }

  /// No text here is `fixedSize(vertical:)`: the split view measures this column at zero width, where a
  /// fixed-height wrapped line grows one character per line, and that minimum made the split view
  /// taller than the window (D-047). The texts still wrap whenever there is room.
  private func composer(_ draft: NewThreadDraft) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      #if os(iOS)
        if compact {
          // The iPhone (D-288): the field in glass with no ＋, and its choices in the row under it, whose
          // folder opens the "Start in" sheet.
          GlassComposer(
            text: Bindable(draft).text, placeholder: placeholder(draft), focused: $focused,
            onSlashKey: { slash.handle($0, text: Bindable(draft).text) { chooseSlash(draft) } },
            onReturn: { if draft.canSend { Task { await draft.send() } } }, onSwipe: { _ in },
            sharesRoom: notice != nil || draft.statusIsFailure, hideKeyboard: putKeyboardAway
          ) {
            send(draft)
          }
          // Above, as in a thread: a short list that fit below would cover the choices.
          .slashCompletions(slash, placement: .above, leavesAtOnce: choicesStepAside) { chooseSlash(draft) }
          .onChange(of: draft.text) { old, new in slash.textChanged(from: old, to: new) }
          .placeSheet(for: .draft(draft), isPresented: $showingPlaces)
          if !(choicesStepAside && slash.isShowing) {
            ComposerChoicesRow(
              model: model, .draft(draft), style: .phone, openPlaces: { showingPlaces = true }
            )
            .padding(.top, LLA.Space.xs)
          }
          // Next to the keyboard, so in a small room it scrolls there.
          Group(subviews: statusLine(draft)) { line in
            if !line.isEmpty { SharedRoom { ScrollView { line }.scrollBounceBehavior(.basedOnSize) } }
          }
          // The open threads, with no gap: no tab is on screen here.
          if model.tabsEnabled {
            ThreadTabStrip(model: model, hidden: focused, topPadding: LLA.Space.s)
          }
        }
      #endif
      if !compact {
        heading
        field(draft)
      }
    }
  }

  private var heading: some View {
    Text(Self.headline)
      .llaDisplay()
      .multilineTextAlignment(compact ? .leading : .center)
      .frame(maxWidth: .infinity, alignment: compact ? .leading : .center)
      .padding(.horizontal, LLA.Space.xs)
      .padding(.bottom, LLA.Space.l)
  }

  /// The field and, under it, the row of choices (the Mac's small menus, the iPad's pickers) and the start
  /// status.
  @ViewBuilder private func field(_ draft: NewThreadDraft) -> some View {
    ComposerField(
      text: Bindable(draft).text, placeholder: placeholder(draft), focused: $focused,
      onSlashKey: { slash.handle($0, text: Bindable(draft).text) { chooseSlash(draft) } },
      onReturn: { if draft.canSend { Task { await draft.send() } } }
    ) {
      send(draft)
    }
    // Below the field, over its choices, so the headline above never moves.
    .slashCompletions(slash, placement: .below) { chooseSlash(draft) }
    .onChange(of: draft.text) { old, new in slash.textChanged(from: old, to: new) }
    #if os(macOS)
      choiceLines(draft)
    #else
      ComposerPickerRow(model: model, .draft(draft))
        .padding(.top, LLA.Space.s)
      statusLine(draft)
    #endif
  }

  #if os(macOS)
    /// On the Mac: the small menus where the iPad's picker row is. "Starting…" takes their place while it
    /// runs; a failed start sits under them, since they stay so the folder can be changed to fix it. Why
    /// Send is off is about the folder, so it goes under them too, unless a failure is showing.
    @ViewBuilder private func choiceLines(_ draft: NewThreadDraft) -> some View {
      let failure = draft.statusIsFailure
      if draft.status != nil, !failure {
        // As tall as the menus, which pad their words by this much: the field above does not move.
        statusLine(draft).padding(.vertical, LLA.Space.xs)
      } else {
        ComposerChoicesRow(
          model: model, .draft(draft), style: .mac, openPlaces: { placesOpen = true },
          onChoice: { focused = true }
        )
        .padding(.top, LLA.Space.s)
        if failure {
          statusLine(draft)
        } else if let reason = draft.blockedReason, notice == nil {
          reasonLine(reason)
        }
      }
    }

  #endif

  /// "Message Claude Code": the chosen connection's label, or plain "Message".
  private func placeholder(_ draft: NewThreadDraft) -> String {
    draft.connection.map { "Message \($0.label)" } ?? "Message"
  }

  private func chooseSlash(_ draft: NewThreadDraft) {
    Task {
      switch await slash.choose() {
      case .text(let text): draft.text = text
      case .send(let text):
        // A runtime command is the new thread's first message, when the draft can start one.
        draft.text = text
        if draft.canSend { await draft.send() } else { draft.text = text + " " }
      case nil: break
      }
    }
  }

  @ViewBuilder private func send(_ draft: NewThreadDraft) -> some View {
    let scale = ComposerField<EmptyView>.scale(growth)
    let style = ComposerCircleStyle(
      diameter: ComposerField<EmptyView>.control * scale, glyph: (slash.isShowing ? 13 : 15) * scale)
    if slash.isShowing {
      // While completions show, Return picks one: a typed slash never starts a thread.
      Button(slash.selected?.primary ?? "Choose", systemImage: Glyph.choose.symbol) { chooseSlash(draft) }
        .buttonStyle(style)
        .disabled(slash.selected?.isAvailable != true)
        .accessibilityIdentifier("slash-choose")
    } else {
      Button("Send", systemImage: Glyph.send.symbol) { Task { await draft.send() } }
        .buttonStyle(style)
        .disabled(!draft.canSend)
        .accessibilityIdentifier("send")
    }
  }

  /// "Starting…" or why the start did not go through; otherwise why Send is off, unless the notice
  /// above already says it.
  @ViewBuilder private func statusLine(_ draft: NewThreadDraft) -> some View {
    if let status = draft.status {
      HStack(spacing: LLA.Space.s) {
        if draft.submitting { ProgressView().controlSize(.mini).accessibilityHidden(true) }
        Text(status)
          .font(LLAFont.caption)
          .foregroundStyle(draft.statusIsFailure ? LLA.Color.danger : LLA.Color.muted)
      }
      .padding(.horizontal, ComposerField<EmptyView>.textLeading)
      .padding(.top, LLA.Space.s)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("new-thread-status")
    } else if let reason = draft.blockedReason, notice == nil {
      reasonLine(reason)
    }
  }

  private func reasonLine(_ reason: String) -> some View {
    Text(reason)
      .llaCaption()
      .padding(.horizontal, ComposerField<EmptyView>.textLeading)
      .padding(.top, LLA.Space.s)
      .accessibilityIdentifier("new-thread-reason")
  }
}
