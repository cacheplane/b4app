import SwiftUI
import WorkspaceProtocol

/// What a held row says and offers, worked out once in the pass that draws the row. Its preview, its menu
/// and its accessibility actions all take it from here, with one number of columns, so the preview never
/// says one command above another's Allow once.
struct HeldRow {
  let content: PopoverContent
  /// A hidden card's answers; nil for any other row.
  let answers: MenuAnswers?
  /// The words are still to be read.
  let reserves: Bool

  init(model: WorkspaceModel, thread: ConversationThread, columns: Int) {
    content = model.popoverContent(for: thread, columns: columns)
    answers = model.menuAnswers(for: thread, columns: columns)
    reserves = content.body == .none && !model.hasCurrentDetails(thread.id)
  }

  /// What the thread asks, for one that needs the owner.
  var ask: CardContent? { if case .ask(let card) = content.body { card } else { nil } }
}

/// The answers the preview over a row's menu speaks for, which it notes as it opens. The system makes the
/// preview and the menu, each when it likes, so that both are about one ask is checked, not trusted.
final class PreviewedAnswers {
  var answers: MenuAnswers?

  func speaks(for drawn: MenuAnswers) -> Bool { answers?.asksTheSame(as: drawn) == true }
}

/// A held row's answers as its menu and its accessibility actions give them. Everything that may refuse one
/// is asked as it is pressed: the menu may have been open since before any of it.
struct RowAnswers {
  let model: WorkspaceModel
  let held: HeldRow
  /// The list's hold and cover; without them `answersHeld`, the hold the row was drawn with.
  let listHold: AnswerHoldBox?
  let answersHeld: Bool
  /// The row's own hold: the list's watches its cards, and this thread has none.
  let hold: AnswerHoldBox
  let previewed: PreviewedAnswers

  /// A hidden card's answers. One is sent only if the preview over the menu said what it answers; else it
  /// is refused as the holds refuse one.
  var menu: [RowAnswer] {
    guard let answers = held.answers else { return [] }
    return answers.buttons.map { button in
      RowAnswer(
        button: button, disabled: SidebarCard.disables(button, model: model, held: answersHeld),
        press: { answer(button, drawn: answers, unread: !previewed.speaks(for: answers)) })
    }
  }

  /// What the hidden card's buttons do for VoiceOver, which has no preview: the row's label says the ask.
  /// The buttons that answer nothing `open` the thread.
  func actions(open: @escaping () -> Void) -> [(title: String, run: () -> Void)] {
    (held.ask?.buttons ?? []).compactMap { button in
      guard button.answers else { return (button.title, open) }
      guard let answers = held.answers, answers.buttons.contains(button) else { return nil }
      return (button.title, { answer(button, drawn: answers) })
    }
  }

  private func answer(_ button: CardButton, drawn: MenuAnswers, unread: Bool = false) {
    let refused = unread || (listHold?.refuses ?? answersHeld) || hold.holds
    Task { await model.answerFromMenu(button, drawn: drawn, held: refused) }
  }
}

