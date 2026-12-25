#if os(macOS)
  import AppKit
  import SwiftUI

  /// The drag area over a side column's inner edge, 8 pt wide over the column's 1 pt rule, that sets the
  /// side's width inside `range` (`WindowColumns.dragRange`). While dragging only `liveWidth` moves;
  /// `commit` is called once, when the drag ends at another width than it began at. A press that moves no
  /// more than `deadZone` sideways is a click, and changes nothing. A double click resets the side to its
  /// default width.
  struct ColumnDivider: View {
    let side: WindowColumns.Side
    /// As drawn now: the live width during a drag.
    let width: CGFloat
    let range: ClosedRange<CGFloat>
    /// The width the side draws at during a drag; nil between drags.
    @Binding var liveWidth: CGFloat?
    let commit: (CGFloat) -> Void
    let reset: () -> Void

    /// What one accessibility adjustment moves.
    static let step: CGFloat = 20
    /// How far sideways a click may move: a hand moves a point or two between press and release.
    static let deadZone: CGFloat = 2

    /// Non-nil while a drag is under way. Gesture state, so a drag the system cancels (onEnded never
    /// runs) still resets it, and the cursor and the live width with it.
    @GestureState private var dragging = false
    /// The width when the drag began, nil until it leaves the dead zone. `width` follows the drag, so it
    /// cannot be read back from it.
    @State private var origin: CGFloat?
    @State private var hovering = false
    /// Whether this divider has pushed the resize cursor (so every push has one pop).
    @State private var cursorPushed = false

    /// The cursor stays the resize cursor while the pointer is over the divider or a drag is under way,
    /// even if the pointer leaves the divider mid-drag (at either end of the range).
    private var wantsCursor: Bool { hovering || dragging }

    var body: some View {
      HitArea()
        .frame(width: LLA.Metrics.panelHandle)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
          // Global, so the divider moving under the pointer does not move the translation.
          DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($dragging) { _, dragging, _ in dragging = true }
            .onChanged { drag in
              guard let from = start(of: drag) else { return }
              origin = from
              liveWidth = dragged(from: from, by: drag.translation.width)
            }
            .onEnded { drag in
              // A click leaves the chosen width, which a squeezed side is drawn under, and what a double
              // click reset.
              if let from = start(of: drag) {
                let final = dragged(from: from, by: drag.translation.width)
                if final != from { commit(final) }
              }
              end()
            }
        )
        .simultaneousGesture(TapGesture(count: 2).onEnded(reset))
        // A cancelled drag ends here with nothing committed.
        .onChange(of: dragging) { _, now in if !now { end() } }
        .onHover { hovering = $0 }
        .onChange(of: wantsCursor) { _, wanted in setCursor(wanted) }
        .onDisappear {
          setCursor(false)
          end()
        }
        .accessibilityElement()
        .accessibilityLabel(side == .left ? "Sidebar width" : "Background panel width")
        .accessibilityValue("\(Int(width)) points")
        .accessibilityAdjustableAction { direction in
          let next: CGFloat
          switch direction {
          case .increment: next = clamped(width + Self.step)
          case .decrement: next = clamped(width - Self.step)
          @unknown default: return
          }
          if next != width { commit(next) }
        }
        .accessibilityIdentifier(side == .left ? "sidebar-resize" : "inspector-resize")
    }

    /// An AppKit view under the gesture, so a press over the top rows is the divider's and does not
    /// move the window, as a press on the hosting view there would.
    private struct HitArea: NSViewRepresentable {
      func makeNSView(context: Context) -> Handle { Handle() }
      func updateNSView(_ view: Handle, context: Context) {}
    }

    final class Handle: NSView {
      override var mouseDownCanMoveWindow: Bool { false }
    }

    /// The width `drag` began at, or nil while it has not left the dead zone. Once out it stays a drag, back
    /// at its start too.
    private func start(of drag: DragGesture.Value) -> CGFloat? {
      origin ?? (abs(drag.translation.width) > Self.deadZone ? width : nil)
    }

    /// The width a drag from `start` reaches: the right side grows as the pointer moves left.
    private func dragged(from start: CGFloat, by translation: CGFloat) -> CGFloat {
      clamped(start + (side == .left ? translation : -translation))
    }

    private func clamped(_ width: CGFloat) -> CGFloat {
      min(max(width, range.lowerBound), range.upperBound)
    }

    private func end() {
      origin = nil
      liveWidth = nil
    }

    private func setCursor(_ wanted: Bool) {
      guard wanted != cursorPushed else { return }
      cursorPushed = wanted
      if wanted { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
    }
  }
#endif
