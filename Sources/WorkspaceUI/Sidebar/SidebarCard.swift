import SwiftUI
import WorkspaceProtocol

/// A thread that needs the owner, as a card in the thread list, at the environment's `sidebarMetrics`: the
/// project's name under "By environment", the header (mark, title on one line, the waiting time in ink,
/// and on the Mac a × that hides the card until the thread has newer activity; at accessibility text
/// sizes the title wraps to three lines), the ask in up to three muted lines under the title (whole for a
/// question whose choices are on the card), then what `CardContent` adds: the command in a chip, the
/// directory it runs in, "and N more", the buttons, which on the phone fill the width under the title,
/// and a refused answer's words. The card only draws what its content decided; an answer button forwards
/// to `answerFromList`. The fill is `bg` in light, with two faint shadows on the shape only; in dark it
/// is `surfaceRaised` with no shadow. `calloutEdge` draws the inset edge line (10% black in light, 10%
/// white in dark, at rest) and the edge that asks for attention. The selected thread's card tints its
/// header line with ink. Clicking the card selects and opens the thread, as a row does; it speaks as one
/// element.
struct SidebarCard: View {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread
  let project: String?
  /// What the card says, when a caller has it; otherwise what it last said, or the list's own words.
  private let content: CardContent?
  /// A refused answer's state to draw in place of the model's: for a picture of a card at one moment.
  /// The app never sets it.
  private let refusal: ControlState?
  /// A fixed frame to draw the edge with, in place of the live one: for a picture of a card at one
  /// moment. The app never sets it.
  private let edge: CalloutEdgeFrame?
  /// Whether the list holds the answer buttons because it has just changed (`AnswerHold`).
  private let answersHeld: Bool
  /// The answer button the owner pressed, which shows its progress while the answer is on its way. A
  /// caller may give one, for a picture of a card at one moment; the app never does.
  @State private var pressed: CardButton?
  /// What the card last said and drew. Kept outside the view's state: it is noted while the card is
  /// drawn and never draws it again.
  @State private var face = Face()
  @Environment(\.showDetail) private var showDetail
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.sidebarMetrics) private var metrics
  @Environment(\.listPresence) private var presence
  @Environment(\.dynamicTypeSize) private var typeSize
  /// What the text, and the lines it is set on, have grown by; 1 on the Mac.
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

  init(
    model: WorkspaceModel, thread: ConversationThread, project: String?, content: CardContent? = nil,
    refusal: ControlState? = nil, pressed: CardButton? = nil, edge: CalloutEdgeFrame? = nil,
    answersHeld: Bool = false
  ) {
    self.model = model
    self.thread = thread
    self.project = project
    self.content = content
    self.refusal = refusal
    _pressed = State(initialValue: pressed)
    self.edge = edge
    self.answersHeld = answersHeld
  }

  // The Mac's numbers by name, for its tests; the card draws by `metrics`.
  static let radius = SidebarMetrics.mac.cardRadius
  static let padding = SidebarMetrics.mac.cardPadding
  static let gap = SidebarMetrics.mac.cardGap
  static let headerHeight = SidebarMetrics.mac.headerLine
  static let indent = SidebarMetrics.mac.markSlot + SidebarMetrics.mac.markGap
  static let projectLine = SidebarMetrics.mac.projectLine
  static let projectSpacing = SidebarMetrics.mac.projectSpacing
  static let askLine = SidebarMetrics.mac.askLine
  static let askSpacing = SidebarMetrics.mac.askSpacing
  static let buttonsSpacing = SidebarMetrics.mac.buttonsSpacing
  static let buttonHeight = SidebarMetrics.mac.buttonHeight

  /// The ask's most lines, unless the content says to draw it whole.
  static let askLines = 3
  /// The lines under the ask other than the ask itself: the chip's, the directory's, "and N more" and a
  /// refusal's, all 10.5 pt.
  static let detailLine: CGFloat = 14
  static let detailSize: CGFloat = 10.5
  /// The chip: under the ask, its padding and its corners.
  static let chipSpacing: CGFloat = 4
  static let chipPadding = CGSize(width: 6, height: 4)
  static let chipRadius: CGFloat = 6
  /// Above the directory, and above "and N more".
  static let directorySpacing: CGFloat = 3
  static let moreSpacing: CGFloat = 2
  /// Between two buttons.
  static let buttonGap: CGFloat = 4
  /// A secondary button's fill in dark, ink at this opacity: there the card is `surfaceRaised` itself,
  /// so the capsule is raised from it this way. In light it is `surfaceRaised`.
  static let secondaryFillDark: Double = 0.1
  /// A refusal's words: under the buttons, at most four lines, with all of them in its tooltip and
  /// in what the card speaks.
  static let refusalSpacing: CGFloat = 6
  static let refusalLines = 4
  /// The ×'s square.
  static let dismissSide: CGFloat = 14
  /// The selected card's header tint, of ink.
  static let selectionTint: Double = 0.08

  /// Hides the thread's card: what the × and the "Hide card" action do.
  static func hide(_ thread: ConversationThread, model: WorkspaceModel) {
    model.dismissCard(thread)
  }

  /// Whether `button` is an answer that cannot be pressed now: the list holds the answers because it
  /// has just changed (`held`), or the model cannot take the request's answer from the list
  /// (`canPressInList`: it is busy, the answer is on its way, the request was answered and the card has
  /// not left yet, or on the phone the link is not up or the row has moved past the ask). Open, Review
  /// and Answer only open the thread and are never disabled. The drawn button, a click and the card's
  /// accessibility action all go by this one rule.
  static func disables(_ button: CardButton, model: WorkspaceModel, held: Bool = false) -> Bool {
    guard let requestId = button.requestId else { return false }
    return held || !model.canPressInList(requestId: requestId)
  }

  /// Whether `button` draws its progress: it is the one the owner pressed and its request cannot be
  /// answered now, because the answer is on its way or was taken and the card has not left yet. A
  /// refused answer can be given again, so its button draws none; nor does the list's hold alone, or a
  /// link that is not up.
  static func showsProgress(_ button: CardButton, pressed: CardButton?, model: WorkspaceModel) -> Bool {
    pressed == button && awaitsAnswer(button, model: model)
  }

  /// Whether `button`'s request itself takes no answer now, wherever it would come from.
  fileprivate static func awaitsAnswer(_ button: CardButton, model: WorkspaceModel) -> Bool {
    button.requestId.map { !model.canRespond(requestId: $0) } ?? false
  }

  /// What `thread` speaks while it shows, or can answer, `content`: the card's label, and a plain row's
  /// for a thread that needs the owner. `refusal` stands in for the model's.
  static func accessibilityLabel(
    model: WorkspaceModel, thread: ConversationThread, content: CardContent, refusal: ControlState? = nil
  ) -> String {
    accessibilityLabel(
      SidebarRow.accessibilityLabel(model: model, thread: thread), reason: model.reasonLine(for: thread),
      content: content, refusal: refusal ?? Self.refusal(of: content, model: model))
  }

  /// The refusal of the answer to the request `content` shows.
  private static func refusal(of content: CardContent, model: WorkspaceModel) -> ControlState? {
    content.requestId.flatMap { refusal(model.shownAnswerState(requestId: $0)) }
  }

  /// What the card speaks: the row's label, the ask when it says more than the row's status phrase,
  /// the command and its directory, "and N more", then a refusal.
  static func accessibilityLabel(
    _ label: String, reason: String, content: CardContent, refusal: ControlState?
  ) -> String {
    var parts = [label]
    if content.ask != reason { parts.append(content.ask) }
    if let chip = content.chip {
      parts.append(chip)
      if let directory = content.directory { parts.append("in " + directory) }
    }
    if content.more > 0 { parts.append(Self.more(content.more)) }
    if let refusal { parts.append(refusal.label) }
    return parts.joined(separator: ", ")
  }

  fileprivate static func more(_ count: Int) -> String { "and \(count) more" }

  /// The command in the mono face on `surface`. With `lines` (the content's own, for a command the
  /// chip shows whole) each is drawn on its own line as given, so nothing wraps differently from the
  /// rule that offered Allow once. Without, the command wraps and is cut at the chip's most lines.
  static func chip(_ command: String, lines: [String]?) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if let lines {
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          Text(line).lineLimit(1)
        }
      } else {
        Text(command)
          .lineLimit(CardContent.chipLineLimit)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .font(LLAFont.mono(detailSize, relativeTo: .caption2))
    .lineHeight(.exact(points: detailLine))
    .foregroundStyle(LLA.Color.ink)
    .padding(.horizontal, chipPadding.width)
    .padding(.vertical, chipPadding.height)
    .background(RoundedRectangle(cornerRadius: chipRadius, style: .continuous).fill(LLA.Color.surface))
  }

  /// "in " and the path on one line, the path cut at its head so its last folders stay.
  static func directory(_ path: String) -> some View {
    HStack(spacing: 0) {
      Text("in ").fixedSize()
      Text(path).truncationMode(.head)
    }
    .font(LLAFont.sans(detailSize, relativeTo: .caption2))
    .lineHeight(.exact(points: detailLine))
    .foregroundStyle(LLA.Color.subtle)
    .lineLimit(1)
  }

  /// A button's capsule; `progress` puts a small spinner before the title.
  static func capsule(_ button: CardButton, progress: Bool) -> some View {
    CardCapsule(title: button.title, isPrimary: button.isPrimary, progress: progress)
  }

  /// Sends `button`'s answer to the model, unless it is disabled, and keeps it in `pressed` while the
  /// answer is on its way. The card's, the popover's and their accessibility actions' one way to answer.
  static func answer(
    _ button: CardButton, model: WorkspaceModel, held: Bool, pressed: Binding<CardButton?>
  ) {
    guard !disables(button, model: model, held: held) else { return }
    pressed.wrappedValue = button
    Task {
      await model.answerFromList(button)
      // Refused, or nothing was sent: the button can be pressed again. An answer that was taken
      // keeps its progress until the card leaves or the next request takes its place.
      if pressed.wrappedValue == button, !awaitsAnswer(button, model: model) { pressed.wrappedValue = nil }
    }
  }

  /// What a card was last given to say, and the look it last drew. The list gives no content to a card
  /// whose thread no longer needs the owner (`SidebarList.contents`), which is about to leave or is
  /// leaving; it keeps the last. A card under an open thread keeps its whole look.
  private final class Face {
    var content: CardContent?
    var look: Look?
  }

  /// What one drawing of the card reads from the model, apart from its header's mark and time.
  private struct Look {
    var content: CardContent
    var refusal: ControlState?
    var label: String
    var selected: Bool
    var asksForAttention: Bool
    var arrival: Arrival?
  }

  /// What the card draws: what it is given (noted for when it is given nothing), else what it was
  /// last given, else the list's own words. While a thread covers the list it is what the card last drew,
  /// read from nothing: the selection and the open thread change as the thread's pager moves, and its
  /// frames depend on the covered cards not following them.
  private func look() -> Look {
    if presence.covered {
      var look =
        face.look
        ?? Look(
          content: content ?? .fallback(reason: ""), label: thread.title, selected: false,
          asksForAttention: false)
      look.arrival = nil
      return look
    }
    if let content { face.content = content }
    let content = content ?? face.content ?? .fallback(reason: model.reasonLine(for: thread))
    let refusal = refusal ?? Self.refusal(of: content, model: model)
    let look = Look(
      content: content, refusal: refusal,
      label: Self.accessibilityLabel(model: model, thread: thread, content: content, refusal: refusal),
      selected: model.selectedThreadId == thread.id, asksForAttention: model.cardAsksForAttention(thread),
      arrival: model.arrival(for: thread)?.shown(by: presence))
    face.look = look
    return look
  }

  /// Where the text under the header starts, from the card's padding: under the title.
  private var indent: CGFloat { metrics.markSlot * scale + metrics.markGap }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: metrics.cardRadius, style: .continuous)
    let look = look()
    let content = look.content
    // The time is relative to `model.now()`, which nothing announces, so the card is read again every
    // minute.
    TimelineView(.periodic(from: .now, by: 60)) { _ in
      VStack(alignment: .leading, spacing: 0) {
        if let project {
          Text(project)
            .font(LLAFont.sans(metrics.projectSize))
            .foregroundStyle(LLA.Color.subtle)
            .lineLimit(1)
            .lineHeight(.exact(points: metrics.projectLine * scale))
            .padding(.leading, indent)
            .padding(.bottom, metrics.projectSpacing)
        }
        header(selected: look.selected)
        // The ask and what is under it are one view per content: when the content changes the whole
        // of it is replaced, so no word or button of the old one turns into one of the new.
        VStack(alignment: .leading, spacing: 0) {
          Text(content.ask)
            .font(LLAFont.sans(metrics.askSize))
            .lineHeight(.exact(points: metrics.askLine * scale))
            .foregroundStyle(LLA.Color.muted)
            .lineLimit(content.askWhole ? nil : Self.askLines)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, metrics.askSpacing)
          details(content, refusal: look.refusal)
        }
        .padding(.leading, indent)
        .id(content)
        .transition(SidebarMotion.contentTransition(reduceMotion: reduceMotion))
      }
      .padding(metrics.cardPadding)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    // The card's content moves as one with the card: new content, which has no earlier place of its
    // own to move from, would otherwise sit where the card is going while its header is still on the
    // way there.
    .geometryGroup()
    // Before the fill, so the fill, its shadows and the edge stay whole: while the card's height eases
    // its content already sits at its new place, and is not drawn past the card's shape.
    .clipShape(shape)
    .background { surface(shape) }
    // On the card's own frame and shape: the arrival's laps, then the attention line and shadow that hold
    // and breathe until the owner opens the thread.
    .modifier(
      EdgeChoice(
        edge: edge, arrival: look.arrival, asksForAttention: look.asksForAttention,
        radius: metrics.cardRadius, presence: presence)
    )
    .contentShape(shape)
    #if os(iOS)
      .contentShape(.contextMenuPreview, shape)
    #endif
    .onTapGesture(perform: open)
    // The card spans what the rows' fills do. The phone's margin is outside everything the card is, so the
    // shape its menu lifts is the card's own.
    .padding(.horizontal, min(metrics.fillPadding, 0))
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(look.selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityIdentifier("thread-card")
    .accessibilityLabel(look.label)
    .accessibilityAction { open() }
    // The Mac's card has its × in place of the menu's Hide card.
    .threadRowActions(
      model: model, thread: thread,
      hide: metrics.hidesByButton ? nil : { Self.hide(thread, model: model) }
    )
    // The outer modifier's actions are listed first: the buttons, then Hide card, then the phone's menu.
    .accessibilityAction(named: "Hide card") { Self.hide(thread, model: model) }
    // Listed last to first, so given in reverse to read in the buttons' order.
    .accessibilityActions {
      ForEach(Array(content.buttons.enumerated()).reversed(), id: \.offset) { _, button in
        Button(button.title) { press(button) }
      }
    }
    .forgetsPress($pressed, requestId: content.requestId, model: model)
    .padding(.horizontal, max(metrics.fillPadding, 0))
  }

  /// The mark, the title, the time and the Mac's ×; the selected card tints this line.
  private func header(selected: Bool) -> some View {
    let large = typeSize.isAccessibilitySize
    return HStack(alignment: large ? .top : .center, spacing: metrics.markGap) {
      MarkSlot { ThreadMark(state: model.state(of: thread), acknowledged: true) }.onTitleLine()
      Text(thread.title.isEmpty ? "Untitled" : thread.title)
        .font(LLAFont.sans(metrics.titleSize, weight: .medium))
        .foregroundStyle(LLA.Color.ink)
        .lineLimit(large ? 3 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let time = SidebarTime.text(for: thread, now: model.now()) {
        ListTime(text: time, ink: true).onTitleLine()
      }
      if metrics.hidesByButton {
        Button {
          Self.hide(thread, model: model)
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(LLA.Color.subtle)
            .frame(width: Self.dismissSide, height: Self.dismissSide)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Hide card")
      }
    }
    .frame(height: large ? nil : metrics.headerLine * scale)
    .background {
      if selected {
        // Out to 3 pt inside the card's sides, and 4 pt above and below the line.
        RoundedRectangle(cornerRadius: LLA.Radius.input - 1, style: .continuous)
          .fill(LLA.Color.ink.opacity(Self.selectionTint))
          .padding(.horizontal, -(metrics.cardPadding - 3))
          .padding(.vertical, -4)
      }
    }
  }

  /// Everything under the ask, each part only when the content has it.
  private func details(_ content: CardContent, refusal: ControlState?) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      CardDetails(content: content, chipSpacing: Self.chipSpacing)
      CardButtons(
        model: model, buttons: content.buttons, gap: Self.buttonGap, held: answersHeld, pressed: pressed,
        press: press
      )
      .padding(.top, metrics.buttonsSpacing)
      if let refusal { CardRefusal(refusal: refusal) }
    }
  }

  /// Open, Review and Answer open the thread; an answer goes to the model, unless it is disabled. A
  /// click and the card's accessibility action both come through here.
  private func press(_ button: CardButton) {
    guard button.answers else { return open() }
    Self.answer(button, model: model, held: answersHeld, pressed: $pressed)
  }

  /// A state that refuses an answer; a waiting one draws no words.
  static func refusal(_ state: ControlState?) -> ControlState? {
    state == .waiting ? nil : state
  }

  /// The fill and, in light, the two shadows, on the card's shape. The edge line, at rest and while
  /// the card asks, is `calloutEdge`'s, so it is one line.
  private func surface(_ shape: RoundedRectangle) -> some View {
    let dark = colorScheme == .dark
    return shape.fill(dark ? LLA.Color.surfaceRaised : LLA.Color.bg)
      .shadow(color: dark ? .clear : .black.opacity(0.06), radius: 0.5, y: 0.5)
      .shadow(color: dark ? .clear : .black.opacity(0.04), radius: 4, y: 2)
  }

  private func open() {
    model.openFromSidebar(thread, showDetail: showDetail)
  }
}

