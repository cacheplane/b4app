import SwiftUI
import WorkspaceProtocol

/// What a card says and offers. A thread's brief will fill it; until then it is `fallback`, the list's
/// own words and Open.
struct CardContent: Equatable {
  /// What the thread asks of the owner, up to three lines.
  var ask: String
  /// The command a command approval would run, in a chip under the ask.
  var chip: String?
  /// The directory the command would run in, under the chip.
  var directory: String?
  /// How many more requests wait after this one ("and N more").
  var more: Int
  var buttons: [CardButton]

  /// The status phrase the list already has for the thread, with a single Open.
  static func fallback(reason: String) -> CardContent {
    CardContent(ask: reason, chip: nil, directory: nil, more: 0, buttons: [.open])
  }
}

/// A button on a card.
enum CardButton: Equatable {
  /// Selects and opens the thread, as clicking the card does.
  case open

  var title: String {
    switch self {
    case .open: "Open"
    }
  }

  /// Drawn in ink with the card's own fill as its text.
  var isPrimary: Bool {
    switch self {
    case .open: true
    }
  }
}

/// A thread that needs the owner, as a card in the Mac sidebar's list. On a continuous radius-10 fill
/// spanning x 8 to 232: the project's name under "By environment", the header (mark, title on one line,
/// the waiting time in ink, and a × that hides the card until the thread has newer activity), the ask
/// in up to three muted lines under the title, then the buttons. The fill is `bg` in light, with two
/// faint shadows on the shape only; in dark it is `surfaceRaised` with no shadow. `calloutEdge` draws
/// the inset edge line (10% black in light, 10% white in dark, at rest) and the edge that asks for
/// attention. The
/// selected thread's card tints its header line with ink. Clicking
/// the card selects and opens the thread, as a row does; it speaks as one element.
struct SidebarCard: View {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread
  let project: String?
  /// What the card says, when a caller has it; otherwise the list's own words.
  private let content: CardContent?
  /// A fixed frame to draw the edge with, in place of the live one: for a picture of a card at one
  /// moment. The app never sets it.
  private let edge: CalloutEdgeFrame?
  @Environment(\.showDetail) private var showDetail
  @Environment(\.colorScheme) private var colorScheme

  init(
    model: WorkspaceModel, thread: ConversationThread, project: String?, content: CardContent? = nil,
    edge: CalloutEdgeFrame? = nil
  ) {
    self.model = model
    self.thread = thread
    self.project = project
    self.content = content
    self.edge = edge
  }

  static let radius: CGFloat = 10
  static let padding: CGFloat = 11
  /// Between two cards.
  static let gap: CGFloat = 6
  /// The header's line: the title, with the mark, the time and the × centred on it.
  static let headerHeight: CGFloat = 18
  /// The text under the header starts under the title: the mark's 12 pt slot and the 8 pt after it.
  static let indent: CGFloat = LLA.Metrics.mark + SidebarRow.spacing
  /// The project's line, above the header, and the space under it.
  static let projectLine: CGFloat = 14
  static let projectSpacing: CGFloat = 2
  /// The ask: 11.5 pt on a 16 pt line, at most three lines, under the header.
  static let askLine: CGFloat = 16
  static let askLines = 3
  static let askSpacing: CGFloat = 2
  /// Above the buttons, and their capsule's height.
  static let buttonsSpacing: CGFloat = 8
  static let buttonHeight: CGFloat = 24
  /// The ×'s square.
  static let dismissSide: CGFloat = 14
  /// The selected card's header tint, of ink.
  static let selectionTint: Double = 0.08

  /// Hides the thread's card: what the × and the "Hide card" action do.
  static func hide(_ thread: ConversationThread, model: WorkspaceModel) {
    model.dismissCard(thread)
  }

