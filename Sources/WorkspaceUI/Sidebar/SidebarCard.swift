import SwiftUI
import WorkspaceProtocol

/// A thread that needs the owner, as a card in the thread list, at the environment's `sidebarMetrics`: the
/// project's name under "By environment", the header (the title on one line, on the Mac with the thread's
/// task marker after it and on the phone between its mark and the waiting time in ink; at accessibility
/// text sizes the title wraps to three lines), the ask in up to three muted lines under the title (whole
/// for a question whose choices are on the card), then what `CardContent` adds: the command in a chip, the
/// directory it runs in, "and N more", the buttons, which on the phone fill the width under the title and
/// on the Mac have Hide at their right, which hides the card until the thread has newer activity, and the
/// words of a refused answer or, on the phone, of one on its way. The card only draws what its
/// content decided; an answer button forwards to `answerFromList`. The fill is `bg` in light, with two
/// faint shadows on the shape only; in dark it is `surfaceRaised` with no shadow. `calloutEdge` draws the
/// inset edge line (10% black in light, 10% white in dark, at rest) and the edge that asks for attention.
/// The selected thread's card tints its header line with ink. Clicking the card selects and opens the
/// thread, as a row does; it speaks as one element.
struct SidebarCard: View {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread
  let project: String?
  /// What the card says, when a caller has it; otherwise what it last said, or the list's own words.
  private let content: CardContent?
  /// An answer's state to draw in place of the model's: for a picture of a card at one moment.
  /// The app never sets it.
  private let refusal: ControlState?
  /// A fixed frame to draw the edge with, in place of the live one: for a picture of a card at one
  /// moment. The app never sets it.
  private let edge: CalloutEdgeFrame?
  /// Whether the list holds the answer buttons because it has just changed (`AnswerHold`).
  private let answersHeld: Bool
  /// The same hold, asked again when a button is pressed: the phone's `List` does not draw a card it is
  /// moving off the screen, which would go on with the `answersHeld` it had. Nil where a card always is.
  private let hold: AnswerHoldBox?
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
  @Environment(\.cardButtonFrames) private var cardButtonFrames
  /// What the text, and the lines it is set on, have grown by; 1 on the Mac.
  @BodyScale() private var scale: CGFloat

  init(
    model: WorkspaceModel, thread: ConversationThread, project: String?, content: CardContent? = nil,
    refusal: ControlState? = nil, pressed: CardButton? = nil, edge: CalloutEdgeFrame? = nil,
    answersHeld: Bool = false, hold: AnswerHoldBox? = nil
  ) {
    self.model = model
    self.thread = thread
    self.project = project
    self.content = content
    self.refusal = refusal
    _pressed = State(initialValue: pressed)
    self.edge = edge
    self.answersHeld = answersHeld
    self.hold = hold
  }

  /// The ask's most lines, unless the content says to draw it whole.
  static let askLines = 3
  /// A secondary button's fill in dark, ink at this opacity: there the card is `surfaceRaised` itself,
  /// so the capsule is raised from it this way. In light it is `surfaceRaised`.
  static let secondaryFillDark: Double = 0.1
  /// A refusal's words take at most four lines, with all of them in its tooltip and in what the card
  /// speaks.
  static let refusalLines = 4
  /// The selected card's header tint, of ink.
  static let selectionTint: Double = 0.08

  /// Hides the thread's card: what the Mac's Hide button and the "Hide card" action do.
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

  /// Whether `button`'s request itself takes no answer now, wherever it would come from; false for none.
  static func awaitsAnswer(_ button: CardButton?, model: WorkspaceModel) -> Bool {
    button?.requestId.map { !model.canRespond(requestId: $0) } ?? false
  }

  /// `buttons` as they are drawn now, by what the model says of each.
  static func drawn(
    _ buttons: [CardButton], model: WorkspaceModel, held: Bool, pressed: CardButton?
  ) -> [DrawnButton] {
    buttons.map {
      DrawnButton(
        button: $0, disabled: disables($0, model: model, held: held),
        progress: showsProgress($0, pressed: pressed, model: model))
    }
  }