/// The card's edge: the live one, or a fixed frame when a caller gave one.
private struct EdgeChoice: ViewModifier {
  let edge: CalloutEdgeFrame?
  let arrival: Arrival?
  let asksForAttention: Bool
  let radius: CGFloat
  let presence: ListPresence

  @ViewBuilder func body(content: Content) -> some View {
    if let edge {
      content.calloutEdge(frame: edge, radius: radius)
    } else {
      content.calloutEdge(
        arrival: arrival, asksForAttention: asksForAttention, radius: radius, presence: presence)
    }
  }
}

/// What a request adds under its ask, on a card and in a popover: the command in a chip, `chipSpacing`
/// under the ask, its directory, and "and N more".
struct CardDetails: View {
  let content: CardContent
  let chipSpacing: CGFloat

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let chip = content.chip {
        SidebarCard.chip(chip, lines: content.chipLines).padding(.top, chipSpacing)
      }
      if let directory = content.directory {
        SidebarCard.directory(directory).padding(.top, SidebarCard.directorySpacing)
      }
      if content.more > 0 {
        Text(SidebarCard.more(content.more))
          .font(LLAFont.sans(SidebarCard.detailSize, relativeTo: .caption2))
          .lineHeight(.exact(points: SidebarCard.detailLine))
          .foregroundStyle(LLA.Color.subtle)
          .lineLimit(1)
          .padding(.top, SidebarCard.moreSpacing)
      }
    }
  }
}

