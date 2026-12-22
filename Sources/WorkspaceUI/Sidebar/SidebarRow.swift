import SwiftUI
import WorkspaceProtocol

/// A thread as one line in the Mac sidebar's list, 30 pt tall inside the rows' radius-8 fill:
/// `mark (12 pt slot) · 8 · title · 8 · task marker · time`. The mark never pulses and the title
/// neither shimmers nor fades, so the working mark's turn is the list's only motion. The title is
/// medium, and the time in ink, while the thread needs the owner (`Attention.needsOwner`). It selects,
/// opens, speaks and offers its actions as `ThreadRow` does; the status phrase is spoken, not drawn. It
/// reports the pointer, its click and its place for the window's popover, and offers "Show details" and
/// what the popover's buttons do as its accessibility actions. While those answer the thread's request
/// it speaks its card's label, so what they answer, and a refusal, is heard.
struct SidebarRow: View {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread
  @Environment(\.showDetail) private var showDetail
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The pointer is over the row.
  @State private var hovering = false
  /// Holds the answers among the row's accessibility actions after what they answer changes.
  @State private var hold: AnswerHoldBox
  @State private var pressed: CardButton?
  /// Whether the list holds its answers because it has just changed.
  private let answersHeld: Bool
  private let onHover: (Bool) -> Void
  private let onDetails: () -> Void
  private let onClick: () -> Void
  /// Given the fill's frame in the window's (global) space.
  private let onFrame: (CGRect) -> Void

  /// `holdInterval` is how long a change holds the answers; only a test gives another.
  init(
    model: WorkspaceModel, thread: ConversationThread, answersHeld: Bool = false,
    holdInterval: TimeInterval = AnswerHold.interval, onHover: @escaping (Bool) -> Void = { _ in },
    onDetails: @escaping () -> Void = {}, onClick: @escaping () -> Void = {},
    onFrame: @escaping (CGRect) -> Void = { _ in }
  ) {
    self.model = model
    self.thread = thread
    self.answersHeld = answersHeld
    self.onHover = onHover
    self.onDetails = onDetails
    self.onClick = onClick
    self.onFrame = onFrame
    _hold = State(initialValue: AnswerHoldBox(interval: holdInterval))
  }

  static let height: CGFloat = 30
  /// The gap between the mark's slot, the title, the task marker and the time.
  static let spacing: CGFloat = LLA.Space.s
  /// The title's size, and the time's mono size (a heading's roll-up uses it too).
  static let titleSize: CGFloat = 13
  static var timeFont: Font { LLAFont.mono(10.5, relativeTo: .caption2) }

  static func titleWeight(needsOwner: Bool) -> Font.Weight { needsOwner ? .medium : .regular }

  static func timeIsInk(needsOwner: Bool) -> Bool { needsOwner }

  var body: some View {
    let state = model.state(of: thread)
    let needsOwner = Attention.needsOwner(thread)
    let selected = model.selectedThreadId == thread.id
    let accessories = model.accessories(for: thread)
    let content = model.popoverContent(for: thread)
    let actions = popoverActions(content)
    Button {
      open()
    } label: {
      // The time is relative to `model.now()`, which nothing announces, so the line is read again every
      // minute.
      TimelineView(.periodic(from: .now, by: 60)) { _ in
        HStack(spacing: Self.spacing) {
          ThreadMark(state: state, acknowledged: true)
          Text(thread.title.isEmpty ? "Untitled" : thread.title)
            .font(
              LLAFont.sans(
                Self.titleSize, weight: Self.titleWeight(needsOwner: needsOwner), relativeTo: .body)
            )
            .foregroundStyle(LLA.Color.ink)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
          if !accessories.isEmpty { ThreadAccessoryRun(items: accessories) }
          if let time = SidebarTime.text(for: thread, now: model.now()) {
            Text(time)
              .font(Self.timeFont)
              .foregroundStyle(Self.timeIsInk(needsOwner: needsOwner) ? LLA.Color.ink : LLA.Color.subtle)
              .lineLimit(1)
              .fixedSize()
          }
        }
      }
      .padding(.horizontal, ThreadRow.contentInset)
      .frame(minHeight: Self.height)
      .background(
        RoundedRectangle(cornerRadius: LLA.Radius.input, style: .continuous)
          .fill(
            LLA.Color.surfaceRaised.opacity(ThreadRow.fillOpacity(selected: selected, hovering: hovering)))
      )
      // On the fill's frame, so the trace follows its rounded edge (x 8–232).
      .arrivalTrace(model.arrival(for: thread), reduceMotion: reduceMotion)
      .contentShape(Rectangle())
      .onHover { inside in
        hovering = inside
        onHover(inside)
      }
      .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }, action: onFrame)
    }
    .buttonStyle(.llaRow)
    #if os(macOS)
      // Outside the button, so the pressed fill spans the same 8–232 as the selection.
      .padding(.horizontal, ThreadRow.fillInset - ThreadRow.sidebarPadding)
    #endif
    .accessibilityIdentifier("thread-row")
    .accessibilityValue(model.threadState(thread).rawValue)
    .accessibilityLabel(spokenLabel(content, accessories: accessories))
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
    .threadRowActions(model: model, thread: thread)
  }

  private func open() {
    onClick()
    model.openFromSidebar(thread, showDetail: showDetail)
  }

  /// The card's label for a thread that needs the owner, else the thread's own.
  private func spokenLabel(_ content: PopoverContent, accessories: [ThreadAccessory]) -> String {
    if case .ask(let card) = content.body {
      return SidebarCard.accessibilityLabel(model: model, thread: thread, content: card)
    }
    return ThreadRow.accessibilityLabel(model: model, thread: thread, accessories: accessories)
  }

  /// The words of the refused answer to the request the popover shows, which the row speaks.
  private func refusal(in content: PopoverContent) -> String? {
    guard case .ask(let card) = content.body, let id = card.requestId else { return nil }
    return SidebarCard.refusal(model.shownAnswerState(requestId: id))?.label
  }

  /// What the popover's buttons do, noting what they answer for the hold.
  private func popoverActions(_ content: PopoverContent) -> [(title: String, run: () -> Void)] {
    hold.note(
      .popover(
        threadId: thread.id, body: content.body, actions: content.actions, refusal: refusal(in: content)))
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
}
