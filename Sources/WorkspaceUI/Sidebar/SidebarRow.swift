import SwiftUI
import WorkspaceProtocol

/// A thread as one line in the Mac sidebar's list, 30 pt tall inside the rows' radius-8 fill:
/// `mark (12 pt slot) · 8 · title · 8 · task marker · time`. The mark never pulses and the title
/// neither shimmers nor fades, so the working mark's turn is the list's only motion. The title is
/// medium, and the time in ink, while the thread needs the owner (`Attention.needsOwner`). It selects,
/// opens, speaks and offers its actions as `ThreadRow` does; the status phrase is spoken, not drawn.
struct SidebarRow: View {
  @Bindable var model: WorkspaceModel
  let thread: ConversationThread
  @Environment(\.showDetail) private var showDetail
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The pointer is over the row.
  @State private var hovering = false

  init(model: WorkspaceModel, thread: ConversationThread) {
    self.model = model
    self.thread = thread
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
    Button {
      // Select before showing the detail, so the detail coming on screen cannot mark the thread that
      // was open before (still loaded until `openThread` replaces it) read.
      model.selectedThreadId = thread.id
      showDetail()
      Task { await model.openThread(id: thread.id) }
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
      .onHover { hovering = $0 }
    }
    .buttonStyle(.llaRow)
    #if os(macOS)
      // Outside the button, so the pressed fill spans the same 8–232 as the selection.
      .padding(.horizontal, ThreadRow.fillInset - ThreadRow.sidebarPadding)
    #endif
    .accessibilityIdentifier("thread-row")
    .accessibilityValue(model.threadState(thread).rawValue)
    .accessibilityLabel(ThreadRow.accessibilityLabel(model: model, thread: thread, accessories: accessories))
    .threadRowActions(model: model, thread: thread)
  }
}
