import SwiftUI
import WorkspaceProtocol

/// The Mac sidebar's list, drawn from `SidebarLayout`, which already decided the items, their order and
/// the gaps between sections: one stack keyed by each item's identity, so what enters or leaves eases
/// (`SidebarMotion`) and a thread that changes state leaves its old place and enters its new one. Under
/// Reduce Motion no change animates the layout, so no row slides: what leaves goes at once and what
/// enters fades in. `space` gives the space above each item, by the environment's `sidebarMetrics`. The
/// first drawing of a window, and the threads' first load, are not animated and fade nothing in; what
/// they drew still eases out when it leaves. A plain stack, not `List`: a List drew nothing in the
/// macOS 26 split-view sidebar (see `SidebarView`). The phone draws the same items in `PhoneThreadList`.
struct SidebarList: View {
  @Bindable var model: WorkspaceModel
  let layout: SidebarLayout
  /// What the sidebar draws above and below the list, which can move every card when it changes.
  let around: Around
  /// The collapsed projects' group ids: the window's own, stored on this device.
  @Binding var collapsed: Set<String>
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.sidebarMetrics) private var metrics
  /// Whether changes animate: off until the list has drawn the connected model's threads once.
  @State private var animates = false
  /// When the list, or what is around it, last changed, which holds the cards' answer buttons. Kept
  /// outside the view's state: it is noted while the list is drawn, in the same pass as the change it
  /// holds for.
  @State private var hold: AnswerHoldBox
  /// The change whose hold has run out: set only to draw the list again with its buttons live.
  @State private var holdEnded: Date?
  /// The width the cards' commands are wrapped for.
  @State private var chipWidth = ChipWidth()
  /// The window's popover; nil for a list drawn without one.
  @Environment(SidebarPeek.self) private var peek: SidebarPeek?

  /// `around` is what the caller draws around the list, nothing for a list on its own. `holdInterval` is
  /// how long a change holds the answer buttons; only a test gives another.
  init(
    model: WorkspaceModel, layout: SidebarLayout, collapsed: Binding<Set<String>>, around: Around = Around(),
    holdInterval: TimeInterval = AnswerHold.interval
  ) {
    self.model = model
    self.layout = layout
    self.around = around
    _collapsed = collapsed
    _hold = State(initialValue: AnswerHoldBox(interval: holdInterval))
  }

  /// The space above `item`, after `previous`, by `metrics`: `cardGap` between two cards, `rowGap`
  /// between two rows (or a row and a card), `headingSpace` above a heading, `emptySpace` above the empty
  /// line, nothing at the top, after a gap or under a heading.
  static func space(
    above item: SidebarLayout.Item, after previous: SidebarLayout.Item?, metrics: SidebarMetrics
  ) -> CGFloat {
    switch item {
    case .empty: return metrics.emptySpace
    case .gap: return 0
    case .heading: return previous == nil ? 0 : metrics.headingSpace
    case .card:
      switch previous {
      case .card?: return metrics.cardGap
      case .row?: return metrics.rowGap
      case .gap?, .heading?, .empty?, nil: return 0
      }
    case .row:
      switch previous {
      case .card?, .row?: return metrics.rowGap
      case .gap?, .heading?, .empty?, nil: return 0
      }
    }
  }

  /// What the list's animation watches: the items, what each card says, the words of each card's answer
  /// and each card's project line, so a card that grows or shrinks moves the items under it with
  /// the list's easing.
  struct Motion: Equatable {
    var identities: [String]
    var contents: [String: CardContent]
    var refusals: [String: String]
    /// The project a card names, by the card's identity: the line is drawn only under "By
    /// environment", so changing the arrangement moves a card's buttons and every item under it even
    /// when the same cards stay in the same order.
    var projects: [String: String] = [:]
  }

  /// The words of the views the sidebar draws around the list, nil for one that is not drawn. One above
  /// it appearing, changing its words or going moves the whole list; one in the footer below it moves a
  /// list scrolled to its end. On the phone, also the room the list has and its cards' titles. None of it
  /// animates the list, so this is watched by the answers' hold (`AnswerHold`) and not by the list's
  /// animation (`Motion`).
  struct Around: Equatable {
    var accountNotice: String?
    var listNotice: HostNoticeMessage?
    var error: String?
    /// The footer's, as `AccountNotices` draws them.
    var footer: [AccountNotices.Notice] = []
    /// Why the phone's "New thread" field, under its list, is off, which is a line over the field.
    var dock: String?
    /// Above the phone's list only: the line that says its link is still down, and the app's own banner.
    var connecting: String?
    var banner: String?
    /// The list's width, on the Mac the list's own inside the sidebar's gutters and beside a scroll bar that
    /// takes room (nil until it is known), and on the phone the text size too: they move and resize every
    /// button, and the width gives the cards' chips their columns.
    var room: ListRoom?
    /// Whether the Mac's sidebar is hidden: a list that has just come back into view is held too.
    var hidden = false
    /// The phone's cards' titles, by the card's identity: at accessibility text sizes a title takes up to
    /// three lines, so a rename moves the card's buttons.
    var titles: [String: String] = [:]
  }

  /// An item is drawn over the ones after it, so that a lit card's light goes behind the card above.
  static func order(_ index: Int) -> Double { Double(-index) }

  static func motion(
    _ items: [SidebarLayout.Item], contents: [String: CardContent], refusals: [String: String] = [:]
  ) -> Motion {
    var projects: [String: String] = [:]
    for item in items {
      if case .card(_, let project?) = item { projects[item.identity] = project }
    }
    return Motion(
      identities: items.map(\.identity), contents: contents, refusals: refusals, projects: projects)
  }

  /// The words under each card's buttons, by the card's identity, as the card draws them: a refused
  /// answer's, and on the phone a waiting one's.
  static func refusals(model: WorkspaceModel, contents: [String: CardContent]) -> [String: String] {
    contents.compactMapValues { content in
      content.requestId.flatMap { model.shownAnswerState(requestId: $0)?.label }
    }
  }

  /// Each card's content, by the card's identity, read once for the pass. The list can be drawn once
  /// more from a layout made before the model's threads moved on. A card in it whose thread no longer
  /// needs the owner, or was archived, is about to leave: it is given none, so it goes with the face it
  /// has (its brief is already dropped, and its content read now would be the fallback's words and Open).
  /// `columns` is what the cards' chips have room for.
  static func contents(
    model: WorkspaceModel, items: [SidebarLayout.Item], columns: Int = CardContent.chipColumns
  ) -> [String: CardContent] {
    var contents: [String: CardContent] = [:]
    var listed: [String: ConversationThread]?
    for item in items {
      guard case .card(let thread, _) = item else { continue }
      let threads =
        listed ?? Dictionary(model.threads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      listed = threads
      guard let now = threads[thread.id], !now.archived,
        SidebarLayout.needsOwner(now, heldCard: model.heldCardThreadId)
      else { continue }
      contents[item.identity] = model.cardContent(for: now, columns: columns)
    }
    return contents
  }

  /// The columns this pass wraps the cards' commands at, by the room the list has. Asked before the pass is
  /// noted for the hold: a list that widens has its longer lines once the hold for its width is over.
  private var columns: Int {
    guard let room = around.room else { return CardContent.chipColumns }
    return metrics.chipColumns(
      rowWidth: chipWidth.note(room.width, held: hold.holds), scale: room.scale)
  }

  var body: some View {
    let items = layout.items
    let contents = Self.contents(model: model, items: items, columns: columns).mapValues(\.keptToItsLines)
    let motion = Self.motion(
      items, contents: contents, refusals: Self.refusals(model: model, contents: contents))
    let held = answersHeld(for: motion)
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(items.enumerated()), id: \.element.identity) { index, item in
        self.item(item, content: contents[item.identity], held: held)
          .padding(
            .top, Self.space(above: item, after: index > 0 ? items[index - 1] : nil, metrics: metrics)
          )
          // Always the real transition: an item keeps the transition it appeared with, so one given none
          // while the list did not animate yet (every row of the first load) vanished at once the first
          // time it left, beside neighbours that faded.
          .transition(SidebarMotion.transition(reduceMotion: reduceMotion))
          .zIndex(Self.order(index))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    // A width the owner drags is followed at once, never eased after.
    .animation(nil, value: around.room)
    .animation(animates ? SidebarMotion.animation(reduceMotion: reduceMotion) : nil, value: motion)
    // Until the list animates, nothing in it does: the fades carry their own animation, and this keeps
    // the threads' first load from fading in.
    .transaction { if !animates { $0.disablesAnimations = true } }
    .startsAnimating($animates, linkReady: model.link == .ready)
    .redraws(atEndOf: hold, ended: $holdEnded)
    .onChange(of: held, initial: true) { _, held in peek?.listHeld = held }
    // A popover closes once its row is gone or a card, or its thread is selected or no longer needs the
    // owner.
    .onChange(
      of: PopoverRows(items, selected: model.selectedThreadId, heldCard: model.heldCardThreadId),
      initial: true
    ) { _, rows in
      peek?.hover.rowsChanged(rows.threadIds, selected: rows.selected, needingOwner: rows.needingOwner)
    }
    .onDisappear { peek?.hover.rowsChanged([], selected: nil, needingOwner: []) }
  }

  /// The rows that can have a popover, never a card, which of them need the owner, and the selection.
  private struct PopoverRows: Equatable {
    var threadIds: Set<String> = []
    var needingOwner: Set<String> = []
    var selected: String?

    init(_ items: [SidebarLayout.Item], selected: String?, heldCard: String?) {
      for case .row(let thread, _) in items {
        threadIds.insert(thread.id)
        if SidebarLayout.needsOwner(thread, heldCard: heldCard) { needingOwner.insert(thread.id) }
      }
      self.selected = selected
    }
  }

  /// Notes what this pass draws and says whether the cards' answer buttons are held: decided in the
  /// pass that draws a change, so a changed card is never drawn with live answers.
  private func answersHeld(for motion: Motion) -> Bool {
    // Read so that the hold running out draws the list again.
    _ = holdEnded
    hold.note(.list(motion, around: around))
    return hold.holds
  }

  @ViewBuilder private func item(_ item: SidebarLayout.Item, content: CardContent?, held: Bool) -> some View {
    switch item {
    case .card(let thread, let project):
      SidebarCard(model: model, thread: thread, project: project, content: content, answersHeld: held)
    case .row(let thread, _):
      SidebarRow(
        model: model, thread: thread, answersHeld: held,
        onHover: { peek?.rowHover(thread.id, inside: $0, selected: model.selectedThreadId) },
        onDetails: { peek?.hover.toggle(thread.id, selected: model.selectedThreadId) },
        onClick: { peek?.hover.dismiss() }, onFrame: { peek?.rowFrames[thread.id] = $0 })
    case .gap(_, let height):
      Color.clear.frame(height: height).accessibilityHidden(true)
    case .heading(let group, let isCollapsed, let rollup):
      heading(group, isCollapsed: isCollapsed, rollup: rollup)
    case .empty(let text):
      SidebarEmptyLine(text: text)
    }
  }

  /// A project's heading; clicking it collapses or opens the project. Its context menu opens the
  /// environment's composer or form (D-212).
  private func heading(
    _ group: ListLayout.Group, isCollapsed: Bool, rollup: SidebarLayout.Rollup?
  )
    -> some View
  {
    EnvironmentHeading(model: model, group: group, isCollapsed: isCollapsed, rollup: rollup) {
      if isCollapsed { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
    }
    .contextMenu {
      if let id = group.environmentId {
        Button("New Thread Here", systemImage: Glyph.newThread.symbol) {
          Task { await model.openNewThread(in: group) }
        }
        .disabled(model.newThreadEntryReason != nil)
        Button("Edit Environment\u{2026}", systemImage: Glyph.editEnvironment.symbol) {
          model.openEnvironmentForm(id: id)
        }
      }
    }
  }
}

extension CardContent {
  /// The same card with the fewest columns that give its chip the lines it has, none for a chip that is cut
  /// or absent: two widths that draw a card alike give equal contents, so dragging the sidebar's divider
  /// neither replaces the card's face nor starts the hold again for columns it does not use.
  var keptToItsLines: CardContent {
    var kept = self
    kept.columns = chipLines?.map(\.count).max() ?? 0
    return kept
  }
}

/// What the list says when it has nothing to show.
struct SidebarEmptyLine: View {
  let text: String
  @Environment(\.sidebarMetrics) private var metrics

  var body: some View {
    Text(text)
      .font(LLAFont.sans(metrics.emptySize))
      .foregroundStyle(LLA.Color.subtle)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
  }
}

/// Holds every card's answer buttons (Allow once, Deny, a choice) for `interval` after anything the
/// list draws changes: which items it has, their order, what a card says, a card's refusal or a card's
/// project line, all that `SidebarList.Motion` watches; or after a view above the list or a notice in
/// the sidebar's footer appears, changes its words or goes (`SidebarList.Around`). So a press can land
/// only on a request that has been on the card, in its place, for that long: not on the request that
/// took an answered one's place, not on a choice that replaced the fallback's Open, and not on the card
/// that slid under the pointer when the one above it left or a notice around the list came or went.
/// Open, Review and Answer only open the thread and are never held.
struct AnswerHold {
  /// How long a change holds the answer buttons.
  static let interval: TimeInterval = 1

  /// What a hold watches.
  enum Watched: Equatable {
    /// The list, and what is drawn around it.
    case list(SidebarList.Motion, around: SidebarList.Around)
    /// A popover, or a row that offers the popover's actions: whose it is and everything in it that can
    /// move its buttons, which is its title (one line or two), what it asks, its footer, what it offers
    /// and the words of its refused answer. The status line is one line of fixed height and is not here.
    case popover(
      threadId: String, title: String, body: PopoverContent.Body, footer: String?,
      actions: PopoverContent.Actions, refusal: String?)
    /// The cards docked over a thread's composer, and what can move them far: each one's answer on its
    /// way or refused, the continuity banner and the error over the field.
    case docked(
      _ requests: [RuntimeRequest], answers: [String?], continuity: ThreadContinuity, error: String?)
    /// The Mac thread's card, and what stands between it and the field.
    case threadCard(WorkCard.Motion, answers: [String?], error: String?)

    /// What a popover's content gives the hold.
    static func popover(threadId: String, content: PopoverContent, refusal: String?) -> Watched {
      .popover(
        threadId: threadId, title: content.title, body: content.body, footer: content.footer,
        actions: content.actions, refusal: refusal)
    }
  }

  var interval: TimeInterval = AnswerHold.interval
  /// What was drawn last, and when that first differed from what was drawn before.
  private(set) var watched: Watched?
  private(set) var changedAt: Date?

  /// Notes what the list draws now, and what is around it. A difference from what was drawn before
  /// starts the interval again; drawing the same again does not.
  mutating func note(
    _ list: SidebarList.Motion, around: SidebarList.Around = SidebarList.Around(), now: Date
  ) {
    note(.list(list, around: around), now: now)
  }

  mutating func note(_ drawn: Watched, now: Date) {
    guard drawn != watched else { return }
    watched = drawn
    changedAt = now
  }

  /// When the hold ends, once the list has drawn anything.
  var until: Date? { changedAt?.addingTimeInterval(interval) }

  func holds(now: Date) -> Bool { until.map { now < $0 } ?? false }
}

/// A view's hold, kept outside its state: it is noted while the view is drawn, in the same pass as the
/// change it holds for, so a change is never drawn with live answers.
final class AnswerHoldBox {
  private(set) var value: AnswerHold
  /// The growths still owed and the rows still moving, which hold the answers past the interval, however late
  /// they start or end. Only the phone has any (`EasedHeight`, `PhoneListMotion`).
  let growths = OwedGrowths()
  /// Whether a thread covers this window's list, for an answer pressed in a menu that opened before it did:
  /// that menu's closures keep the presence they were made with. Only `SidebarView.updatePresence` sets it.
  var covered = false

  init(interval: TimeInterval) { value = AnswerHold(interval: interval) }

  func note(_ drawn: AnswerHold.Watched) { value.note(drawn, now: .now) }

  /// The interval is asked first: while it holds, a growth that begins or ends draws nothing again.
  var holds: Bool { value.holds(now: .now) || growths.areOwed }

  /// Whether an answer pressed now, in a row's menu, is one the list lets nothing be sent for.
  var refuses: Bool { holds || covered }
}

/// The cards that have yet to come to the height of what they say, and the phone's rows while they have yet to
/// come to their places. Whoever adds one takes it away again when it has come there or never will. No clock
/// ends a card's; the rows' is given up two seconds after they should have been still (`ListRows`), so the
/// answers come back whatever they do.
@Observable final class OwedGrowths {
  @ObservationIgnored private var cards: Set<ObjectIdentifier> = []
  /// Whether the `List` moves its rows, or is about to.
  @ObservationIgnored var rowsMove = false { didSet { note() } }
  /// Observed, so the list is drawn again with live answers once the last one has ended.
  private(set) var areOwed = false
  /// How many growths any list has ever owed, for the layout harness: a height that is taken at once owes none,
  /// which the frames of a slow app do not show.
  static private(set) var total = 0

  func add(_ card: ObjectIdentifier) {
    if cards.insert(card).inserted { Self.total += 1 }
    note()
  }

  func remove(_ card: ObjectIdentifier) {
    cards.remove(card)
    note()
  }

  private func note() {
    let owed = rowsMove || !cards.isEmpty
    if owed != areOwed { areOwed = owed }
  }
}

extension View {
  /// Sets `ended` when the hold runs out, so the view that reads it is drawn again and its answer
  /// buttons come back.
  func redraws(atEndOf hold: AnswerHoldBox, ended: Binding<Date?>) -> some View {
    task(id: hold.value.changedAt) {
      while let until = hold.value.until, Date.now < until {
        try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow))
        if Task.isCancelled { return }
      }
      ended.wrappedValue = hold.value.changedAt
    }
  }
}
