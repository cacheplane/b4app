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
      HStack(spacing: LLA.Space.s) {
        title(pane, thread: thread)
          .font(LLAFont.smallStrong)
          .lineLimit(1)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("inspector-header")
        Spacer(minLength: 0)
        HStack(spacing: TopRow.gap) {
          pane.actions(model: model, thread: thread)
          InspectorButton(model: model, isOpen: true, action: hide)
        }
        .fixedSize()
      }
      .padding(.leading, LLA.Space.m)
      .padding(.trailing, TopRow.edge)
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

  /// The 1 pt rule between the detail and the panel, with an 8 pt drag area over it that sets the
  /// panel's width (clamped to `InspectorState.widthRange`). While dragging only `liveWidth` moves; the
  /// stored `width` (and so the preference and the window minimum) is set once, when the drag ends.
  struct InspectorResizeHandle: View {
    @Binding var width: Double
    /// The width the panel draws at during a drag; nil between drags.
    @Binding var liveWidth: Double?
    /// The width when the drag began; nil between drags. Gesture state, so a drag the system cancels
    /// (onEnded never runs) still resets it, and the cursor and the live width with it.
    @GestureState private var start: Double?
    @State private var hovering = false
    /// Whether this handle has pushed the resize cursor (so every push has one pop).
    @State private var cursorPushed = false

    /// The cursor stays the resize cursor while the pointer is over the handle or a drag is under way,
    /// even if the pointer leaves the handle mid-drag (at either end of the range).
    private var wantsCursor: Bool { hovering || start != nil }

    var body: some View {
      Rectangle().fill(LLA.Color.rule)
        .frame(width: LLA.Metrics.panelRule)
        .frame(maxHeight: .infinity)
        .overlay {
          Color.clear
            .frame(width: LLA.Metrics.panelHandle)
            .contentShape(Rectangle())
            .gesture(
              // Global, so the handle moving under the pointer does not move the translation.
              DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($start) { _, start, _ in
                  if start == nil { start = width }
                }
                .onChanged { drag in
                  liveWidth = Double(
                    InspectorState.clamp(CGFloat(start ?? width) - drag.translation.width))
                }
                .onEnded { drag in
                  // Read from the drag itself: `start` may already be reset, and `width` has not moved.
                  let final = Double(
                    InspectorState.clamp(CGFloat(start ?? width) - drag.translation.width))
                  if final != width { width = final }
                  liveWidth = nil
                }
            )
            // A cancelled drag ends here with nothing stored; an ended one has already stored its width.
            .onChange(of: start) { _, now in
              if now == nil { liveWidth = nil }
            }
            .onHover { hovering = $0 }
            .onChange(of: wantsCursor) { _, wanted in setCursor(wanted) }
            .onDisappear {
              setCursor(false)
              liveWidth = nil
            }
        }
        // Over both neighbours, so the half of the drag area over the panel still takes the drag.
        .zIndex(1)
        .accessibilityElement()
        .accessibilityLabel("Background panel width")
        .accessibilityIdentifier("inspector-resize")
    }

    private func setCursor(_ wanted: Bool) {
      guard wanted != cursorPushed else { return }
      cursorPushed = wanted
      if wanted { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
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

    static func help(isOpen: Bool) -> String { isOpen ? "Hide Background" : "Show Background" }

    var body: some View {
      let badge = badge
      Button(action: action) {
        TaskBadgeLabel(badge: badge, glyph: Self.glyph)
          .foregroundStyle(isOpen ? LLA.Color.ink : LLA.Color.muted)
          // A square for the glyph; the count widens it.
          .padding(.horizontal, badge == .plain || badge == .failed ? 0 : LLA.Space.xs)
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