  /// What `thread` speaks while it shows, or can answer, `content`: the card's label, and a plain row's
  /// for a thread that needs the owner. `refusal` stands in for the model's.
  static func accessibilityLabel(
    model: WorkspaceModel, thread: ConversationThread, content: CardContent, refusal: ControlState? = nil
  ) -> String {
    accessibilityLabel(
      SidebarRow.accessibilityLabel(model: model, thread: thread), reason: model.reasonLine(for: thread),
      content: content, refusal: refusal ?? answerState(of: content, model: model))
  }

  /// What is drawn under the buttons of the request `content` shows: its answer's refusal, and on the
  /// phone its wait (`shownAnswerState`).
  private static func answerState(of content: CardContent, model: WorkspaceModel) -> ControlState? {
    content.requestId.flatMap { model.shownAnswerState(requestId: $0) }
  }

  /// What the card speaks: the row's label, the ask when it says more than the row's status phrase,
  /// the command and its directory, "and N more", then what stands under the buttons.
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
    CardChip(command: command, lines: lines)
  }

  /// "in " and the path on one line, the path cut at its head so its last folders stay.
  static func directory(_ path: String) -> some View {
    HStack(spacing: 0) {
      Text("in ").fixedSize()
      Text(path).truncationMode(.head)
    }
    .modifier(DetailText(color: LLA.Color.subtle))
    .lineLimit(1)
  }

  /// A button's capsule; `progress` puts a small spinner before the title.
  static func capsule(_ button: CardButton, progress: Bool) -> some View {
    CardCapsule(
      title: button.title, isPrimary: button.isPrimary, answers: button.answers, progress: progress)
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

  /// What one drawing of the card reads from the model, apart from its header's mark, time and
  /// task marker.
  private struct Look {
    var content: CardContent
    var refusal: ControlState?
    var buttons: [DrawnButton]
    /// The pressed button's answer is still awaited.
    var awaitsAnswer = false
    var label: String
    /// What the label was made of, when the card had anything to say.
    var given: CardContent?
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
          content: content ?? .fallback(reason: ""),
          // What the model would say of the answers is not asked here, so none is live.
          buttons: (content ?? .fallback(reason: "")).buttons.map {
            DrawnButton(button: $0, disabled: $0.answers, progress: false)
          }, label: thread.title, selected: false, asksForAttention: false)
      look.arrival = nil
      return look
    }
    if let content { face.content = content }
    let given = content ?? face.content
    let content = given ?? fallback
    let refusal = refusal ?? Self.answerState(of: content, model: model)
    let look = Look(
      content: content, refusal: refusal,
      buttons: Self.drawn(content.buttons, model: model, held: answersHeld, pressed: pressed),
      awaitsAnswer: Self.awaitsAnswer(pressed, model: model),
      label: label(saying: given, refusal: refusal), given: given,
      selected: model.selectedThreadId == thread.id, asksForAttention: model.cardAsksForAttention(thread),
      arrival: model.arrival(for: thread)?.shown(by: presence))
    face.look = look
    return look
  }

  /// The list's own words are in the row's label already, and are not spoken twice.
  private func label(saying given: CardContent?, refusal: ControlState?) -> String {
    Self.accessibilityLabel(
      model: model, thread: thread, content: given ?? .fallback(reason: model.reasonLine(for: thread)),
      refusal: refusal)
  }

  /// What a card given nothing to say draws: the list's own words, and where no time is drawn the state's
  /// sentence without one.
  private var fallback: CardContent {
    if !metrics.showsTime, model.state(of: thread) == .failed { return .turnFailed }
    return .fallback(reason: model.reasonLine(for: thread, timed: metrics.showsTime))
  }

  /// Where the text under the header starts, from the card's padding: under the title, which
  /// starts at the padding itself where no mark is before it.
  private var indent: CGFloat { metrics.cardShowsMark ? metrics.markSlot * scale + metrics.markGap : 0 }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: metrics.cardRadius, style: .continuous)
    let look = look()
    let content = look.content
    let timed = !presence.covered && SpokenLabel.isTimed(thread, in: model, metrics)
    DrawsTime {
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
          details(look)
        }
        .padding(.leading, indent)
        .id(content)
        .transition(SidebarMotion.contentTransition(reduceMotion: reduceMotion))
      }
      .padding(metrics.cardPadding)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    #if os(iOS)
      // The phone's `List` does not ease a row's height itself. All the card draws around its content
      // follows the eased one.
      .modifier(EasedHeight(growths: hold?.growths))
    #endif
    // The card's content moves as one with the card: new content, which has no earlier place of its
    // own to move from, would otherwise sit where the card is going while its header is still on the
    // way there.
    .geometryGroup()
    // Before the fill, so the fill, its shadows and the edge stay whole: while the card's height eases
    // its content already sits at its new place, and is not drawn past the card's shape.
    .clipShape(shape)
    .background { surface(shape) }
    // On the card's own frame and shape: the arrival's laps, then the light that holds
    // and breathes until the owner opens the thread.
    .modifier(
      EdgeChoice(
        edge: edge, arrival: look.arrival, asksForAttention: look.asksForAttention,
        style: CalloutEdgeStyle(
          tone: Self.tone(for: Attention.state(of: thread)), radius: metrics.cardRadius,
          reach: metrics.cardReach), presence: presence)
    )
    .contentShape(shape)
    #if os(iOS)
      .contentShape(.contextMenuPreview, shape)
    #endif
    .onTapGesture(perform: open)
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(look.selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityIdentifier("thread-card")
    .modifier(
      SpokenLabel(
        label: { timed ? label(saying: look.given, refusal: look.refusal) : look.label }, timed: timed)
    )
    .accessibilityAction { open() }
    // The Mac's card has its Hide button in place of the menu's Hide card.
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
    .forgetsPress($pressed, awaitsAnswer: look.awaitsAnswer, requestId: content.requestId)
    .modifier(
      ForgetsFrames(titles: content.buttons.map(\.title), threadId: thread.id, report: cardButtonFrames)
    )
    // The phone's margin is outside everything the card is, so the shape its menu lifts is the card's own.
    .padding(.horizontal, metrics.cardInset)
  }

  /// The title, with what the platform puts on its line: the mark and the time, or the task marker. The
  /// selected card tints this line.
  private func header(selected: Bool) -> some View {
    let large = typeSize.isAccessibilitySize
    let accessories = metrics.cardShowsTasks ? model.accessories(for: thread) : []
    return HStack(alignment: large ? .top : .center, spacing: metrics.markGap) {
      if metrics.cardShowsMark {
        MarkSlot { ThreadMark(state: model.state(of: thread), acknowledged: true) }.onTitleLine()
      }
      Text(thread.title.isEmpty ? "Untitled" : thread.title)
        .font(LLAFont.sans(metrics.titleSize, weight: .medium))
        .foregroundStyle(LLA.Color.ink)
        .lineLimit(large ? 3 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
      if !accessories.isEmpty {
        ThreadAccessoryRun(items: accessories, scale: scale).onTitleLine()
      }
      if metrics.showsTime, let time = SidebarTime.text(for: thread, now: model.now()) {
        ListTime(text: time, ink: true).onTitleLine()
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
  private func details(_ look: Look) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      CardDetails(content: look.content, chipSpacing: metrics.chipSpacing)
      buttonRow(look).padding(.top, metrics.buttonsSpacing)
      if let refusal = look.refusal { CardRefusal(refusal: refusal) }
    }
  }

  /// The buttons and, where `hidesByButton`, Hide at the right end of their line, or on a line of its own
  /// under them when they leave it no room. Room is kept for the spinner a press puts in an answer button,
  /// so the press never moves Hide to another line.
  @ViewBuilder private func buttonRow(_ look: Look) -> some View {
    let buttons = CardButtons(
      buttons: look.buttons, gap: metrics.buttonGap, press: press, report: report(from: look.content))
    if metrics.hidesByButton {
      let awaitsSpinner =
        look.buttons.contains { $0.button.answers } && !look.buttons.contains(where: \.progress)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 0) {
          buttons
          Spacer(minLength: metrics.buttonGap + (awaitsSpinner ? CardCapsule.macSpinnerRoom : 0))
          hideButton
        }
        VStack(alignment: .trailing, spacing: metrics.buttonGap) {
          buttons.frame(maxWidth: .infinity, alignment: .leading)
          hideButton
        }
      }
    } else {
      buttons
    }
  }

  /// Plain muted text, so it does not read as an answer. It answers nothing, so neither the list's hold nor
  /// an answer on its way disables it.
  private var hideButton: some View {
    Button {
      Self.hide(thread, model: model)
    } label: {
      Text("Hide")
        .font(LLAFont.sans(metrics.buttonSize, weight: .medium))
        .foregroundStyle(LLA.Color.muted)
        .fixedSize()
        .padding(.leading, LLA.Space.xs)
        .frame(height: metrics.buttonHeight)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Hide card")
    .accessibilityIdentifier("card-hide")
  }

  /// Open, Review and Answer open the thread; an answer goes to the model, unless it is disabled. A
  /// click and the card's accessibility action both come through here. The hold is asked again: the list may
  /// have changed since the card was drawn. A covered card draws what it last drew, so it answers nothing.
  private func press(_ button: CardButton) {
    guard button.answers else { return open() }
    let held = answersHeld || hold?.holds == true || presence.covered
    Self.answer(button, model: model, held: held, pressed: $pressed)
  }

  /// Tells the layout harness of a button of `content`, while that is what the card says: content that is on
  /// its way out may have a button of the same name as the one in its place. Nil in the app.
  private func report(from content: CardContent) -> ((String, CGRect, Bool) -> Void)? {
    guard let cardButtonFrames else { return nil }
    return { [face, hold, id = thread.id] title, frame, enabled in
      guard face.look?.content == content else { return }
      cardButtonFrames(id, title, frame, enabled, hold?.value.changedAt)
    }
  }

  /// The edge's colour: red for a thread that failed, blue for one that asks.
  static func tone(for state: ThreadState) -> CalloutEdge.Tone { state == .failed ? .failed : .asks }

  /// The fill and, in light, the two shadows, on the card's shape. The edge line, at rest and while
  /// the card asks, is `calloutEdge`'s, so it is one line.
  private func surface(_ shape: RoundedRectangle) -> some View {
    let dark = colorScheme == .dark
    return shape.fill(dark ? LLA.Color.surfaceRaised : LLA.Color.bg)
      .shadow(color: dark ? .clear : .black.opacity(0.06), radius: 0.5, y: 0.5)
      .shadow(color: dark ? .clear : .black.opacity(0.04), radius: 4, y: 2)
  }

  private func open() {
    model.openFromSidebar(thread, showDetail: showDetail.callAsFunction)
  }
}

