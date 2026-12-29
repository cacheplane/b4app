import SwiftUI
import WorkspaceProtocol

/// A thread as one line in the thread list, inside the rows' radius-8 fill, at the environment's
/// `sidebarMetrics`: `title · task marker · mark` on the Mac, 30 pt tall, where a quiet thread has no mark,
/// and `mark · title · task marker · time` on the phone, 44 (`markTrails`, `showsTime`). A thread at work on
/// a plan has its strip (`PlanStrip`) in the Mac's mark's place, and after the task marker on the phone. At
/// accessibility text sizes the title wraps to three lines, with the rest on its first. The mark never
/// pulses and the title neither shimmers nor fades, so the working mark's turn is the row's only motion.
/// The title is medium, and the time in ink, while the thread needs the owner (`Attention.needsOwner`).
/// It opens its thread and offers the thread's actions (`threadRowActions`); its pin, state, status phrase
/// and connection are spoken, not drawn. On the Mac it reports the pointer, its click and its place for the
/// window's popover, and offers "Show details" and what the popover's buttons do as its accessibility
/// actions. On the phone holding it shows its preview (`SidebarPreview`) over its menu, which a hidden card's
/// answers lead, and that card's buttons are its accessibility actions; its thread's details are read from
/// the touch. A row whose thread needs the owner speaks its card's label, so what its actions answer, and a
/// refusal, is heard. While a thread covers the list it reads neither the selection nor the open thread,
/// which change as the thread's pager moves: its frames depend on it.
struct SidebarRow: View {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread
  @Environment(\.showDetail) private var showDetail
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.sidebarMetrics) private var metrics
  @Environment(\.listPresence) private var presence
  @Environment(\.dynamicTypeSize) private var typeSize
  #if os(iOS)
    @Environment(\.listRoom) private var room
    @State private var previewed = PreviewedAnswers()
  #endif
  /// What the task marker's text has grown by; 1 on the Mac.
  @ScaledMetric(relativeTo: ThreadAccessoryMetrics.current.style) private var accessoryScale: CGFloat = 1
  /// The pointer is over the row.
  @State private var hovering = false
  /// Holds the answers among the row's accessibility actions after what they answer changes.
  @State private var hold: AnswerHoldBox
  @State private var pressed: CardButton?
  /// Whether the list holds its answers because it has just changed.
  private let answersHeld: Bool
  /// The same hold, asked again when an answer is pressed: a menu stays as it opened, whatever the list has
  /// done since. The phone's; nil on the Mac.
  private let listHold: AnswerHoldBox?
  private let onHover: (Bool) -> Void
  private let onDetails: () -> Void
  private let onClick: () -> Void
  /// Given the fill's frame in the window's (global) space.
  private let onFrame: (CGRect) -> Void

  /// `holdInterval` is how long a change holds the answers; only a test gives another.
  init(
    model: WorkspaceModel, thread: ConversationThread, answersHeld: Bool = false,
    listHold: AnswerHoldBox? = nil, holdInterval: TimeInterval = AnswerHold.interval,
    onHover: @escaping (Bool) -> Void = { _ in }, onDetails: @escaping () -> Void = {},
    onClick: @escaping () -> Void = {}, onFrame: @escaping (CGRect) -> Void = { _ in }
  ) {
    self.model = model
    self.thread = thread
    self.answersHeld = answersHeld
    self.listHold = listHold
    self.onHover = onHover
    self.onDetails = onDetails
    self.onClick = onClick
    self.onFrame = onFrame
    _hold = State(initialValue: AnswerHoldBox(interval: holdInterval))
  }

  /// The Mac's, by name, for its tests; the row draws by `metrics`.
  static let height = SidebarMetrics.mac.rowHeight

  #if os(macOS)
    /// The sidebar's margin: the horizontal padding it puts around the list (`SidebarView`). A card's box
    /// is on it, and so are a row's title and mark, whose fill reaches past it
    /// (`SidebarMetrics.fillPadding`), to span x 4–236 of the 240 pt column.
    static let sidebarPadding = LLA.Metrics.sideMargin
    /// The title's and the mark's inset inside the fill.
    static let contentInset = SidebarMetrics.mac.contentInset
  #endif

  /// The fill's strength, of `surfaceRaised`: full when selected, 60% under the pointer, else none.
  static func fillOpacity(selected: Bool, hovering: Bool) -> Double {
    selected ? 1 : hovering ? 0.6 : 0
  }

  static func titleWeight(needsOwner: Bool) -> Font.Weight { needsOwner ? .medium : .regular }

  static func timeIsInk(needsOwner: Bool) -> Bool { needsOwner }

  /// What the row's strip shows: only a turn that runs has one, not one whose agents outlive it.
  static func progress(of thread: ConversationThread) -> PlanProgress? {
    guard Attention.state(of: thread) == .working, thread.activity?.latestTurnStatus != .terminal else {
      return nil
    }
    return thread.activity?.planProgress
  }

  var body: some View {
    let state = model.state(of: thread)
    let needsOwner = Attention.needsOwner(thread)
    let covered = presence.covered
    let selected = !covered && model.selectedThreadId == thread.id
    let accessories = model.accessories(for: thread)
    let large = typeSize.isAccessibilitySize
    // At the accessibility sizes the title keeps the phone's room.
    let progress = large && !metrics.markTrails ? nil : Self.progress(of: thread)
    #if os(macOS)
      let content = covered ? nil : model.popoverContent(for: thread)
      let actions = content.map(popoverActions) ?? []
      let label = { content.map { spokenLabel($0, accessories: accessories) } ?? thread.title }
    #else
      let columns = metrics.previewColumns(listWidth: room?.width ?? 0, scale: room?.scale ?? 1)
      let held = covered ? nil : HeldRow(model: model, thread: thread, columns: columns)
      let answers = held.map(rowAnswers)
      let spoken = held.map { spokenLabel($0.content, accessories: accessories) } ?? thread.title
      let label = { spoken }
    #endif
    Button {
      open()
    } label: {
      DrawsTime {
        HStack(alignment: large ? .top : .center, spacing: metrics.markGap) {
          if !metrics.markTrails {
            MarkSlot { ThreadMark(state: state, acknowledged: true) }.onTitleLine()
          }
          Text(thread.title.isEmpty ? "Untitled" : thread.title)
            .font(LLAFont.sans(metrics.titleSize, weight: Self.titleWeight(needsOwner: needsOwner)))
            .foregroundStyle(LLA.Color.ink)
            .lineLimit(large ? 3 : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
          if !accessories.isEmpty {
            ThreadAccessoryRun(items: accessories, scale: accessoryScale).onTitleLine()
          }
          if let progress { PlanStrip(progress: progress, breathes: metrics.markTrails).onTitleLine() }
          if metrics.showsTime, let time = SidebarTime.text(for: thread, now: model.now()) {
            ListTime(text: time, ink: Self.timeIsInk(needsOwner: needsOwner)).onTitleLine()
          }
          if metrics.markTrails, state != .quiet, progress == nil { TrailingMark(state: state).onTitleLine() }
        }
      }
      // One line is centred in the row's height; wrapped, the title keeps the space that leaves around it.
      .padding(.vertical, large ? (metrics.rowHeight - metrics.headerLine) / 2 : 0)
      .padding(.horizontal, metrics.contentInset)
      .frame(minHeight: metrics.rowHeight)
      .background(
        RoundedRectangle(cornerRadius: LLA.Radius.input, style: .continuous)
          .fill(
            LLA.Color.surfaceRaised.opacity(Self.fillOpacity(selected: selected, hovering: hovering)))
      )
      // On the fill's frame, so the trace follows its rounded edge.
      .arrivalTrace(
        covered ? nil : model.arrival(for: thread)?.shown(by: presence), reduceMotion: reduceMotion
      )
      .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }, action: onFrame)
      // The phone's inset is inside the button, so its target is as wide as the list; the Mac's reach is
      // outside it, so the pressed fill spans what the selection does.
      .padding(.horizontal, max(metrics.fillPadding, 0))
      .contentShape(Rectangle())
      .onHover { inside in
        hovering = inside
        onHover(inside)
      }
    }
    .buttonStyle(.llaRow(inset: max(metrics.fillPadding, 0), onPress: onPress))
    .padding(.horizontal, min(metrics.fillPadding, 0))
    .accessibilityIdentifier("thread-row")
    .accessibilityValue(covered ? "" : model.threadState(thread).rawValue)
    .modifier(SpokenLabel(label: label, timed: !covered && SpokenLabel.isTimed(thread, in: model, metrics)))
    #if os(macOS)
      // Listed last to first, so given in reverse; the outer modifier's action is listed before them.
      .accessibilityActions {
        ForEach(Array(actions.enumerated()).reversed(), id: \.offset) { _, action in
          Button(action.title, action: action.run)
        }
      }
      .accessibilityActions {
        // The selected thread has no popover: it is open beside the list.
        if !selected { Button("Show details", action: onDetails) }
      }
      .threadRowActions(model: model, thread: thread, swipes: true)
    #else
      .threadRowActions(
        model: model, thread: thread, swipes: true, answers: answers?.menu ?? [],
        preview: SidebarPreview(
          model: model, thread: thread, held: held, previewed: previewed,
          width: metrics.previewWidth(listWidth: room?.width ?? 0), columns: columns)
      )
      // Outside the menu's, so listed before them, and last to first.
      .accessibilityActions {
        ForEach(Array((answers?.actions(open: open) ?? []).enumerated()).reversed(), id: \.offset) {
          _, action in
          Button(action.title, action: action.run)
        }
      }
    #endif
  }

  /// What the row says: whether it is pinned, the title, the state its mark draws, the reason it sits
  /// where it does, every accessory (highest priority first), the connection, and the connection's
  /// trouble when it is offline or errored. The state is left out where the reason already starts with
  /// it ("Failed 3 min. ago").
  static func accessibilityLabel(
    model: WorkspaceModel, thread: ConversationThread, accessories: [ThreadAccessory]
  ) -> String {
    var parts = thread.pinned ? ["Pinned"] : []
    parts.append(thread.title.isEmpty ? "Untitled" : thread.title)
    let spoken = model.state(of: thread).spokenLabel
    let reason = model.reasonLine(for: thread)
    if !reason.hasPrefix(spoken) { parts.append(spoken) }
    parts.append(reason)
    if let progress = progress(of: thread) { parts.append("step \(progress.done + 1) of \(progress.total)") }
    let ordered = accessories.sorted {
      $0.priority != $1.priority ? $0.priority > $1.priority : $0.id < $1.id
    }
    parts.append(contentsOf: ordered.map(\.spokenLabel))
    parts.append(model.connection(id: thread.connectionId)?.label ?? "Unknown connection")
    let state = model.threadState(thread)
    if [.reconnecting, .error, .unknown, .stopping].contains(state) { parts.append(state.label) }
    return parts.joined(separator: ", ")
  }

  /// The label with the thread's own accessories (`model.accessories(for:)`).
  static func accessibilityLabel(model: WorkspaceModel, thread: ConversationThread) -> String {
    accessibilityLabel(model: model, thread: thread, accessories: model.accessories(for: thread))
  }

  private func open() {
    onClick()
    model.openFromSidebar(thread, showDetail: showDetail.callAsFunction)
  }

  /// The card's label for a thread that needs the owner, else the thread's own.
  private func spokenLabel(_ content: PopoverContent, accessories: [ThreadAccessory]) -> String {
    if case .ask(let card) = content.body {
      return SidebarCard.accessibilityLabel(model: model, thread: thread, content: card)
    }
    return Self.accessibilityLabel(model: model, thread: thread, accessories: accessories)
  }

  /// Notes what the row's answers are to, a refusal's words among it, for the hold.
  private func note(_ content: PopoverContent) {
    var refusal: String?
    if case .ask(let card) = content.body, let id = card.requestId {
      refusal = model.shownAnswerState(requestId: id)?.label
    }
    hold.note(.popover(threadId: thread.id, content: content, refusal: refusal))
  }

  #if os(iOS)
    /// What the last preview spoke for says nothing of the next.
    private var onPress: (() -> Void)? {
      { [model, previewed, id = thread.id] in
        previewed.answers = nil
        model.peekAhead(id)
      }
    }

    /// The row's answers, noting what they answer: the list's hold watches its cards, and this thread has
    /// none.
    private func rowAnswers(_ held: HeldRow) -> RowAnswers {
      note(held.content)
      return RowAnswers(
        model: model, held: held, listHold: listHold, answersHeld: answersHeld, hold: hold,
        previewed: previewed)
    }
  #else
    private var onPress: (() -> Void)? { nil }

    /// What the popover's buttons do, noting what they answer for the hold.
    private func popoverActions(_ content: PopoverContent) -> [(title: String, run: () -> Void)] {
      note(content)
      switch content.actions {
      case .card(let buttons):
        return buttons.map { button in
          (
            button.title,
            {
              guard button.answers else { return open() }
              SidebarCard.answer(
                button, model: model, held: answersHeld || hold.holds, pressed: $pressed)
            }
          )
        }
      case .archive: return [("Archive", { archive(true) })]
      case .unarchive: return [("Unarchive", { archive(false) })]
      case .none: return []
      }
    }

    private func archive(_ archived: Bool) {
      Task { await model.archiveFromList(thread, archived: archived) }
    }
  #endif
}

