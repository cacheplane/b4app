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

/// What a held row of the phone's list shows above its menu: the Mac popover's lines without its buttons,
/// by the phone's numbers. The system gives its shape and shadow, and its text size and appearance; of the
/// list's own values it has none, so what it needs is given to it. It opens at the size it keeps, since
/// one that grew would move the menu under a finger: words not read yet have room for the most lines they
/// can take, which they fill once. Nothing it has said changes after that.
struct SidebarPreview: View {
  private let model: WorkspaceModel
  private let thread: ConversationThread
  private let width: CGFloat
  private let columns: Int
  /// What it opened with; nil until it is first drawn for a row under a thread, which had worked out none.
  @State private var opened: PopoverContent?
  @State private var reserves: Bool
  /// What filled the room it kept.
  @State private var read: PopoverContent?
  /// The account its peek was begun in.
  @State private var generation: Int?
  @Environment(\.dynamicTypeSize) private var typeSize
  @BodyScale() private var scale: CGFloat

  static let padding: CGFloat = 16
  private static let metrics = SidebarMetrics.phone

  /// `drawn` is what the row's own pass says, nil under a thread; `reserves` that its details are not read.
  init(
    model: WorkspaceModel, thread: ConversationThread, drawn: PopoverContent?, reserves: Bool,
    width: CGFloat, columns: Int
  ) {
    self.model = model
    self.thread = thread
    self.width = width
    self.columns = columns
    _opened = State(initialValue: drawn)
    _reserves = State(initialValue: reserves)
  }

  var body: some View {
    let opened = opened ?? model.popoverContent(for: thread, columns: columns)
    let waits = reserves && opened.body == .none
    let read = read ?? (waits ? arrived(for: opened) : nil)
    DrawnWhole {
      lines(opened, read: read, waits: waits)
        .padding(Self.padding)
        .frame(width: width, alignment: .leading)
    }
    .background(LLA.Color.bg)
    .environment(\.sidebarMetrics, Self.metrics)
    .onChange(of: read, initial: true) { if self.read == nil { self.read = $1 } }
    .onAppear {
      self.opened = opened
      generation = model.accountGeneration
      model.beginPeek(thread.id)
    }
    .onDisappear {
      if generation == model.accountGeneration { model.endPeek(thread.id) }
      generation = nil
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
