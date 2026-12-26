#if os(macOS)
  import AppKit
  import SwiftUI
  import WorkspaceProtocol

  /// The right column's top row, in place of a header in the panel: the chosen pane's title and detail,
  /// its actions, then the column's toggle. When space is short the detail is cut first.
  struct InspectorTopRow: View {
    let model: WorkspaceModel
    let paneId: String
    /// Hides the column.
    let hide: () -> Void

    var body: some View {
      let thread = model.threads.first { $0.id == model.selectedThreadId }
      let pane = InspectorPanes.chosen(paneId, model: model, thread: thread)
      let toggle = InspectorButton(model: model, isOpen: true, action: hide)
      HStack(spacing: LLA.Space.s) {
        title(pane, thread: thread)
          .font(LLAFont.smallStrong)
          .lineLimit(1)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("inspector-header")
        Spacer(minLength: 0)
        HStack(spacing: TopRow.gap) {
          pane.actions(model: model, thread: thread)
          toggle
        }
        .fixedSize()
      }
      .padding(.leading, LLA.Space.m)
      .padding(.trailing, toggle.inset)
      .frame(height: TopRow.height)
    }

    private func title(_ pane: any InspectorPane, thread: ConversationThread?) -> Text {
      let title = Text(pane.title).foregroundStyle(LLA.Color.ink)
      guard let detail = pane.detail(model: model, thread: thread) else { return title }
      return title + Text(" \u{00B7} \(detail)").foregroundStyle(LLA.Color.muted)
    }
  }

  /// The Mac's right panel under its top row: the chosen pane's body, for the selected thread. With more
  /// than one pane available a strip of their icons sits above it.
  struct InspectorPanel: View {
    @Bindable var model: WorkspaceModel
    @Binding var state: InspectorState
    /// The panel shows in the active window; the chosen pane is on screen only while this holds.
    var isOnScreen: Bool

    private var thread: ConversationThread? {
      model.threads.first { $0.id == model.selectedThreadId }
    }

    private var panes: [any InspectorPane] { InspectorPanes.available(model: model, thread: thread) }

    var body: some View {
      let thread = thread
      let pane = InspectorPanes.chosen(state.paneId, model: model, thread: thread)
      VStack(spacing: 0) {
        if panes.count > 1 {
          strip
          Hairline()
        }
        pane.body(
          model: model, thread: thread, isOnScreen: isOnScreen && state.paneId == pane.id
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .background(LLA.Color.surface)
    }

    private var strip: some View {
      HStack(spacing: LLA.Space.xs) {
        ForEach(panes, id: \.id) { pane in
          Button {
            state.paneId = pane.id
          } label: {
            Image(systemName: pane.systemImage)
              .foregroundStyle(pane.id == state.paneId ? LLA.Color.ink : LLA.Color.muted)
              .frame(width: TopBarButton.side, height: TopBarButton.side)
              .contentShape(Rectangle())
          }
          .buttonStyle(.borderless)
          .help(pane.title)
          .accessibilityLabel(pane.title)
          .accessibilityAddTraits(pane.id == state.paneId ? .isSelected : [])
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, LLA.Space.m)
      .frame(height: LLA.Metrics.control + LLA.Space.s)
    }
  }

  /// The right column's toggle, in its own top row while it shows and at the end of the middle's while it
  /// does not. Its face is the selected thread's task badge (`TaskBadge`) on the panel glyph.
  struct InspectorButton: View {
    let model: WorkspaceModel
    let isOpen: Bool
    let action: () -> Void

    static let glyph = "sidebar.trailing"

    private var badge: TaskBadge {
      model.selectedThreadId.map { model.taskBadge(forThread: $0) } ?? .plain
    }

    /// The padding inside the button at each end of a count.
    private static let countPadding = LLA.Space.xs

    /// From its row's end to the button, which puts what it draws on the margin: the glyph, or the count.
    var inset: CGFloat {
      if case .running = badge { return TopRow.edge - Self.countPadding }
      return TopRow.toggleInset
    }

    static func help(isOpen: Bool) -> String { isOpen ? "Hide Background" : "Show Background" }

    var body: some View {
      let badge = badge
      Button(action: action) {
        TaskBadgeLabel(badge: badge, glyph: Self.glyph)
          .foregroundStyle(isOpen ? LLA.Color.ink : LLA.Color.muted)
          // A square for the glyph; the count widens it.
          .padding(.horizontal, badge == .plain || badge == .failed ? 0 : Self.countPadding)
          .frame(minWidth: TopBarButton.side, minHeight: TopBarButton.side)
          .contentShape(Rectangle())
      }
      .buttonStyle(.borderless)
      .tint(isOpen ? LLA.Color.ink : LLA.Color.muted)
      .help(Self.help(isOpen: isOpen))
      .accessibilityLabel(Self.help(isOpen: isOpen))
      .accessibilityValue(badge.accessibilityValue ?? "")
      .accessibilityIdentifier("inspector-toggle")
    }
  }
#endif