/// A row's line, a card or a heading's time, read again every minute where it draws a time
/// (`SidebarMetrics.showsTime`): the time is relative to `model.now()`, which nothing announces. Under a
/// thread it is not, and the list's return reads it at once.
struct DrawsTime<Content: View>: View {
  @ViewBuilder let content: () -> Content
  @Environment(\.sidebarMetrics) private var metrics
  @Environment(\.listMinute) private var minute
  @Environment(\.listPresence) private var presence

  var body: some View {
    if metrics.showsTime {
      TimelineView(ListMinutes(start: .now, minute: minute, stopped: presence.covered)) { _ in content() }
    } else {
      content()
    }
  }
}

/// Every minute from `start`, or `start` alone. One type for both, so what a timeline draws stays the same
/// view when its minutes stop and go on.
struct ListMinutes: TimelineSchedule {
  let start: Date
  let minute: TimeInterval
  let stopped: Bool

  func entries(from date: Date, mode: Mode) -> PrefixSequence<PeriodicTimelineSchedule.Entries> {
    PeriodicTimelineSchedule(from: start, by: minute).entries(from: date, mode: mode)
      .prefix(stopped ? 1 : .max)
  }
}

/// What a row or a card speaks. Where it is `timed` ("Replied 3 min. ago") it is read again every minute,
/// and nothing that is drawn is.
struct SpokenLabel: ViewModifier {
  let label: () -> String
  let timed: Bool
  @Environment(\.listMinute) private var minute
  @State private var readings = 0
  /// The minutes are counted from here. Counted from the body's own `now`, each reading would start a new
  /// timeline, whose new date would ask for another reading.
  @State private var start = Date.now

