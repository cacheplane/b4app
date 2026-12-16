#if os(macOS)
  import AppKit
  import SwiftUI
  import WorkspaceProtocol

  /// The Mac's right panel: a header for the chosen pane and the pane's body below it, for the
  /// selected thread. With more than one pane available a strip of their icons sits above the header.
  struct InspectorPanel: View {
    @Bindable var model: WorkspaceModel
    @Binding var state: InspectorState
    /// The panel is open in the active window; the chosen pane is on screen only while this holds.
    var isOnScreen: Bool

    private var thread: ConversationThread? {
      model.threads.first { $0.id == model.selectedThreadId }
    }

    private var panes: [any InspectorPane] {
      InspectorPanes.all.filter { $0.isAvailable(model: model, thread: thread) }
    }

    private var pane: any InspectorPane {
      panes.first { $0.id == state.paneId } ?? panes.first ?? TasksPane()
    }

    var body: some View {
      let pane = pane
      let thread = thread
      VStack(spacing: 0) {
        if panes.count > 1 {
          strip
          Hairline()
        }
        header(pane, thread: thread)
        Hairline()
        pane.body(
          model: model, thread: thread, isOnScreen: isOnScreen && state.paneId == pane.id
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .background(LLA.Color.surface)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("inspector-panel")
    }

    private func header(_ pane: any InspectorPane, thread: ConversationThread?) -> some View {
      HStack(spacing: LLA.Space.s) {
        Group {
          if let detail = pane.detail(model: model, thread: thread) {
            Text(pane.title).foregroundStyle(LLA.Color.ink)
              + Text(" \u{00B7} \(detail)").foregroundStyle(LLA.Color.muted)
          } else {
            Text(pane.title).foregroundStyle(LLA.Color.ink)
          }
        }
        .font(LLAFont.smallStrong)
        .lineLimit(1)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("inspector-header")
        Spacer(minLength: 0)
        pane.actions(model: model, thread: thread)
      }
      .padding(.horizontal, LLA.Space.m)
      .frame(height: LLA.Metrics.control + LLA.Space.s)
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

  /// The top bar's trailing button: shows or hides the right panel, and nothing else. Its face is the
  /// selected thread's task badge (`TaskBadge`) on the panel glyph.
  struct InspectorButton: View {
    @Bindable var model: WorkspaceModel
    @Binding var state: InspectorState

    static let glyph = "sidebar.trailing"

    private var badge: TaskBadge {
      let activity = model.threads.first { $0.id == model.selectedThreadId }?.activity
      return TaskBadge.of(
        runningTasks: activity?.runningTasks ?? 0, failedTasks: activity?.failedTasks ?? 0)
    }

    /// What VoiceOver says after "Background tasks".
    static func accessibilityValue(_ badge: TaskBadge) -> String? {
      switch badge {
      case .running(let count): "\(count) running"
      case .failed: "A task failed"
      case .plain: nil
      }
    }

    static func help(isOpen: Bool) -> String { isOpen ? "Hide Background" : "Show Background" }

    var body: some View {
      let badge = badge
      Button {
        state.isOpen.toggle()
      } label: {
        TaskBadgeLabel(badge: badge, glyph: Self.glyph)
          .foregroundStyle(state.isOpen ? LLA.Color.ink : LLA.Color.muted)
          // A square for the glyph; the count widens it.
          .padding(.horizontal, badge == .plain || badge == .failed ? 0 : LLA.Space.xs)
          .frame(minWidth: TopBarButton.side, minHeight: TopBarButton.side)
          .contentShape(Rectangle())
      }
      .buttonStyle(.borderless)
      .tint(state.isOpen ? LLA.Color.ink : LLA.Color.muted)
      .help(Self.help(isOpen: state.isOpen))
      .accessibilityLabel("Background tasks")
      .accessibilityValue(Self.accessibilityValue(badge) ?? "")
      .accessibilityIdentifier("inspector-toggle")
    }
  }
#endif