/// A `CardContent`'s buttons in one row, on a card and in a popover; `held` disables the answers.
struct CardButtons: View {
  let model: WorkspaceModel
  let buttons: [CardButton]
  let gap: CGFloat
  let held: Bool
  let pressed: CardButton?
  let press: (CardButton) -> Void

  var body: some View {
    HStack(spacing: gap) {
      ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in self.button(button) }
    }
  }

  private func button(_ button: CardButton) -> some View {
    let disabled = SidebarCard.disables(button, model: model, held: held)
    return Button {
      press(button)
    } label: {
      SidebarCard.capsule(
        button, progress: SidebarCard.showsProgress(button, pressed: pressed, model: model))
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    // A click on a disabled answer stops here. Under a card's button is the card, whose own click opens
    // the thread: a second press on an answer that is on its way, or a press on one the list holds,
    // would open it.
    .gesture(TapGesture(), including: disabled ? .all : .subviews)
  }
}

/// A refused answer's words under the buttons, whole in its tooltip.
struct CardRefusal: View {
  let refusal: ControlState

  var body: some View {
    Text(refusal.label)
      .font(LLAFont.sans(SidebarCard.detailSize, relativeTo: .caption2))
      .lineHeight(.exact(points: SidebarCard.detailLine))
      .foregroundStyle(LLA.Color.muted)
      .lineLimit(SidebarCard.refusalLines)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.top, SidebarCard.refusalSpacing)
      .help(refusal.label)
      .accessibilityLabel(refusal.label)
  }
}