  /// Whether what the list says of `thread` has a time in it that no drawn one keeps current. The phone's
  /// words are read with the row or the card, as they were.
  static func isTimed(
    _ thread: ConversationThread, in model: WorkspaceModel, _ metrics: SidebarMetrics
  ) -> Bool {
    !metrics.showsTime && model.reasonLine(for: thread) != model.reasonLine(for: thread, timed: false)
  }

  func body(content: Content) -> some View {
    // Read so that a new minute asks for the words again.
    _ = readings
    return content.accessibilityLabel(label()).background {
      if timed {
        TimelineView(.periodic(from: start, by: minute)) { context in
          Color.clear.onChange(of: context.date) { readings += 1 }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      }
    }
  }
}

/// A mark centred in the marks' column (`SidebarMetrics.markSlot`), which grows with the text as the
/// mark does. Tiles and the phone's cards and rows put their marks in one, so they line up and titles start
/// together.
struct MarkSlot<Mark: View>: View {
  @ViewBuilder let mark: Mark
  @Environment(\.sidebarMetrics) private var metrics
  @BodyScale() private var scale: CGFloat

  var body: some View { mark.frame(width: metrics.markSlot * scale) }
}

/// A mark at the trailing edge of a row or a heading. Where rows' marks trail (`SidebarMetrics.markTrails`)
/// it takes its disc's width and not its 12 pt box's, so what is drawn ends on the margin.
struct TrailingMark: View {
  let state: ThreadState
  @Environment(\.sidebarMetrics) private var metrics
  @BodyScale() private var scale: CGFloat

