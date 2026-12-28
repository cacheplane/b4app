import SwiftUI
import WorkspaceProtocol

/// A row's popover: the mark and status line, the title, what the thread asks, does or last said,
/// the project and agent, and the buttons. Draws a `PopoverContent`; decides nothing.
struct SidebarPopover: View {
  let model: WorkspaceModel
  let thread: ConversationThread
  /// Whether the list holds its answers because it has just changed.
  private let answersHeld: Bool
  private let close: () -> Void
  /// The answer button the owner pressed, which shows its progress while the answer is on its way.
  @State private var pressed: CardButton?
  /// When the popover opened, moved to another row or last changed what it says.
  @State private var hold: AnswerHoldBox
  /// The change whose hold has run out: set only to draw the popover again with its buttons live.
  @State private var holdEnded: Date?
  /// How often the status line's time is read again.
  private let tick: TimeInterval
  @Environment(\.showDetail) private var showDetail
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(
    model: WorkspaceModel, thread: ConversationThread, answersHeld: Bool, close: @escaping () -> Void
  ) {
    self.init(
      model: model, thread: thread, answersHeld: answersHeld, holdInterval: AnswerHold.interval, close: close)
  }

  /// `holdInterval` is how long a change holds the answer buttons, and `tick` how often the time is read;
  /// only a test gives others.
  init(
    model: WorkspaceModel, thread: ConversationThread, answersHeld: Bool, holdInterval: TimeInterval,
    tick: TimeInterval = 60, close: @escaping () -> Void
  ) {
    self.model = model
    self.thread = thread
    self.answersHeld = answersHeld
    self.tick = tick
    self.close = close
    _hold = State(initialValue: AnswerHoldBox(interval: holdInterval))
  }

  /// The popover's width, its padding included.
  static let width: CGFloat = 256
  static let padding = CGSize(width: 14, height: 12)
  /// Line 1 and the project and agent: 11 pt on a 14 pt line.
  static let smallLine: CGFloat = 14
  static let markSpacing: CGFloat = 6
  static let titleLine: CGFloat = 17
  static let titleLines = 2
  static let titleSpacing: CGFloat = 3
  static let bodyLine: CGFloat = 17
  static let bodyLines = 4
  static let bodySpacing: CGFloat = 4
  static let chipSpacing: CGFloat = 8
  static let footerSpacing: CGFloat = 8
  static let buttonsSpacing: CGFloat = 10
  static let buttonGap: CGFloat = 6

  var body: some View {
    let content = model.popoverContent(for: thread)
    let requestId = requestId(of: content)
    let refusal = requestId.flatMap { model.shownAnswerState(requestId: $0) }
    let held = isHeld(for: content, refusal: refusal)
    // The status line's time is relative to `model.now()`, which nothing announces, so it is read again
    // every minute.
    TimelineView(.periodic(from: .now, by: tick)) { _ in
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Self.markSpacing) {
          if content.state != .quiet { ThreadMark(state: content.state, acknowledged: true) }
          small(model.popoverContent(for: thread).statusLine)
        }
        .frame(height: Self.smallLine)
        Text(content.title)
          .font(LLAFont.sans(13, weight: .semibold, relativeTo: .body))
          .lineHeight(.exact(points: Self.titleLine))
          .foregroundStyle(LLA.Color.ink)
          .lineLimit(Self.titleLines)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, Self.titleSpacing)
        // One view per body, so new words fade in and never turn into one another.
        said(content.body)
          .id(content.body)
          .transition(SidebarMotion.contentTransition(reduceMotion: reduceMotion))
        if let footer = content.footer { small(footer).padding(.top, Self.footerSpacing) }
        buttons(content.actions, held: held)
        if let refusal { CardRefusal(refusal: refusal) }
      }
      // Zero-length: the popover takes its new height at once while the words fade on their own clock. (A
      // transition runs only in an animated change.)
      .animation(.linear(duration: 0), value: content.body)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Self.padding.width)
    .padding(.vertical, Self.padding.height)
    .frame(width: Self.width)
    .background { PopoverSurface() }
    // A click between the buttons stays here; it does not reach what the popover covers.
    .contentShape(RoundedRectangle(cornerRadius: PopoverChrome.radius, style: .continuous))
    .onTapGesture {}
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("thread-popover")
    .forgetsPress(
      $pressed, awaitsAnswer: SidebarCard.awaitsAnswer(pressed, model: model), requestId: requestId
    )
    .redraws(atEndOf: hold, ended: $holdEnded)
  }

  /// Notes what this pass draws, the title, the footer and a refusal's words among it, and says whether
  /// the answers are held. The status line is not noted: a minute passing changes its words and moves
  /// nothing.
  private func isHeld(for content: PopoverContent, refusal: ControlState?) -> Bool {
    // Read so that the hold running out draws the popover again.
    _ = holdEnded
    hold.note(.popover(threadId: thread.id, content: content, refusal: refusal?.label))
    return answersHeld || hold.holds
  }

  private func requestId(of content: PopoverContent) -> String? {
    if case .ask(let card) = content.body { card.requestId } else { nil }
  }

  private func small(_ words: String) -> some View {
    Text(words)
      .font(LLAFont.sans(11, relativeTo: .caption2))
      .lineHeight(.exact(points: Self.smallLine))
      .foregroundStyle(LLA.Color.subtle)
      .lineLimit(1)
  }

  @ViewBuilder private func said(_ body: PopoverContent.Body) -> some View {
    switch body {
    case .ask(let card):
      VStack(alignment: .leading, spacing: 0) {
        words(card.ask, lines: card.askWhole ? nil : Self.bodyLines)
        CardDetails(content: card, chipSpacing: Self.chipSpacing)
      }
    case .words(let text):
      words(text, lines: Self.bodyLines)
    case .none:
      EmptyView()
    }
  }

  private func words(_ text: String, lines: Int?) -> some View {
    Text(text)
      .font(LLAFont.sans(12, relativeTo: .caption))
      .lineHeight(.exact(points: Self.bodyLine))
      .foregroundStyle(LLA.Color.muted)
      .lineLimit(lines)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.top, Self.bodySpacing)
  }

  @ViewBuilder private func buttons(_ actions: PopoverContent.Actions, held: Bool) -> some View {
    switch actions {
    case .card(let buttons):
      CardButtons(
        buttons: SidebarCard.drawn(buttons, model: model, held: held, pressed: pressed),
        gap: Self.buttonGap, press: press
      )
      .padding(.top, Self.buttonsSpacing)
    case .archive: archiveButton("Archive", archived: true)
    case .unarchive: archiveButton("Unarchive", archived: false)
    case .none: EmptyView()
    }
  }

  private func archiveButton(_ title: String, archived: Bool) -> some View {
    Button {
      close()
      Task { await model.archiveFromList(thread, archived: archived) }
    } label: {
      CardCapsule(title: title, isPrimary: false)
    }
    .buttonStyle(.plain)
    .padding(.top, Self.buttonsSpacing)
  }

  private func press(_ button: CardButton) {
    guard button.answers else {
      close()
      model.openFromSidebar(thread, showDetail: showDetail.callAsFunction)
      return
    }
    SidebarCard.answer(button, model: model, held: answersHeld || hold.holds, pressed: $pressed)
  }
}