/// The card's edge: the live one, or a fixed frame when a caller gave one.
private struct EdgeChoice: ViewModifier {
  let edge: CalloutEdgeFrame?
  let arrival: Arrival?
  let asksForAttention: Bool
  let style: CalloutEdgeStyle
  let presence: ListPresence

  @ViewBuilder func body(content: Content) -> some View {
    if let edge {
      content.calloutEdge(frame: edge, style: style)
    } else {
      content.calloutEdge(
        arrival: arrival, asksForAttention: asksForAttention, style: style, presence: presence)
    }
  }
}

/// What a request adds under its ask, on a card and in a popover: the command in a chip, `chipSpacing`
/// under the ask, its directory, and "and N more".
struct CardDetails: View {
  let content: CardContent
  let chipSpacing: CGFloat
  @Environment(\.sidebarMetrics) private var metrics

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let chip = content.chip {
        SidebarCard.chip(chip, lines: content.chipLines).padding(.top, chipSpacing)
      }
      if let directory = content.directory {
        SidebarCard.directory(directory).padding(.top, metrics.directorySpacing)
      }
      if content.more > 0 {
        Text(SidebarCard.more(content.more))
          .modifier(DetailText(color: LLA.Color.subtle))
          .lineLimit(1)
          .padding(.top, metrics.moreSpacing)
      }
    }
  }
}