extension View {
  /// Forgets the pressed button once it can be pressed again, and when another request is shown, so its
  /// progress never comes back with a later wait that is not its own.
  func forgetsPress(
    _ pressed: Binding<CardButton?>, requestId: String?, model: WorkspaceModel
  ) -> some View {
    onChange(of: pressed.wrappedValue.map { SidebarCard.awaitsAnswer($0, model: model) } ?? false) {
      _, waiting in
      if !waiting { pressed.wrappedValue = nil }
    }
    .onChange(of: requestId) { pressed.wrappedValue = nil }
  }
}

/// A card's button: a capsule at the environment's `sidebarMetrics`, which on the phone fills the width it
/// is given and grows taller by what its line of text grows. The primary one is ink with the card's fill
/// as its text. A secondary one has ink text on `surfaceRaised` in light, and in dark, where the card is
/// `surfaceRaised`, on ink at `SidebarCard.secondaryFillDark`, so it reads as raised from the card. Its
/// spinner takes the appearance that shows on its fill.
struct CardCapsule: View {
  let title: String
  let isPrimary: Bool
  var progress = false
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.sidebarMetrics) private var metrics
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

  var body: some View {
    HStack(spacing: LLA.Space.xs) {
      if progress {
        ProgressView()
          .controlSize(.mini)
          .environment(
            \.colorScheme, isPrimary ? (colorScheme == .dark ? .light : .dark) : colorScheme
          )
          .accessibilityHidden(true)
      }
      Text(title)
        .font(LLAFont.sans(metrics.buttonSize, weight: .medium))
        .foregroundStyle(isPrimary ? LLA.Color.bg : LLA.Color.ink)
        .lineLimit(1)
    }
    .padding(.horizontal, 10)
    .frame(maxWidth: metrics.buttonsFill ? .infinity : nil)
    .frame(height: Self.height(metrics: metrics, scale: scale))
    .background(shape.fill(fill))
    .contentShape(shape)
  }

  /// Round ends where the button fills its width: at that height a continuous capsule's are flattened.
  private var shape: Capsule { Capsule(style: metrics.buttonsFill ? .circular : .continuous) }

  /// Taller by what a line of its text grows at a text `scale`, and never under its height at the
  /// default size, which on the phone is the least a thumb needs.
  static func height(metrics: SidebarMetrics, scale: CGFloat) -> CGFloat {
    metrics.buttonHeight + metrics.askLine * max(scale - 1, 0)
  }

  private var fill: Color {
    if isPrimary { return LLA.Color.ink }
    return colorScheme == .dark
      ? LLA.Color.ink.opacity(SidebarCard.secondaryFillDark) : LLA.Color.surfaceRaised
  }
}