  var body: some View {
    ThreadMark(state: state, acknowledged: true)
      .frame(width: metrics.markTrails ? MarkMetrics.current.disc * scale : nil)
  }
}

/// A thread's compact time in mono, never cut, where `SidebarMetrics.showsTime`: in a card, a row and a
/// heading's roll-up.
struct ListTime: View {
  let text: String
  /// In ink, for a thread that needs the owner, rather than `subtle`.
  let ink: Bool
  @Environment(\.sidebarMetrics) private var metrics
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    ZStack(alignment: .trailing) {
      // The widest a time is, in a face whose characters share one width.
      if typeSize.isAccessibilitySize { Text("now").hidden() }
      Text(text).foregroundStyle(ink ? LLA.Color.ink : LLA.Color.subtle)
    }
    .font(LLAFont.mono(metrics.timeSize))
    .lineLimit(1)
    .fixedSize()
  }
}

extension View {
  /// Centres what stands beside a title on the title's first line at accessibility text sizes, where the
  /// title can take three. At the other sizes the title is one line and the line centres it.
  func onTitleLine() -> some View { modifier(TitleLine()) }
}

private struct TitleLine: ViewModifier {
  @Environment(\.sidebarMetrics) private var metrics
  @Environment(\.dynamicTypeSize) private var typeSize
  @BodyScale() private var scale: CGFloat

  func body(content: Content) -> some View {
    content.frame(height: typeSize.isAccessibilitySize ? metrics.headerLine * scale : nil)
  }
}