/// The command in its chip (`SidebarCard.chip`).
private struct CardChip: View {
  let command: String
  let lines: [String]?
  @Environment(\.sidebarMetrics) private var metrics
  @BodyScale() private var scale: CGFloat

  var body: some View {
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
    .font(LLAFont.mono(metrics.chipSize))
    .lineHeight(.exact(points: metrics.chipLine * scale))
    .foregroundStyle(LLA.Color.ink)
    .padding(.horizontal, metrics.chipPadding.width)
    .padding(.vertical, metrics.chipPadding.height)
    .background(
      RoundedRectangle(cornerRadius: metrics.chipRadius, style: .continuous).fill(LLA.Color.surface))
  }
}

/// The type of the lines under the ask that are not the chip's: the directory, "and N more" and what
/// stands under the buttons.
private struct DetailText: ViewModifier {
  let color: Color
  @Environment(\.sidebarMetrics) private var metrics
  @BodyScale() private var scale: CGFloat

  func body(content: Content) -> some View {
    content
      .font(LLAFont.sans(metrics.detailSize))
      .lineHeight(.exact(points: metrics.detailLine * scale))
      .foregroundStyle(color)
  }
}

/// A button, and what the model said of it when it was drawn: a card a thread covers draws the ones it
/// last drew, and asks the model nothing.
struct DrawnButton: Equatable {
  let button: CardButton
  let disabled: Bool
  let progress: Bool
}

