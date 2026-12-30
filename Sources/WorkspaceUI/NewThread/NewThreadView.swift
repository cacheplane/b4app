import SwiftUI
import UniformTypeIdentifiers
import WorkspaceProtocol

/// A new thread from a blank composer (the new-thread composer spec, "The Mac" and "The iPhone"):
/// a greeting (`Greeter`), the field, its choices (small menus, `ComposerChoicesRow`, on the Mac and the
/// iPhone; on the iPad the picker row), and the draft's start status. Nothing exists until Send, which creates the
/// thread, starts its first turn, and opens it. The draft is the device's one `newThreadDraft`, so
/// its text and choices outlive this screen.
///
/// At rest there is only the greeting, the field and the horizon; the choices come once the owner starts
/// (`NewThreadStage`).
///
/// The Mac (and any regular width) centres the greeting and the field in the reading column, the choices under the
/// field, whose room is always kept; a compact width has the greeting as the screen's title and the field at the
/// bottom, in glass (`GlassComposer`, D-288) with the choices inside, above the keyboard or, while it is down, the
/// open tabs. There a tap or a drag down on the empty space puts the keyboard away and the page to rest, and it
/// stays so until the field is tapped. The Mac's folder opens the place palette over this view, which it veils.
struct NewThreadView: View {
  @Bindable var model: WorkspaceModel
  @FocusState private var focused: Bool
  /// The `/` completions for the draft.
  @State private var slash: SlashController
  /// Where the field's words end, from this view's top: the horizon stays clear of them.
  @State private var contentBottom: CGFloat?
  /// The field, and the end of the line over it all, from the same place.
  @State private var fieldFrame = CGRect.null
  @State private var noticeBottom: CGFloat = 0
  /// Nil until something has happened: the draft then says (its text is not read as this view is made, or the view
  /// over it would be drawn again for each letter).
  @State private var changedStage: NewThreadStage?
  @State private var origin = PageOrigin()
  /// Picked as the page opens, and kept while it is open.
  @State private var greeting: Greeting?
  /// The projects' capsules on the horizon (not at a compact width).
  @State private var capsules = CapsuleDesk()
  @Environment(\.calendar) private var calendar
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  #if os(macOS)
    @State private var placesOpen: Bool
    @State private var choosingFolder = false
    /// The thread list's popover stands over the page's edge.
    @Environment(SidebarPeek.self) private var peek: SidebarPeek?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.floatsPalettes) private var floatsPalettes
  #endif
  /// How far Dynamic Type has grown the draft text; the send button follows it like the field does.
  @ScaledMetric(relativeTo: .callout) private var growth: CGFloat = 1
  #if os(iOS)
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The phone's "Start in" sheet, opened from the row's folder.
    @State private var showingPlaces = false
  #endif

  /// `placesOpen` shows the place palette from the start (the Mac), `greeting` says these words, and `isStarted` opens
  /// the page started: for snapshots and tests.
  init(model: WorkspaceModel, placesOpen: Bool = false, greeting: Greeting? = nil, isStarted: Bool = false) {
    self.model = model
    _greeting = State(initialValue: greeting)
    _changedStage = State(initialValue: isStarted ? NewThreadStage(draft: "started") : nil)
    _slash = State(initialValue: SlashController(workspace: model, target: .draft))
    #if os(macOS)
      _placesOpen = State(initialValue: placesOpen)
    #endif
  }

  private var draft: NewThreadDraft { model.newThreadDraft }
  private var stage: NewThreadStage { changedStage ?? NewThreadStage(draft: draft.text) }

  private func take(_ event: NewThreadStage.Event) {
    var stage = stage
    _ = stage.take(event)
    if stage != changedStage { changedStage = stage }
  }

  private var showsOptions: Bool {
    #if os(macOS)
      let reachesByKey = voiceOver || NSApplication.shared.isFullKeyboardAccessEnabled
    #else
      let reachesByKey = voiceOver || switchControl
    #endif
    return NewThreadStage.showsOptions(
      isStarted: stage.isStarted, needsFixing: draft.statusIsFailure || draft.optionsCanUnblock,
      reachesByKey: reachesByKey)
  }

  /// The field's own way to them, while they do not show.
  private var showOptions: (@MainActor () -> Void)? {
    if showsOptions { return nil }
    return { take(.fieldPressed) }
  }

  /// A press on the page. The line over the field, and what is under the field, are neither the field nor outside it.
  private func pressed(at point: CGPoint) {
    #if os(macOS)
      guard !placesOpen, !choosingFolder, peek?.covers(origin.on(point)) != true else { return }
    #endif
    if capsules.shelf.open != nil {
      if capsules.holds(point) { return }
      capsules.shelf.close()
      // It only closes, unless it was to write.
      guard fieldFrame.contains(point) else { return }
    }
    guard !fieldFrame.isNull else { return }
    if slash.isShowing, slash.frame.contains(point) { return }
    if fieldFrame.contains(point) { return take(.fieldPressed) }
    let options = CGRect(
      x: fieldFrame.minX, y: fieldFrame.maxY, width: fieldFrame.width,
      height: max((contentBottom ?? 0) - fieldFrame.maxY, 0))
    guard point.y >= noticeBottom, !options.contains(point) else { return }
    slash.close()
    take(.pressedOutside)
  }

  /// The keys of the `/` list; then Esc closes an open capsule, or rests a started page.
  private func takesKey(_ key: SlashKey) -> Bool {
    if slash.handle(key, text: Bindable(draft).text, choose: { chooseSlash(draft) }) { return true }
    if key == .escape, capsules.shelf.open != nil {
      capsules.shelf.close()
      return true
    }
    guard key == .escape, stage.isStarted else { return false }
    take(.escaped)
    #if os(iOS)
      if compact { putKeyboardAway() }
    #endif
    return true
  }

  var body: some View {
    let draft = self.draft
    VStack(spacing: 0) {
      if let notice {
        hostNotice(notice)
          .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .named(Self.space)).maxY
          } action: {
            noticeBottom = $0
          }
          .onDisappear { noticeBottom = 0 }
          // Outermost, or the field has to share with it.
          .layoutPriority(compact ? -0.5 : 0)
        if notice.kind != .reconnecting { Hairline() }
      }
      #if os(iOS)
        if compact {
          // Takes only the room every other part leaves, as a `Spacer` does.
          puttingKeyboardAway(Color.clear.lightPlace(.room))
            .accessibilityHidden(true).layoutPriority(-1)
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
    .modifier(HearsPresses(space: Self.space, isOn: !compact, origin: origin, press: pressed))
    .backgroundPreferenceValue(LightPlaces.self) { horizon($0) }
    .background(LLA.Color.bg)
    .overlay {
      if !compact {
        GeometryReader { page in
          ProjectCapsulesView(
            model: model, desk: capsules, isShown: !stage.isStarted, page: page.size,
            contentBottom: contentBottom)
        }
      }
    }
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
      .toolbar {
        if compact { ToolbarItem(placement: .principal) { words.font(.headline).lineLimit(1) } }
      }
    #endif
    .background {
      if greeting?.claim != nil {
        GreetingWatch(model: model, greeting: $greeting, calendar: calendar)
      }
    }
    // The draft may have been made before the environments and connections loaded, or its choice may have
    // gone away since: keep what is still offered and fill in the rest.
    .onAppear {
      if greeting == nil {
        greeting = model.greeter.next(at: .now, calendar: calendar, work: model.workNow)
      }
      if changedStage == nil { changedStage = stage }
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
    .environment(\.showComposerOptions, showOptions)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("new-thread")
  }

  private static let space = "new-thread"

  /// The page's light, behind it all. Its places come with the layout, not a pass later, so it moves in the same
  /// movement as the field when the keyboard comes or goes.
  private func horizon(_ places: [LightPlaces.Place: Anchor<CGRect>]) -> some View {
    GeometryReader { page in
      let plain = contrast == .increased || reduceTransparency
      let room = places[.room].map { page[$0] }
      let top =
        compact
        ? room.flatMap { room in
          HorizonPlace.top(over: room.size, contrast: plain, reduceTransparency: plain).map { room.minY + $0 }
        }
        : HorizonPlace.top(
          height: page.size.height, contentBottom: contentBottom, contrast: plain, reduceTransparency: plain)
      NewThreadHorizon(
        top: top, field: plain ? nil : places[.field].map { page[$0] }, isGathered: stage.isStarted,
        shaded: !compact)
    }
  }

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

    /// The empty space, with nothing to press. Everything else on the screen lies beside or over it, never inside,
    /// so it keeps its own touches.
    private func puttingKeyboardAway(_ content: some View) -> some View {
      content
        .contentShape(Rectangle())
        .tapPutsKeyboardAway(while: leaves, leave)
        .dragDownPutsKeyboardAway(while: leaves, leave)
    }

    /// There is something to put away: the keyboard, or a started page after a sheet or a menu took it.
    private var leaves: Bool { focused || stage.isStarted }

    private func leave() {
      take(.keyboardPutAway)
      putKeyboardAway()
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
            ScrollView { HostNotice(message: notice) }.tapPutsKeyboardAway(while: leaves, leave)
          }
        }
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
          // The iPhone (D-288): the field in glass with no ＋ and its choices inside, whose folder opens the
          // "Start in" sheet.
          GlassComposer(
            text: Bindable(draft).text, placeholder: placeholder(draft), focused: $focused,
            onSlashKey: takesKey,
            onReturn: { if draft.canSend { Task { await draft.send() } } }, onSwipe: { _ in },
            sharesRoom: notice != nil || draft.statusIsFailure, hideKeyboard: leave,
            footerShown: showsOptions
          ) {
            if !(choicesStepAside && slash.isShowing) {
              ComposerChoicesRow(
                model: model, .draft(draft), style: .phone, isShown: showsOptions,
                isShort: notice != nil || draft.statusIsFailure,
                openPlaces: { showingPlaces = true }
              )
              // 32 pt of the field for each 44 pt target: the rest is the margins over and under it.
              .padding(.vertical, typeSize.isAccessibilitySize ? 0 : -6)
            }
          } trailing: {
            send(draft)
          }
          .simultaneousGesture(TapGesture().onEnded { take(.fieldPressed) })
          .modifier(FieldPlace(space: Self.space, frame: $fieldFrame))
          // Above, as in a thread: a short list that fit below would cover the choices.
          .slashCompletions(slash, placement: .above, leavesAtOnce: choicesStepAside) { chooseSlash(draft) }
          .onChange(of: draft.text) { old, new in textChanged(from: old, to: new) }
          .placeSheet(for: .draft(draft), isPresented: $showingPlaces)
          // The field first, then what became of a start: never an even share.
          .layoutPriority(1)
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
    words
      .llaDisplay()
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(.horizontal, LLA.Space.xs)
      .padding(.bottom, LLA.Space.l)
  }

  /// The greeting, which does not name the page by itself: that is said before it.
  private var words: some View {
    let words = greeting?.text ?? " "
    return Text(words)
      .contentTransition(.opacity)
      .accessibilityLabel("New thread. \(words)")
      .accessibilityAddTraits(.isHeader)
      .accessibilityIdentifier("new-thread-greeting")
  }

  private func textChanged(from old: String, to new: String) {
    slash.textChanged(from: old, to: new)
    if !new.isEmpty { take(.typed) }
  }

  /// The field and, under it, the row of choices (the Mac's small menus, the iPad's pickers) and the start
  /// status.
  @ViewBuilder private func field(_ draft: NewThreadDraft) -> some View {
    ComposerField(
      text: Bindable(draft).text, placeholder: placeholder(draft), focused: $focused,
      onSlashKey: takesKey,
      onReturn: { if draft.canSend { Task { await draft.send() } } }
    ) {
      send(draft)
    }
    .modifier(FieldPlace(space: Self.space, frame: $fieldFrame))
    // Below the field, over its choices, so the greeting above never moves.
    .slashCompletions(slash, placement: .below) { chooseSlash(draft) }
    .onChange(of: draft.text) { old, new in textChanged(from: old, to: new) }
    #if os(macOS)
      choiceLines(draft)
    #else
      ComposerPickerRow(model: model, .draft(draft), isShown: showsOptions)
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
          model: model, .draft(draft), style: .mac, isShown: showsOptions, openPlaces: { placesOpen = true },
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

/// Where the page is in its window. Not a state of the view's: nothing is drawn by it.
private final class PageOrigin {
  var point = CGPoint.zero
  func on(_ press: CGPoint) -> CGPoint { CGPoint(x: point.x + press.x, y: point.y + press.y) }
}

/// Says where the page is pressed, whatever takes the press.
private struct HearsPresses: ViewModifier {
  let space: String
  let isOn: Bool
  let origin: PageOrigin
  let press: (CGPoint) -> Void

  func body(content: Content) -> some View {
    #if os(macOS)
      content.watchesPagePresses(press)
        .onGeometryChange(for: CGPoint.self) {
          $0.frame(in: .global).origin
        } action: {
          origin.point = $0
        }
    #else
      content.contentShape(Rectangle())
        .simultaneousGesture(
          SpatialTapGesture(coordinateSpace: .named(space)).onEnded { press($0.location) }, isEnabled: isOn)
    #endif
  }
}

/// The places on the page that its light goes by.
private struct LightPlaces: PreferenceKey {
  enum Place { case field, room }
  static var defaultValue: [Place: Anchor<CGRect>] { [:] }
  static func reduce(value: inout [Place: Anchor<CGRect>], nextValue: () -> [Place: Anchor<CGRect>]) {
    value.merge(nextValue()) { $1 }
  }
}

extension View {
  fileprivate func lightPlace(_ place: LightPlaces.Place) -> some View {
    anchorPreference(key: LightPlaces.self, value: .bounds) { [place: $0] }
  }
}

/// The field's frame, for the light and for telling a press in it from one outside.
private struct FieldPlace: ViewModifier {
  let space: String
  @Binding var frame: CGRect

  func body(content: Content) -> some View {
    content.lightPlace(.field).onGeometryChange(for: CGRect.self) {
      $0.frame(in: .named(space))
    } action: {
      frame = $0
    }
  }
}

/// While the greeting speaks of the owner's work: words that stop being true give way, once, to the hour's plain ones.
/// Some are only true for a time. A view of its own, so only this reads every thread.
private struct GreetingWatch: View {
  let model: WorkspaceModel
  @Binding var greeting: Greeting?
  let calendar: Calendar

  var body: some View {
    let work = model.workNow
    Color.clear.accessibilityHidden(true)
      .onChange(of: work, initial: true) { check() }
      .task(id: greeting?.claim?.until) {
        guard let until = greeting?.claim?.until,
          (try? await Task.sleep(for: .seconds(max(until.timeIntervalSinceNow, 0) + 0.01))) != nil
        else { return }
        check()
      }
  }

  private func check() {
    guard let said = greeting, !said.isTrue(of: model.workNow) else { return }
    withAnimation(.easeInOut(duration: 0.3)) {
      greeting = model.greeter.settle(at: .now, calendar: calendar)
    }
  }
}