/// What a held row of the phone's list shows above its menu: the Mac popover's lines without its buttons,
/// by the phone's numbers. The system gives its shape and shadow, and its text size and appearance; of the
/// list's own values it has none, so what it needs is given to it. It opens at the size it keeps, since
/// one that grew would move the menu under a finger: words not read yet have room for the most lines they
/// can take, which they fill once. Nothing it has said changes after that, until it closes.
struct SidebarPreview: View {
  private let model: WorkspaceModel
  private let thread: ConversationThread
  private let width: CGFloat
  private let columns: Int
  private let held: HeldRow?
  /// What it opened with. The system keeps a closed preview's state for the row's next hold, so closing
  /// lets go of this and of `read`.
  @State private var opened: HeldRow?
  /// What filled the room it kept.
  @State private var read: PopoverContent?
  /// The account its peek was begun in.
  @State private var generation: Int?
  private let previewed: PreviewedAnswers?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.dynamicTypeSize) private var typeSize
  @BodyScale() private var scale: CGFloat

  static let padding: CGFloat = 16
  /// The corners the system gives an iPhone's preview, which its line follows. A shape named on the preview
  /// is ignored, and one named on the row moves the menu to its other side.
  private static let shape = RoundedRectangle(cornerRadius: 32, style: .continuous)
  private static let metrics = SidebarMetrics.phone

  private static var isPhone: Bool {
    #if os(iOS)
      UIDevice.current.userInterfaceIdiom == .phone
    #else
      true
    #endif
  }

  /// `held` is what the row's own pass says, nil under a thread, where the row works out none.
  init(
    model: WorkspaceModel, thread: ConversationThread, held: HeldRow?, previewed: PreviewedAnswers? = nil,
    width: CGFloat, columns: Int
  ) {
    self.model = model
    self.thread = thread
    self.width = width
    self.columns = columns
    self.held = held
    self.previewed = previewed
  }

  /// What a preview draws, which is what it opened with, and the answers that speaks for, whatever its row
  /// has come to hold since. A row under a thread offers none, so its preview speaks for none.
  static func drawn(opened: HeldRow?, held: HeldRow?, now: () -> HeldRow) -> (HeldRow, MenuAnswers?) {
    let row = opened ?? held ?? now()
    return (row, held == nil ? nil : row.answers)
  }

  var body: some View {
    let (drawn, answers) = Self.drawn(opened: opened, held: held) {
      HeldRow(model: model, thread: thread, columns: columns)
    }
    let read = read ?? (drawn.reserves ? arrived(for: drawn.content) : nil)
    DrawnWhole {
      lines(drawn.content, read: read, waits: drawn.reserves)
        .padding(Self.padding)
        .frame(width: width, alignment: .leading)
    }
    .background(LLA.Color.bg)
    // `bg` is darker than the dimmed list, where the system's shadow does not show. Not on an iPad, whose
    // corners are not known to be these.
    .overlay {
      if colorScheme == .dark, Self.isPhone {
        Self.shape.strokeBorder(PopoverChrome.line(.dark).color, lineWidth: PopoverChrome.lineWidth)
      }
    }
    .environment(\.sidebarMetrics, Self.metrics)
    .onChange(of: read) { if opened != nil, self.read == nil { self.read = $1 } }
    .onAppear {
      opened = drawn
      self.read = read
      previewed?.answers = answers
      generation = model.accountGeneration
      model.beginPeek(thread.id)
    }
    .onDisappear {
      if generation == model.accountGeneration { model.endPeek(thread.id) }
      (opened, self.read, generation) = (nil, nil, nil)
    }
  }

  /// What the model says of the thread as it was when the preview opened, once that has words and they are
  /// about the state it says.
  private func arrived(for opened: PopoverContent) -> PopoverContent? {
    let now = model.popoverContent(for: thread, columns: columns)
    guard case .words = now.body, now.state == opened.state else { return nil }
    return now
  }

  private func lines(_ opened: PopoverContent, read: PopoverContent?, waits: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: SidebarPopover.markSpacing) {
        if opened.state != .quiet { ThreadMark(state: opened.state, acknowledged: true) }
        small((read ?? opened).statusLine)
      }
      .frame(height: Self.metrics.detailLine * scale)
      Text(opened.title)
        .font(LLAFont.sans(Self.metrics.titleSize, weight: .semibold))
        .lineHeight(.exact(points: Self.metrics.headerLine * scale))
        .foregroundStyle(LLA.Color.ink)
        .lineLimit(typeSize.isAccessibilitySize ? 3 : SidebarPopover.titleLines)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, SidebarPopover.titleSpacing)
      if waits {
        words(read.flatMap(Self.words) ?? " ").lineLimit(SidebarPopover.bodyLines, reservesSpace: true)
      } else {
        said(opened.body)
      }
      if let footer = opened.footer { small(footer).padding(.top, SidebarPopover.footerSpacing) }
    }
  }

  private static func words(_ content: PopoverContent) -> String? {
    if case .words(let text) = content.body { text } else { nil }
  }

  @ViewBuilder private func said(_ body: PopoverContent.Body) -> some View {
    switch body {
    case .ask(let card):
      words(card.ask).lineLimit(card.askWhole ? nil : SidebarPopover.bodyLines)
      CardDetails(content: card, chipSpacing: SidebarPopover.chipSpacing)
    case .words(let text):
      words(text).lineLimit(SidebarPopover.bodyLines)
    case .none:
      EmptyView()
    }
  }

  private func words(_ text: String) -> some View {
    Text(text)
      .font(LLAFont.sans(Self.metrics.askSize))
      .lineHeight(.exact(points: Self.metrics.askLine * scale))
      .foregroundStyle(LLA.Color.muted)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.top, SidebarPopover.bodySpacing)
  }

  private func small(_ words: String) -> some View {
    Text(words)
      .font(LLAFont.sans(Self.metrics.detailSize))
      .lineHeight(.exact(points: Self.metrics.detailLine * scale))
      .foregroundStyle(LLA.Color.subtle)
      .lineLimit(1)
  }
}

/// Draws its one view at its own size, scaled down whole where there is less room than that. On a phone
/// held sideways the system gives a preview less than it asks for, and would cut what does not fit.
struct DrawnWhole<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    let name = "room"
    TakesLess {
      content.visualEffect { content, own in
        let room = own.bounds(of: .named(name))?.size ?? own.size
        return content.scaleEffect(
          min(room.width / max(own.size.width, 1), room.height / max(own.size.height, 1), 1))
      }
    }
    .coordinateSpace(.named(name))
  }

  /// Asks for its view's own size and takes any smaller one, the view in the middle and as large as it was.
  private struct TakesLess: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      let own = subviews[0].sizeThatFits(.unspecified)
      return CGSize(
        width: min(own.width, proposal.width ?? own.width),
        height: min(own.height, proposal.height ?? own.height))
    }

    func placeSubviews(
      in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
      subviews[0].place(
        at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
    }
  }
}