/// A `CardContent`'s buttons, on a card and in a popover: in one row at their own widths on the Mac, and
/// across the width under the title on the phone (`CardButtonRow`), always stacked at the accessibility
/// sizes.
struct CardButtons: View {
  let buttons: [DrawnButton]
  let gap: CGFloat
  let press: (CardButton) -> Void
  /// Told each button's title, its frame in the window and whether it can be pressed; nil in the app.
  var report: ((String, CGRect, Bool) -> Void)?
  @Environment(\.sidebarMetrics) private var metrics
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    if metrics.buttonsFill {
      CardButtonRow(gap: gap, fills: true, stacked: typeSize.isAccessibilitySize) { drawn }
    } else {
      HStack(spacing: gap) { drawn }
    }
  }

  private var drawn: some View {
    ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in self.button(button) }
  }

  private func button(_ drawn: DrawnButton) -> some View {
    Button {
      press(drawn.button)
    } label: {
      SidebarCard.capsule(drawn.button, progress: drawn.progress)
    }
    .buttonStyle(.plain)
    .disabled(drawn.disabled)
    // A click on a disabled answer stops here. Under a card's button is the card, whose own click opens
    // the thread: a second press on an answer that is on its way, or a press on one the list holds,
    // would open it.
    .gesture(TapGesture(), including: drawn.disabled ? .all : .subviews)
    .modifier(ReportsFrame(title: drawn.button.title, enabled: !drawn.disabled, report: report))
  }
}

/// Reports where a card's button is drawn, for the layout harness (`\.cardButtonFrames`), and `.null` once
/// it is not. Does nothing without a `report`.
private struct ReportsFrame: ViewModifier {
  private struct Drawn: Equatable {
    var frame: CGRect?
    var enabled: Bool
  }

  let title: String
  let enabled: Bool
  let report: ((String, CGRect, Bool) -> Void)?
  @State private var frame: CGRect?

  func body(content: Content) -> some View {
    if report != nil {
      content
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }, action: { frame = $0 })
        .onChange(of: Drawn(frame: frame, enabled: enabled)) { send() }
        // The list came back from under a thread, with nothing about the button changed.
        .onAppear(perform: send)
        .onDisappear { report?(title, .null, false) }
    } else {
      content
    }
  }

  private func send() {
    if let frame { report?(title, frame, enabled) }
  }
}

/// Reports `.null` for each button the card no longer has, for the layout harness: content on its way out
/// reports nothing itself. Does nothing without a `report`.
private struct ForgetsFrames: ViewModifier {
  let titles: [String]
  let threadId: String
  let report: ((String, String, CGRect, Bool, Date?) -> Void)?

  func body(content: Content) -> some View {
    if let report {
      content.onChange(of: titles) { old, new in
        for title in old where !new.contains(title) { report(threadId, title, .null, false, nil) }
      }
    } else {
      content
    }
  }
}

/// The words of a refused answer, or on the phone of one on its way, under the buttons, whole in their
/// tooltip.
struct CardRefusal: View {
  let refusal: ControlState
  @Environment(\.sidebarMetrics) private var metrics

