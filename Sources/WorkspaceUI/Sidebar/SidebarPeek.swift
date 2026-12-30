import SwiftUI
import WorkspaceProtocol

#if os(macOS)
  import AppKit
#endif

/// One window's popover: which row's is open, and where that row is.
@MainActor @Observable final class SidebarPeek {
  var hover = PopoverHover()
  /// The rows' fills in the window's (global) space, by thread id, as the rows report them.
  var rowFrames: [String: CGRect] = [:]
  /// Where the open popover is, in the window's space.
  @ObservationIgnored var popover = CGRect.null
  /// Whether a press there, in the window's space, is the popover's.
  func covers(_ point: CGPoint) -> Bool { hover.shown != nil && popover.contains(point) }

  /// Whether the list holds its answers, which holds the popover's too.
  var listHeld = false
  /// Whether the window is key. A row is told of the pointer in any window, but a popover opens only
  /// in the key one, since losing key is what would close it.
  @ObservationIgnored private var isKey = true
  /// The thread this window told the model it shows, and the account it was shown in.
  @ObservationIgnored private var peeked: (threadId: String, generation: Int)?

  func rowHover(_ threadId: String, inside: Bool, selected: String?) {
    guard isKey || !inside else { return }
    hover.rowHover(threadId, inside: inside, selected: selected, now: .now)
  }

  func windowIsKey(_ key: Bool) {
    isKey = key
    if !key { hover.dismiss() }
  }

  /// A menu opened, a row's own among them: a popover neither opens nor stays behind it.
  func menuOpened() { hover.dismiss() }

  /// Tells the model which thread the popover shows now, nil for none: one `beginPeek` when it starts
  /// showing a thread and one `endPeek` when it stops. A sign-out in between already cleared the
  /// model's counts, so what was shown before it is not ended: that would end a newer peek of the
  /// same id.
  func show(_ threadId: String?, in model: WorkspaceModel) {
    guard threadId != peeked?.threadId || peeked?.generation != model.accountGeneration else { return }
    if let peeked, peeked.generation == model.accountGeneration { model.endPeek(peeked.threadId) }
    peeked = threadId.map { ($0, model.accountGeneration) }
    if let threadId { model.beginPeek(threadId) }
  }

  /// The popover's layer went: the window closed, or signing out replaced the workspace.
  func close(in model: WorkspaceModel) {
    show(nil, in: model)
    hover = PopoverHover()
    rowFrames = [:]
  }
}

/// Where a popover stands beside its row.
nonisolated enum PopoverPlacement {
  /// From the row's fill to the popover: the fill ends 8 pt inside the sidebar and the popover starts
  /// 10 pt outside it.
  static let gap: CGFloat = 18
  /// The popover's top above the row's.
  static let rise: CGFloat = 7
  /// Kept between the popover and the window's top and bottom.
  static let margin: CGFloat = 8

  /// The popover's top-left corner and the arrow's centre below its top, in the layer's space. The top
  /// does not depend on the height except where the bottom margin moves the popover up; the arrow is
  /// always at the row's centre.
  static func place(row: CGRect, height: CGFloat, bounds: CGRect) -> (origin: CGPoint, arrow: CGFloat) {
    let lowest = bounds.maxY - margin - height
    let top = max(min(row.minY - rise, lowest), bounds.minY + margin)
    return (CGPoint(x: row.maxX + gap, y: top), row.midY - top)
  }
}

#if os(macOS)
  /// Draws the window's one popover over its content. Applied once, in `WorkspaceRootView`. Only the
  /// popover takes the pointer; everything beside it reaches the window as before.
  struct SidebarPopoverLayer: View {
    let model: WorkspaceModel
    let peek: SidebarPeek
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState

    init(model: WorkspaceModel, peek: SidebarPeek) {
      self.model = model
      self.peek = peek
    }

    /// The thread shown and its row, once both are known.
    private var shown: (thread: ConversationThread, row: CGRect)? {
      guard let id = peek.hover.shown, let row = peek.rowFrames[id],
        let thread = model.threads.first(where: { $0.id == id })
      else { return nil }
      return (thread, row)
    }

    var body: some View {
      let shown = shown
      GeometryReader { proxy in
        if let shown {
          let origin = proxy.frame(in: .global).origin
          PopoverStand(row: shown.row.offsetBy(dx: -origin.x, dy: -origin.y)) {
            // Only the popover's place eases when it moves to another row. Its words are the new row's at
            // once, but for what the thread says, which fades in as on any change (`SidebarPopover`).
            SidebarPopover(model: model, thread: shown.thread, answersHeld: peek.listHeld) {
              peek.hover.dismiss()
            }
            .onGeometryChange(for: CGRect.self) {
              $0.frame(in: .global)
            } action: {
              peek.popover = $0
            }
            .onHover { peek.hover.popoverHover(inside: $0, now: .now) }
            .transaction(value: shown.thread.id) { $0.animation = nil }
            PopoverArrow()
          }
          .animation(PopoverChrome.move(reduceMotion: reduceMotion), value: shown.thread.id)
          .transition(.identity)
        }
      }
      // The whole window, title bar included, so the margins are the window's.
      .ignoresSafeArea()
      .onChange(of: shown?.thread.id, initial: true) { _, id in peek.show(id, in: model) }
      .onChange(of: activeState, initial: true) { _, state in peek.windowIsKey(state == .key) }
      .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
        peek.menuOpened()
      }
      .onDisappear { peek.close(in: model) }
      .task(id: peek.hover.deadline) {
        while let deadline = peek.hover.deadline {
          try? await Task.sleep(for: .seconds(max(deadline.timeIntervalSinceNow, 0)))
          if Task.isCancelled { return }
          peek.hover.tick(now: .now)
        }
      }
    }
  }

  /// Fills the layer and stands the popover, its first subview, beside `row`, and the arrow, its second,
  /// at the row's centre on the popover's leading edge. It eases the row's place rather than its own
  /// result, so while the popover moves its height still counts at once.
  private struct PopoverStand: Layout {
    var row: CGRect

    var animatableData: CGFloat {
      get { row.origin.y }
      set { row.origin.y = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(
      in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
      guard let popover = subviews.first, let arrow = subviews.last else { return }
      let height = popover.sizeThatFits(.unspecified).height
      let place = PopoverPlacement.place(
        row: row.offsetBy(dx: bounds.minX, dy: bounds.minY), height: height, bounds: bounds)
      popover.place(at: place.origin, anchor: .topLeading, proposal: .unspecified)
      arrow.place(
        at: CGPoint(x: place.origin.x, y: place.origin.y + place.arrow), anchor: .center,
        proposal: .unspecified)
    }
  }
#endif