  var body: some View {
    let reason = model.reasonLine(for: thread)
    let content = content ?? .fallback(reason: reason)
    let label = ThreadRow.accessibilityLabel(model: model, thread: thread)
    let selected = model.selectedThreadId == thread.id
    // The time is relative to `model.now()`, which nothing announces, so the card is read again every
    // minute.
    TimelineView(.periodic(from: .now, by: 60)) { _ in
      VStack(alignment: .leading, spacing: 0) {
        if let project {
          Text(project)
            .font(LLAFont.sans(10.5, relativeTo: .caption2))
            .foregroundStyle(LLA.Color.subtle)
            .lineLimit(1)
            .lineHeight(.exact(points: Self.projectLine))
            .padding(.leading, Self.indent)
            .padding(.bottom, Self.projectSpacing)
        }
        header(selected: selected)
        Text(content.ask)
          .font(LLAFont.sans(11.5, relativeTo: .caption))
          .lineHeight(.exact(points: Self.askLine))
          .foregroundStyle(LLA.Color.muted)
          .lineLimit(Self.askLines)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.leading, Self.indent)
          .padding(.top, Self.askSpacing)
        HStack(spacing: LLA.Space.xs) {
          ForEach(content.buttons, id: \.title) { button($0) }
        }
        .padding(.leading, Self.indent)
        .padding(.top, Self.buttonsSpacing)
      }
      .padding(Self.padding)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background { surface }
    // On the card's own frame and shape: the arrival's laps, then the attention line and shadow that hold
    // and breathe until the owner opens the thread.
    .modifier(
      EdgeChoice(
        edge: edge, arrival: model.arrival(for: thread), asksForAttention: model.cardAsksForAttention(thread),
        radius: Self.radius)
    )
    .contentShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
    .onTapGesture(perform: open)
    #if os(macOS)
      // Out to the rows' fill inset, so the card spans the same x 8 to 232.
      .padding(.horizontal, ThreadRow.fillInset - ThreadRow.sidebarPadding)
    #endif
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityIdentifier("thread-card")
    // The row's label already speaks the status phrase; the ask follows only when it says more.
    .accessibilityLabel(content.ask == reason ? label : "\(label), \(content.ask)")
    .accessibilityAction { open() }
    // The outer modifier's action is listed first: Open, then Hide card.
    .accessibilityAction(named: "Hide card") { Self.hide(thread, model: model) }
    .accessibilityAction(named: "Open") { open() }
    .threadRowActions(model: model, thread: thread)
  }

  /// The mark, the title, the time and the ×; the selected card tints this line.
  private func header(selected: Bool) -> some View {
    HStack(spacing: SidebarRow.spacing) {
      ThreadMark(state: model.state(of: thread), acknowledged: true)
      Text(thread.title.isEmpty ? "Untitled" : thread.title)
        .font(LLAFont.sans(SidebarRow.titleSize, weight: .medium, relativeTo: .body))
        .foregroundStyle(LLA.Color.ink)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let time = SidebarTime.text(for: thread, now: model.now()) {
        Text(time)
          .font(SidebarRow.timeFont)
          .foregroundStyle(LLA.Color.ink)
          .lineLimit(1)
          .fixedSize()
      }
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
    .frame(height: Self.headerHeight)
    .background {
      if selected {
        // Out to 3 pt inside the card's sides, and 4 pt above and below the line.
        RoundedRectangle(cornerRadius: LLA.Radius.input - 1, style: .continuous)
          .fill(LLA.Color.ink.opacity(Self.selectionTint))
          .padding(.horizontal, -(Self.padding - 3))
          .padding(.vertical, -4)
      }
    }
  }

  private func button(_ button: CardButton) -> some View {
    Button {
      switch button {
      case .open: open()
      }
    } label: {
      Text(button.title)
        .font(LLAFont.sans(11.5, weight: .medium, relativeTo: .caption))
        .foregroundStyle(button.isPrimary ? LLA.Color.bg : LLA.Color.ink)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: Self.buttonHeight)
        .background(Capsule().fill(button.isPrimary ? LLA.Color.ink : LLA.Color.surfaceRaised))
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
  }

  /// The fill and, in light, the two shadows, on the card's shape. The edge line, at rest and while
  /// the card asks, is `calloutEdge`'s, so it is one line.
  private var surface: some View {
    let dark = colorScheme == .dark
    return RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
      .fill(dark ? LLA.Color.surfaceRaised : LLA.Color.bg)
      .shadow(color: dark ? .clear : .black.opacity(0.06), radius: 0.5, y: 0.5)
      .shadow(color: dark ? .clear : .black.opacity(0.04), radius: 4, y: 2)
  }

  private func open() {
    // Select before showing the detail, so the detail coming on screen cannot mark the thread that was
    // open before (still loaded until `openThread` replaces it) read.
    model.selectedThreadId = thread.id
    showDetail()
    Task { await model.openThread(id: thread.id) }
  }
}

/// The card's edge: the live one, or a fixed frame when a caller gave one.
private struct EdgeChoice: ViewModifier {
  let edge: CalloutEdgeFrame?
  let arrival: Arrival?
  let asksForAttention: Bool
  let radius: CGFloat

  @ViewBuilder func body(content: Content) -> some View {
    if let edge {
      content.calloutEdge(frame: edge, radius: radius)
    } else {
      content.calloutEdge(arrival: arrival, asksForAttention: asksForAttention, radius: radius)
    }
  }
}