  var body: some View {
    Text(refusal.label)
      .modifier(DetailText(color: LLA.Color.muted))
      .lineLimit(SidebarCard.refusalLines)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.top, metrics.refusalSpacing)
      .help(refusal.label)
      .accessibilityLabel(refusal.label)
  }
}

extension View {
  /// Forgets the pressed button once its answer is no longer awaited (`SidebarCard.awaitsAnswer`), and
  /// when another request is shown, so its progress never comes back with a later wait that is not its own.
  func forgetsPress(
    _ pressed: Binding<CardButton?>, awaitsAnswer: Bool, requestId: String?
  ) -> some View {
    onChange(of: awaitsAnswer) { _, waiting in
      if !waiting { pressed.wrappedValue = nil }
    }
    .onChange(of: requestId) { pressed.wrappedValue = nil }
  }
}

/// A card's button: a capsule at the environment's `sidebarMetrics`, which on the phone fills the width it
/// is given and grows taller by what its line of text grows. A label too long for the whole of a narrow
/// card's line wraps there rather than being cut. The primary one is ink with the card's fill
/// as its text. A secondary one has ink text on `surfaceRaised` in light, and in dark, where the card is
/// `surfaceRaised`, on ink at `SidebarCard.secondaryFillDark`, so it reads as raised from the card. Its
/// spinner takes the appearance that shows on its fill, and on the phone its label's own colour.
struct CardCapsule: View {
  let title: String
  let isPrimary: Bool
  /// It answers a request, so a press may put its progress before the title. Where it fills its width it
  /// keeps room for that whether or not it shows, so the press never changes how the buttons are laid out.
  var answers = false
  var progress = false
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.sidebarMetrics) private var metrics
  @BodyScale() private var scale: CGFloat

  /// The phone's spinner's side, which grows with the text; the Mac's keeps its own size.
  static let spinnerSide: CGFloat = 14
  /// What the Mac's spinner adds to a button's width: its own size and the space after it.
  static let macSpinnerRoom: CGFloat = 10 + LLA.Space.xs

  var body: some View {
    let fills = metrics.buttonsFill
    let height = Self.height(metrics: metrics, scale: scale)
    let spinner = Self.spinnerSide * scale
    let spare = fills && answers && !progress ? spinner + LLA.Space.xs : 0
    let words = isPrimary ? LLA.Color.bg : LLA.Color.ink
    HStack(spacing: LLA.Space.xs) {
      if progress {
        ProgressView()
          .controlSize(.mini)
          #if os(iOS)
            // It would take the app's tint. The Mac's takes none, and shows by its appearance.
            .tint(words)
          #else
            .environment(
              \.colorScheme, isPrimary ? (colorScheme == .dark ? .light : .dark) : colorScheme
            )
          #endif
          .accessibilityHidden(true)
          .frame(width: fills ? spinner : nil)
      }
      Text(title)
        .font(LLAFont.sans(metrics.buttonSize, weight: .medium))
        .foregroundStyle(words)
        .lineLimit(fills ? nil : 1)
        .multilineTextAlignment(fills ? .center : .leading)
        .fixedSize(horizontal: false, vertical: fills)
    }
    .padding(.horizontal, 10 + spare / 2)
    .padding(.vertical, fills ? (metrics.buttonHeight - metrics.askLine) / 2 : 0)
    .frame(maxWidth: fills ? .infinity : nil, minHeight: fills ? height : nil)
    .frame(height: fills ? nil : height)
    .background { shape(height: height).fill(fill) }
    .contentShape(shape(height: height))
  }

  /// What is drawn and what takes a press, one shape: a press on a corner that is drawn never falls through
  /// to the card, which would open the thread. Round ends where the button fills its width: at that height
  /// a continuous capsule's are flattened. A wrapped label's button keeps the corners of a one-line one,
  /// clear of its words.
  private func shape(height: CGFloat) -> AnyShape {
    metrics.buttonsFill
      ? AnyShape(RoundedRectangle(cornerRadius: height / 2, style: .circular))
      : AnyShape(Capsule(style: .continuous))
  }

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