/// The popover's drawn chrome: its fill's corners, its line and shadows, and its arrow.
enum PopoverChrome {
  static let radius: CGFloat = 12
  static let lineWidth: CGFloat = 0.5
  /// The arrow is a square of this side turned 45 degrees, half of it outside the leading edge.
  static let arrowSide: CGFloat = 10
  static let moveDuration: TimeInterval = 0.16

  struct Ink: Equatable {
    /// White, or black.
    var white: Bool
    var opacity: Double
    var color: Color { (white ? Color.white : .black).opacity(opacity) }
  }

  struct Shadow: Equatable {
    var ink: Ink
    var radius: CGFloat
    var y: CGFloat
  }

  static func line(_ scheme: ColorScheme) -> Ink {
    scheme == .dark ? Ink(white: true, opacity: 0.16) : Ink(white: false, opacity: 0.12)
  }

  static func shadows(_ scheme: ColorScheme) -> [Shadow] {
    scheme == .dark
      ? [Shadow(ink: Ink(white: false, opacity: 0.55), radius: 14, y: 10)]
      : [
        Shadow(ink: Ink(white: false, opacity: 0.06), radius: 1, y: 1),
        Shadow(ink: Ink(white: false, opacity: 0.14), radius: 14, y: 10),
      ]
  }

  /// How the popover moves to another row: under Reduce Motion, at once.
  static func move(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: moveDuration)
  }
}

/// The popover's fill with its shadows, each cast by the shape alone, and its line just outside it.
private struct PopoverSurface: View {
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: PopoverChrome.radius, style: .continuous)
    ZStack {
      ForEach(Array(PopoverChrome.shadows(colorScheme).enumerated()), id: \.offset) { _, shadow in
        shape.fill(LLA.Color.bg).shadow(color: shadow.ink.color, radius: shadow.radius, y: shadow.y)
      }
      shape.inset(by: -PopoverChrome.lineWidth)
        .strokeBorder(PopoverChrome.line(colorScheme).color, lineWidth: PopoverChrome.lineWidth)
    }
  }
}

/// The popover's arrow, centred on its leading edge: the fill, covering the edge's line behind it, and the
/// line on the two sides that stand outside.
struct PopoverArrow: View {
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let side = PopoverChrome.arrowSide
    let half = PopoverChrome.lineWidth / 2
    ZStack {
      Rectangle().fill(LLA.Color.bg)
      // The leading and bottom sides, which the turn brings to face the sidebar.
      Path { path in
        path.move(to: CGPoint(x: -half, y: 0))
        path.addLine(to: CGPoint(x: -half, y: side + half))
        path.addLine(to: CGPoint(x: side, y: side + half))
      }
      .stroke(PopoverChrome.line(colorScheme).color, lineWidth: PopoverChrome.lineWidth)
    }
    .frame(width: side, height: side)
    .rotationEffect(.degrees(45))
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
