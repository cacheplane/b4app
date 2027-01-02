import CodeHighlight
import SwiftUI
import WorkspaceProtocol

/// Which turns' lines and which step rows are open, by group key and by item id. Owned by the transcript
/// as `@State`, so it is forgotten with the view and never stored.
@Observable final class TranscriptFolds {
  var open: Set<String>
  /// The rows the reader had when they stopped following; nil while the transcript follows the thread.
  private(set) var place: DenseTranscript.Place?

  /// From a toggle or a scroll back until the reader returns to the end of the thread, sends a message, or another
  /// thread is shown: the transcript neither pins its bottom edge nor follows the stream, and the rows they had stay
  /// drawn, so the opened line stays put.
  var holds: Bool { place != nil }

  /// How many of the thread's latest rows are drawn while it is followed; "Show earlier" adds a page, and a hold
  /// leaves the count at what it drew.
  private(set) var shown: Int
  private let initialRows: Int

  /// The row that stood first when "Show earlier" was pressed: it is kept at the top of the view as
  /// the earlier rows are drawn above it.
  private(set) var kept: String?

  init(open: Set<String> = [], initialRows: Int = DenseTranscript.page) {
    self.open = open
    self.initialRows = initialRows
    shown = initialRows
  }

  /// The rows last drawn, as a place, and how many were left out below them.
  private struct Drawn {
    var place: DenseTranscript.Place
    var later: Int

    /// Nil for a window with no rows.
    init?(_ window: DenseTranscript.Window) {
      guard let first = window.entries.first?.id else { return nil }
      place = .init(first: first, rows: Set(window.entries.map(\.id)))
      later = window.later
    }
  }

  /// Written as the rows are drawn and read from a press or a scroll, so nothing drawn depends on it.
  @ObservationIgnored private var drawn: Drawn?

  /// The rows to draw of the thread's `entries`: a reader's own while they hold the view and any is left, else the
  /// latest. Asked as the rows are drawn.
  func draw(_ entries: [DenseTranscript.Entry]) -> DenseTranscript.Window {
    let extent: DenseTranscript.Extent
    if let place, entries.contains(where: { place.rows.contains($0.id) }) {
      extent = .held(place)
    } else {
      extent = .latest(shown)
    }
    let window = DenseTranscript.window(entries, extent)
    drawn = Drawn(window)
    return window
  }

  /// Whether a row was among those last drawn.
  func draws(_ row: String) -> Bool { drawn?.place.rows.contains(row) ?? false }

  /// The reader has the rows of `drawn` from here on. Nothing when none were drawn.
  private func take(_ drawn: Drawn?) {
    if let drawn, place != drawn.place { place = drawn.place }
  }

  /// The reader asked for earlier rows: a page more, and the view is theirs until they return to the end.
  func showEarlier(keeping first: String?) {
    hold()
    place?.earlier += DenseTranscript.page
    if kept != first { kept = first }
    shown += DenseTranscript.page
  }

  /// An older page of the thread's history came in above the rows drawn. A reader who went back to it
  /// keeps their place, as with "Show earlier"; one still at the end, with a short transcript, stays there.
  func showOlderPage(keeping first: String?) {
    guard !holds else { return showEarlier(keeping: first) }
    if kept != nil { kept = nil }
    shown += DenseTranscript.page
  }

  /// Opens what `reveal` names and grows `shown` by whole pages until its row is inside the window, then
  /// holds the view so the stream does not take it away. `entries` are the thread's entries drawn with
  /// `reveal.groups` open. Nothing when its row is not one of them.
  func reveal(_ reveal: DenseTranscript.Reveal, in entries: [DenseTranscript.Entry]) {
    guard entries.contains(where: { $0.id == reveal.rowId }) else { return }
    if !reveal.groups.isSubset(of: open) { open.formUnion(reveal.groups) }
    // Here, so the change is not taken for a fold as the rows are drawn and is not animated: the row to go to has
    // to be where it stays.
    unfolded.subtract(reveal.groups)
    while shown < entries.count,
      !DenseTranscript.window(entries, shown: shown).entries.contains(where: { $0.id == reveal.rowId })
    {
      shown += DenseTranscript.page
    }
    if kept != nil { kept = nil }
    take(Drawn(DenseTranscript.window(entries, .latest(shown))))
  }

  /// Opens or closes a line or a row, and holds the view. The rows drawn are taken again when they no longer begin
  /// where the hold did: the line may be one that came in above since, and opening it moves no row above it.
  func toggle(_ group: String) {
    if open.contains(group) { open.remove(group) } else { open.insert(group) }
    if place?.first != drawn?.place.first { take(drawn) }
  }

  /// The reader scrolled back from the end: the same hold as opening a turn, so neither the stream nor
  /// a turn's end moves what they are reading, and no row arriving below takes one away above. A hold whose rows are
  /// all gone begins again from the ones drawn.
  func hold() {
    guard let drawn, place?.rows.isDisjoint(with: drawn.place.rows) ?? true else { return }
    take(drawn)
  }

  /// The bottom pin and the following come back. What the hold drew stays drawn, at most `heldLimit` rows of it
  /// unless more were asked for, so a line opened during it does not go as it ends.
  func release() {
    guard holds else { return }
    let count = min(drawn?.place.rows.count ?? 0, DenseTranscript.heldLimit)
    if shown < count { shown = count }
    if kept != nil { kept = nil }
    place = nil
  }

  /// The turns whose messages were last drawn unfolded.
  @ObservationIgnored private var unfolded: Set<String> = []

  /// The turns whose messages stay unfolded: the card's, and while the reader is elsewhere every one the card has let
  /// go of meanwhile, so nothing they are reading moves. Asked as the rows are drawn.
  func unfolded(card turn: String?) -> Set<String> {
    let last = unfolded
    if !holds { unfolded = [] }
    if let turn { unfolded.insert(turn) }
    if last != unfolded { isFolding = unfolded.isEmpty }
    keeps = unfolded.contains { $0 != turn }
    return unfolded
  }

  /// A turn that the card has let go of is still unfolded for the reader.
  @ObservationIgnored private(set) var keeps = false

  /// The end is in view. Usually the reader has come back to it; but a card that closes brings it up to one who was
  /// only a little way back, and what they read stays until they go on to the end themselves. While a hold leaves rows
  /// out below, this is only the end of what is drawn: the hold goes on from there, and the next ones come in below.
  func reachedEnd(from old: TranscriptEnd, to new: TranscriptEnd) {
    guard !keeps || new.top > old.top + 0.5 else { return }
    if holds, let drawn, drawn.later > 0 { take(drawn) } else { release() }
  }

  /// The last change of `unfolded` let a turn's messages fold, and not because one of its steps was asked for.
  @ObservationIgnored private(set) var isFolding = false

  /// Another thread is shown. Not `release()`, which would keep the last one's count. `drawn` stays: the next
  /// thread's rows may have been drawn already, and nothing need draw them again.
  func reset() {
    if !open.isEmpty { open = [] }
    if shown != initialRows { shown = initialRows }
    if kept != nil { kept = nil }
    if place != nil { place = nil }
  }
}

/// The content's height, where the viewport's top edge stands in it, and whether its end is in view
/// (within 8 pt of the viewport's). The height is part of it so a toggle that leaves the content
/// fitting the viewport still reports in.
struct TranscriptEnd: Equatable {
  var height: CGFloat
  var top: CGFloat
  var reached: Bool
  /// The end marker is out of view: more than the transcript's bottom padding lies below the viewport.
  /// Following the stream rests the view with that padding below it, so nearer than this is the end.
  var away: Bool

  init(height: CGFloat, top: CGFloat, reached: Bool, away: Bool) {
    self.height = height
    self.top = top
    self.reached = reached
    self.away = away
  }

  init(_ geometry: ScrollGeometry) {
    height = geometry.contentSize.height
    top = geometry.visibleRect.minY
    #if os(macOS)
      // The card and the field are inset in the view, and what is behind them is not in view.
      let below = geometry.contentSize.height - (geometry.visibleRect.maxY - geometry.contentInsets.bottom)
    #else
      let below = geometry.contentSize.height - geometry.visibleRect.maxY
    #endif
    reached = below <= 8
    away = below > LLA.Metrics.margin + 8
  }

  /// What a change of geometry says about the reader. The end in view: following. The viewport's top
  /// edge moved up over content of the same height, the end marker out of view: the reader went back (a
  /// wheel, a drag, Page Up, the scroller). Content growing under a still viewport, the view being
  /// taken down to the end, and a layout pass that resizes the content and moves the view with it are
  /// none of these: the top edge stays or moves down, or the height changed in the same step.
  enum Intent: Equatable { case following, reading, unchanged }

  static func intent(from old: TranscriptEnd, to new: TranscriptEnd) -> Intent {
    if new.reached { return .following }
    return new.away && new.top < old.top - 0.5 && abs(new.height - old.height) <= 0.5
      ? .reading : .unchanged
  }
}

/// The older pages of a thread whose history is on its Mac.
struct OlderHistory {
  /// A page is on its way.
  var isLoading: Bool
  /// Asks for the next page; whether it came.
  var load: () async -> Bool
}

/// Cached items plus live streaming text. Agent output is rendered as text, never executed.
struct TranscriptView: View {
  let detail: ThreadDetail
  /// The thread's streaming messages. The body never reads their per-token state: only the rows and
  /// the zero-size follower inside the scroll content do.
  let streams: MessageStreamStore
  /// The phone's message still on its way to the Mac, shown after the items with its state, until its
  /// turn's own message arrives (M8c). Always nil on the Mac.
  var pending: PendingSend? = nil
  var pendingStatus: String? = nil
  /// How many messages the reader has sent in this thread from this app (`WorkspaceModel.ownSends`).
  var sent = 0
  /// A background task's "Show in Transcript": the step to scroll to, once, per `serial`.
  var reveal: TranscriptReveal? = nil
  /// What became of a `reveal` this view took: told once for each.
  let revealed: (TranscriptReveal, RevealOutcome) -> Void
  /// The pages of history still on the Mac, read as the reader reaches the top.
  var older: OlderHistory? = nil
  /// The Mac was asked for the history, and there is none (`WorkspaceModel.historyIsEmpty`).
  var historyIsEmpty = false
  /// The Mac's thread, whose card holds the work; nil draws a line over each reply.
  let card: CardTranscript?
  let previewLimit: Int?
  /// Each compact page owns its settled Markdown cache. A role change
  /// transfers pacing, without invalidating every settled message row.
  let settledStreams: MessageStreamStore?
  @State private var folds: TranscriptFolds
  /// The viewport just got shorter under a reader at the end, and the view is on its way back there.
  @State private var repinning = false
  /// The jump that has not come to its row yet.
  @State private var jump: (request: TranscriptReveal, task: Task<Void, Never>)?
  /// The last request taken, which this view does not take again. A view made again has none: there the model
  /// gives no request that was answered (`WorkspaceModel.unansweredReveal`).
  @State private var taken: TranscriptReveal?
  @Environment(\.threadOrders) private var orders

  init(
    detail: ThreadDetail, streams: MessageStreamStore, pending: PendingSend? = nil,
    pendingStatus: String? = nil, sent: Int = 0, reveal: TranscriptReveal? = nil,
    revealed: @escaping (TranscriptReveal, RevealOutcome) -> Void = { _, _ in }, older: OlderHistory? = nil,
    historyIsEmpty: Bool = false, folds: TranscriptFolds = TranscriptFolds(), previewLimit: Int? = nil,
    settledStreams: MessageStreamStore? = nil, card: CardTranscript? = nil
  ) {
    self.card = card
    self.settledStreams = settledStreams
    self.previewLimit = previewLimit
    self.reveal = reveal
    self.revealed = revealed
    self.older = older
    self.historyIsEmpty = historyIsEmpty
    self.detail = detail
    self.streams = streams
    self.pending = pending
    self.pendingStatus = pendingStatus
    self.sent = sent
    _folds = State(initialValue: folds)
  }

  private var rowStreams: MessageStreamStore {
    guard let settledStreams, !streams.hasReplies else { return streams }
    return settledStreams
  }

  private struct Progress: Equatable {
    let store: ObjectIdentifier
    let items: Int
    let ended: Int
    let lastItem: String?
  }

  private var progress: Progress {
    Progress(
      store: ObjectIdentifier(streams), items: detail.items.count,
      ended: detail.turns.lazy.filter { $0.status == .terminal }.count, lastItem: detail.items.last?.id)
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        TranscriptContent(
          detail: detail, streams: rowStreams, pending: pending, pendingStatus: pendingStatus,
          folds: folds, previewLimit: previewLimit, older: older, historyIsEmpty: historyIsEmpty,
          card: card,
          lineOpened: { run, place in show(run, at: place, proxy: proxy) }
        )
        .background {
          // A mounted page can trade its preview store for the live one.
          // Transfer pacing ownership without replacing the scroll view.
          StreamFollower(streams: streams) { follow(proxy) }
            .id(ObjectIdentifier(streams))
        }
        .environment(\.holdTranscript) { [folds] in folds.hold() }
      }
      .accessibilityIdentifier("transcript")
      #if os(iOS)
        // Dragging the transcript down puts the keyboard away, as in Messages.
        .scrollDismissesKeyboard(.interactively)
      #endif
      // A thread opens at its latest message. When the content shrinks (a Stop drops a reply's live
      // text, a reload draws fewer rows), keep the bottom edge in place; scrolling to "bottom" in
      // the same update reads the old layout and leaves the view past the new end.
      // While an opened turn holds the view, its top edge is kept instead, so the line the reader
      // pressed stays where it was as its steps are drawn under it and the stream goes on below.
      .defaultScrollAnchor(.bottom, for: .initialOffset)
      .defaultScrollAnchor(folds.holds ? .top : .bottom, for: .sizeChanges)
      .onScrollGeometryChange(for: TranscriptEnd.self, of: TranscriptEnd.init) { old, end in
        switch TranscriptEnd.intent(from: old, to: end) {
        case .following: folds.reachedEnd(from: old, to: end)
        // The layout pass that shortens the viewport moves the view up and down again; that is not
        // the reader.
        case .reading: if !repinning { folds.hold() }
        case .unchanged: break
        }
      }
      // What is docked under the transcript grew (a request card, an error, a taller draft) and took
      // the height from the viewport's bottom edge: a reader at the end still sees the end. The size
      // anchor above covers the content's size, not the viewport's.
      .onScrollGeometryChange(for: CGFloat.self, of: { $0.containerSize.height }) { old, new in
        guard new < old - 0.5, !folds.holds else { return }
        repinning = true
        Task { @MainActor in
          repinning = false
          follow(proxy)
        }
      }
      // While the view is held, the latest content is out of sight below: one press goes back to it
      // and follows the stream again.
      .overlay(alignment: .bottom) {
        if folds.holds {
          Button("Jump to latest") {
            endJump()
            returnToEnd(proxy)
          }
          .buttonStyle(.llaSecondary)
          // The pill's fill is close to the page's: a rule keeps its edge visible over the transcript.
          .overlay(Capsule().stroke(LLA.Color.rule, lineWidth: 1))
          .llaPopoverShadow()
          .padding(.bottom, LLA.Space.m)
          .accessibilityIdentifier("jump-to-latest")
          .accessibilityHint("Scrolls to the end of the thread and follows new output")
        }
      }
      // Earlier rows were drawn above: the row that stood first stays at the top of the view.
      .onChange(of: folds.shown) { _, _ in
        if let kept = folds.kept { proxy.scrollTo(kept, anchor: .top) }
      }
      // Replacing a bounded preview with its full history adds earlier
      // rows. A matching tail is already pinned by the size-change anchor.
      .onChange(of: progress) { old, new in
        if old.store != new.store {
          // An iPhone tab that is left keeps its thread and trades its streams: a jump still waiting there ends.
          endJump()
          let held = folds.holds
          folds.reset()
          if held || old.lastItem != new.lastItem { follow(proxy) }
        } else {
          follow(proxy)
        }
      }
      // The reader sent something: back to the end. Nothing else that adds a turn does this: a turn
      // started from another device, or by the CLI, leaves a reader who scrolled back where they are,
      // with "Jump to latest" to go to it (D-254).
      .onChange(of: sent) { old, new in
        guard new > old else { return }
        endJump()
        returnToEnd(proxy)
      }
      // A background task's "Show in Transcript": open what holds its step, draw it, scroll to it.
      .onChange(of: reveal) { _, request in
        guard let request, request != taken, request.threadId == detail.thread.id else { return }
        reveal(request, proxy: proxy)
      }
      // The same view shows the next thread. If a turn held this one, a `follow` that ran first in this
      // update saw the hold and did nothing, so the next thread is taken to its end here.
      .onChange(of: detail.thread.id) { _, _ in
        endJump()
        let held = folds.holds
        folds.reset()
        if held { proxy.scrollTo("bottom", anchor: .bottom) }
      }
    }
  }

  /// How many times a jump waits for its row to be drawn, 16 ms each. Ten is a choice, not a measurement.
  private static let jumpTurns = 10

  private func reveal(_ request: TranscriptReveal, proxy: ScrollViewProxy) {
    endJump()
    taken = request
    let target: DenseTranscript.Reveal
    switch DenseTranscript.reveal(
      itemId: request.itemId, items: detail.items, turns: detail.turns, form: card.form, holds: card?.holds,
      orders: orders)
    {
    case .row(let reveal): target = reveal
    case .card: return revealed(request, .inCard)
    case .missing: return revealed(request, .missing)
    }
    let entries = DenseTranscript.entries(
      items: detail.items, turns: detail.turns, open: folds.open.union(target.groups), form: card.form,
      holds: card?.holds, orders: orders)
    folds.reveal(target, in: entries)
    // The row exists once the opened rows have been laid out. It waits by sleeping: a row of yields can come
    // round again before the run loop lays anything out.
    let task = Task { @MainActor in
      await Task.yield()
      var turns = 0
      while !Task.isCancelled, !folds.draws(target.rowId), turns < Self.jumpTurns {
        try? await Task.sleep(for: .milliseconds(16))
        turns += 1
      }
      // `endJump` has said what became of it.
      guard !Task.isCancelled else { return }
      // Over before it is told, so a send after this has no jump to end.
      jump = nil
      guard folds.draws(target.rowId) else { return revealed(request, .notDrawn) }
      proxy.scrollTo(target.rowId, anchor: .center)
      revealed(request, .shown)
    }
    jump = (request, task)
  }

  /// The reader goes elsewhere: a jump still on its way ends here, and is told at once, so outcomes keep the
  /// order of their requests.
  private func endJump() {
    guard let (request, task) = jump else { return }
    task.cancel()
    jump = nil
    revealed(request, .superseded)
  }

  /// A line was opened, and its run stands at `place` with what it shows: the view moves just enough to show
  /// that, and no further than the line at its top.
  private func show(_ run: String, at place: TranscriptContent.OpenedLine, proxy: ScrollViewProxy) {
    guard place.end > place.room else { return }
    proxy.scrollTo(TranscriptContent.runId(run), anchor: place.height > place.room ? .top : .bottom)
  }

  /// The reader goes back to the end: the hold is let go at once, and the scroll waits for the next turn of
  /// the main actor. A release can change which rows are drawn, and a scroll in the same update reads the
  /// layout from before it and stops short of the new end.
  private func returnToEnd(_ proxy: ScrollViewProxy) {
    folds.release()
    proxy.scrollTo("bottom", anchor: .bottom)
    Task { @MainActor in proxy.scrollTo("bottom", anchor: .bottom) }
  }

  /// Keeps the end in view as the thread grows, unless an opened turn or a reader who scrolled back
  /// holds the view.
  private func follow(_ proxy: ScrollViewProxy) {
    guard !folds.holds else { return }
    proxy.scrollTo("bottom", anchor: .bottom)
  }
}

/// Follows a growing reply: a zero-size leaf that alone reads the streams' revision, so a reveal
/// re-evaluates it and not the transcript around it. It is also the transcript's `StreamViewer`: a reply
/// is revealed at a reading pace while its window can be seen and Reduce Motion is off, and otherwise
/// shown as it arrives.
private struct StreamFollower: View {
  let streams: MessageStreamStore
  let follow: () -> Void
  /// This transcript's own among the store's viewers.
  @State private var id = UUID()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  #if os(macOS)
    /// Seen until its window says otherwise.
    @State private var visible = true
    /// The window's word goes to the store at once, and not only by `onChange`: SwiftUI may put off the
    /// update of a window nobody sees, and the reveal's timer would run until it came.
    private var windowVisible: Binding<Bool> {
      Binding(
        get: { visible },
        set: { seen in
          visible = seen
          streams.transcriptChanged(id, to: StreamViewer(isSeen: seen, reduceMotion: reduceMotion))
        })
    }
  #else
    @Environment(\.scenePhase) private var scenePhase
  #endif

  init(streams: MessageStreamStore, follow: @escaping () -> Void) {
    self.streams = streams
    self.follow = follow
  }

  private var viewer: StreamViewer {
    #if os(macOS)
      StreamViewer(isSeen: visible, reduceMotion: reduceMotion)
    #else
      StreamViewer(isSeen: StreamViewer.isSeen(in: scenePhase), reduceMotion: reduceMotion)
    #endif
  }

  var body: some View {
    Color.clear.frame(width: 0, height: 0)
      .accessibilityHidden(true)
      .onChange(of: streams.revision) { _, _ in follow() }
      .onAppear { streams.transcriptAppeared(id, as: viewer) }
      .onChange(of: viewer) { _, now in streams.transcriptChanged(id, to: now) }
      .onDisappear { streams.transcriptDisappeared(id) }
      #if os(macOS)
        .background {
          WindowVisibility(visible: windowVisible).frame(width: 0, height: 0).accessibilityHidden(true)
        }
      #endif
  }
}

extension View {
  /// On the transcript's edges: the page's margin in from each side, and no wider than its column, which is
  /// centred where there is more room.
  func transcriptColumn() -> some View {
    padding(.horizontal, LLA.Metrics.margin)
      .frame(maxWidth: LLA.Metrics.column, alignment: .leading)
      .frame(maxWidth: .infinity)
  }
}

/// The transcript's rows, without the scroll view around them (so a test can measure them).
struct TranscriptContent: View {
  let detail: ThreadDetail
  let streams: MessageStreamStore
  var pending: PendingSend? = nil
  var pendingStatus: String? = nil
  let folds: TranscriptFolds
  var previewLimit: Int? = nil
  var older: OlderHistory? = nil
  var historyIsEmpty = false
  var card: CardTranscript? = nil
  /// A line in the card's form was opened: its run's id, and where it is in the view with what it shows.
  var lineOpened: (String, OpenedLine) -> Void = { _, _ in }
  /// The line pressed open, until its rows have been laid out.
  @State private var opening: String?
  /// The Mac's card asks it too.
  @Environment(\.threadOrders) private var orders
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var closing = ClosingRows<Run>()
  @State private var closed: Date?

  /// How tall an opened line is with what it shows, where that ends in the view, and how tall the view is.
  nonisolated struct OpenedLine: Equatable {
    var height: CGFloat
    var end: CGFloat
    var room: CGFloat
  }

  /// What a scroll to a run in the card's form goes to.
  static func runId(_ run: String) -> String { "run-\(run)" }

  var body: some View {
    // Not a lazy stack. A lazy stack sizes rows it has not laid out by estimate, and with the bottom
    // edge pinned it kept that estimate: a thread whose first reply was several windows tall opened
    // partway up it with the later messages never laid out, and a short thread could stop following
    // its stream. Every drawn row is laid out, and `DenseTranscript.window` bounds how many there are.
    let _ = closed
    let unfolded = card.map { folds.unfolded(card: $0.turn) } ?? []
    VStack(alignment: .leading, spacing: Self.spacing(card)) { rows(unfolded) }
      // An ended turn's messages fold, and its line opens, with the card as it closes.
      .animation(folds.isFolding ? CardMotion.moving(reduceMotion) : nil, value: unfolded)
      .redraws(asTheyGo: closing, ended: $closed)
      .recordsTranscriptWidth()
      .padding(.top, LLA.Metrics.margin)
      .padding(.bottom, card == nil ? LLA.Metrics.margin : 0)
      .transcriptColumn()
  }

  /// With the card each row brings the space under it, which goes with the row as it folds.
  private static func spacing(_ card: CardTranscript?) -> CGFloat { card == nil ? LLA.Space.l : 0 }

  /// Whether the transcript says there are no messages. Not for a thread whose history is elsewhere,
  /// where the notice above the transcript says where, unless it was read there and is empty.
  static func saysEmpty(_ detail: ThreadDetail, pending: PendingSend?, historyIsEmpty: Bool = false) -> Bool {
    detail.items.isEmpty && pending == nil && (detail.history == .local || historyIsEmpty)
  }

  /// Each turn's work folds into a line, an ended turn's open steps settle, and its note goes with it.
  private func window(_ unfolded: Set<String>) -> DenseTranscript.Window {
    let interval = TranscriptSignposts.begin("project")
    let entries = DenseTranscript.entries(
      items: detail.items, turns: detail.turns, open: folds.open,
      tasks: detail.backgroundTasks, form: card.form, holds: card?.holds, unfolded: unfolded, orders: orders)
    defer { interval.end(detail.items.count, entries.count) }
    // A preview has no reader: nothing is noted of what it draws.
    guard let previewLimit else { return folds.draw(entries) }
    return DenseTranscript.window(entries, shown: previewLimit)
  }

  @ViewBuilder private func rows(_ unfolded: Set<String>) -> some View {
    let under = card == nil ? 0 : LLA.Space.l
    if Self.saysEmpty(detail, pending: pending, historyIsEmpty: historyIsEmpty) {
      Text("No messages yet. Say something below.").llaMuted()
    }
    let window = window(unfolded)
    let _ = RenderWork.note(.rowsDrawn, window.entries.count, in: detail.thread.id)
    if window.hidden > 0 {
      Button("Show earlier") { folds.showEarlier(keeping: window.entries.first?.id) }
        .buttonStyle(.llaLink)
        .frame(maxWidth: .infinity, minHeight: LLA.Metrics.row)
        .accessibilityLabel("Show earlier, \(window.hidden) more")
        .accessibilityIdentifier("show-earlier")
        .padding(.bottom, under)
    } else if let older {
      let first = window.entries.first?.id
      OlderHistoryRow(older: older, first: first) { folds.showOlderPage(keeping: first) }
        .padding(.bottom, under)
    }
    let runs = Self.runs(of: window)
    if card == nil {
      ForEach(runs) { run in self.run(run) }
    } else {
      ForEach(closing.kept(runs, of: detail.thread.id, animates: folds.isFolding && !reduceMotion)) { kept in
        run(kept.row).padding(.bottom, under)
          .closes(kept.closes, to: .top, reduceMotion: reduceMotion)
          .transition(CardMotion.opening(from: .top, reduceMotion: reduceMotion))
      }
    }
    if let pending {
      PendingMessageRow(send: pending, status: pendingStatus).id("pending-\(pending.id)")
        .padding(.bottom, under)
    }
    // The Mac's card says it, with what to do about it.
    if card == nil, let turn = detail.activeTurn, turn.status == .reconciling {
      HStack(alignment: .top, spacing: LLA.Space.s) {
        LLAStateDot(state: .unknown).padding(.top, 2)
        Text(
          "The runtime stopped before this turn finished. Its outcome is unknown; check again below, or abandon the turn to continue."
        )
        .llaSmall().fixedSize(horizontal: false, vertical: true)
      }
    }
    // With the card the end is the end of everything, so following it and resting at it are one place.
    Color.clear.frame(height: card == nil ? 1 : LLA.Metrics.margin).id("bottom")
  }

  /// A line and the step rows under it are one child of the column, so they stand close.
  struct Run: Identifiable {
    var id: String
    var entries: [DenseTranscript.Entry]

    /// The group of the ended turn's line that begins it; nil once the cut has passed the line.
    var line: String? {
      if case .turnLine(let line)? = entries.first { return line.group }
      return nil
    }
  }

  /// The runs a window draws, each named by its first entry. A run the cut falls inside keeps the name it has
  /// uncut: as the cut moves through it, it is the same view, and its rows keep their state (`run(_:)` draws it
  /// one way, with its line and without).
  static func runs(of window: DenseTranscript.Window) -> [Run] {
    DenseTranscript.runs(window.entries).enumerated().map { index, entries in
      Run(id: index == 0 ? window.firstRun ?? entries[0].id : entries[0].id, entries: entries)
    }
  }

  @ViewBuilder private func run(_ run: Run) -> some View {
    let rows = VStack(alignment: .leading, spacing: 0) {
      ForEach(run.entries) { entry in self.entry(entry) }
    }
    if card == nil {
      rows
    } else {
      // By the form and not by the run: one whose line has gone above the cut drawn in another branch would be
      // another view, and its rows would begin again.
      let line = run.line
      rows
        .onGeometryChange(
          for: OpenedLine?.self,
          of: { [opening] geometry in
            guard let line, opening == line, let room = geometry.bounds(of: .scrollView)?.height else {
              return nil
            }
            return OpenedLine(
              height: geometry.size.height, end: geometry.frame(in: .scrollView).maxY, room: room)
          }
        ) { place in
          guard let place, let line, opening == line else { return }
          opening = nil
          lineOpened(run.id, place)
        }
        .id(Self.runId(run.id))
    }
  }

  @ViewBuilder private func entry(_ entry: DenseTranscript.Entry) -> some View {
    switch entry {
    case .item(let item):
      TranscriptRow(item: item, streams: streams)
        .id(item.id)
    case .line(let line):
      ActivityLineRow(line: line, open: folds.open.contains(line.group)) {
        folds.toggle(line.group)
      }
      .id(entry.id)
    case .step(let row):
      StepRowView(row: row, streams: streams, open: folds.open.contains(row.id)) {
        folds.toggle(row.id)
      }
      .id(entry.id)
    case .note(let turn):
      TurnNoteRow(turn: turn, detail: detail).id(entry.id)
    case .output(let row):
      AgentOutputRow(row: row).id(entry.id)
    case .turnLine(let line):
      let open = folds.open.contains(line.group)
      TurnLineRow(line: line, resets: card?.resets(for: line), open: open) {
        opening = open ? nil : line.group
        folds.toggle(line.group)
      }
      .id(entry.id)
    case .cause(_, let cause):
      Text(cause.sentence(agent: card?.agent ?? "The agent"))
        .llaSmallMuted()
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, LLA.Space.xs)
        .stepIndent(1)
        .id(entry.id)
    case .planStep(let row):
      PlanStepRow(row: row, open: folds.open.contains(row.id)) { folds.toggle(row.id) }
        .stepIndent(1)
        .id(entry.id)
    case .earlier(let earlier):
      EarlierRow(earlier: earlier, open: folds.open.contains(earlier.id)) { folds.toggle(earlier.id) }
        .stepIndent(1)
        .id(entry.id)
    }
  }
}

/// The top of the rows while older pages remain on the Mac: coming into view asks for the next one, and so
/// does pressing it.
private struct OlderHistoryRow: View {
  let older: OlderHistory
  let first: String?
  let show: () -> Void
  @State private var isVisible = false

  /// A page changes `first`, so a transcript still too short to scroll asks for another.
  private struct Trigger: Equatable {
    var isVisible: Bool
    var first: String?
  }

  /// The row is in view for a moment while the transcript opens at its end, and while a page's rows are
  /// laid out above the reader's place; neither is the reader reaching the top.
  private static let rest: Duration = .milliseconds(250)

  var body: some View {
    Button("Show earlier") { Task { await load() } }
      .buttonStyle(.llaLink)
      .disabled(older.isLoading)
      .frame(maxWidth: .infinity, minHeight: LLA.Metrics.row)
      .accessibilityIdentifier("show-older-history")
      .onScrollVisibilityChange(threshold: 0.1) { isVisible = $0 }
      .task(id: Trigger(isVisible: isVisible, first: first)) {
        guard isVisible, (try? await Task.sleep(for: Self.rest)) != nil else { return }
        await load()
      }
  }

  private func load() async {
    if await older.load() { show() }
  }
}

/// A turn's line: the working mark while it runs, what the turn did or is doing, the time it took or
/// has taken, and the word that shows or hides its work. One muted line, cut at its tail; at
/// accessibility sizes it stacks. A line with nothing to open is read as its words and is not a control.
struct ActivityLineRow: View {
  let line: DenseTranscript.ActivityLine
  let open: Bool
  let toggle: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize

  /// The line read as one element: "4 steps, 1 failed, 1m 12s, Show".
  var label: String { line.spoken(open: open) }

  /// Whether the row draws a clock: only a line that has not ended does, and it is the only part of the
  /// row that reads the time.
  static func ticks(_ line: DenseTranscript.ActivityLine) -> Bool { line.startedAt != nil }

  var body: some View {
    Group {
      if line.canOpen {
        Button {
          withAnimation(.none) { toggle() }
        } label: {
          content
        }
        .buttonStyle(.plain)
        // The spoken word stays; the value says whether it is open, as a step row's does.
        .accessibilityValue(open ? "Expanded" : "Collapsed")
      } else {
        content
      }
    }
    // The row's children are its words and its clock, so the clock speaks the time it shows: nothing
    // outside the clock's `TimelineView` reads it.
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("activity-line")
  }

  private var content: some View {
    let stacked = typeSize.isAccessibilitySize
    let layout =
      stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: LLA.Space.xs))
      : AnyLayout(HStackLayout(spacing: LLA.Space.xs))
    return layout {
      if stacked {
        HStack(alignment: .top, spacing: LLA.Space.s) {
          if line.marked { ThreadMark(state: .working).accessibilityHidden(true) }
          if !segments.isEmpty { parts }
        }
      } else {
        if line.marked { ThreadMark(state: .working).accessibilityHidden(true) }
        if !segments.isEmpty { parts }
      }
      if Self.ticks(line), let start = line.startedAt { ActivityClock(start: start).fixedSize() }
      if let action = line.action(open: open) {
        Text(action)
          .foregroundStyle(LLA.Color.muted)
          .lineLimit(stacked ? nil : 1)
          .fixedSize(horizontal: !stacked, vertical: true)
      }
    }
    .font(LLAFont.small)
    .frame(maxWidth: .infinity, minHeight: LLA.Metrics.row, alignment: .leading)
    .contentShape(Rectangle())
  }

  /// A run of the line drawn in one colour.
  struct Segment: Equatable {
    enum Tone: Equatable { case muted, danger }
    var text: String
    var tone: Tone
  }

  /// "N messages" and " · " when messages fold (D-261), then the text, "N failed" (danger, and only it)
  /// and "N declined", with a muted ", " between the parts that are present, then an ended line's
  /// duration after " · ". The action word and the clock are not part of it.
  var segments: [Segment] {
    var segments: [Segment] = []
    if let messages = line.messagesText {
      segments.append(Segment(text: messages, tone: .muted))
      if line.text != nil || line.failedText != nil || line.declinedText != nil {
        segments.append(Segment(text: " · ", tone: .muted))
      }
    }
    let lead = segments.count
    func add(_ text: String?, _ tone: Segment.Tone) {
      guard let text else { return }
      if segments.count > lead { segments.append(Segment(text: ", ", tone: .muted)) }
      segments.append(Segment(text: text, tone: tone))
    }
    add(line.text, .muted)
    add(line.failedText, .danger)
    add(line.declinedText, .muted)
    if let duration = line.durationText {
      segments.append(Segment(text: " · ", tone: .muted))
      segments.append(Segment(text: duration, tone: .muted))
    }
    return segments
  }

  private func styled(_ segment: Segment) -> Text {
    Text(segment.text).foregroundStyle(segment.tone == .danger ? LLA.Color.danger : LLA.Color.muted)
  }

  /// The segments. On one line the text is the only part that shrinks, cut at its tail; stacked they
  /// are one text that wraps as a whole, so no part is squeezed by the ones beside it.
  @ViewBuilder private var parts: some View {
    if typeSize.isAccessibilitySize {
      segments.dropFirst().reduce(styled(segments[0])) { Text("\($0)\(styled($1))") }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(spokenWords)
    } else {
      HStack(spacing: 0) {
        ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
          if index == shrinking {
            styled(segment).lineLimit(1).truncationMode(.tail)
          } else {
            styled(segment).fixedSize()
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(spokenWords)
    }
  }

  /// Where `line.text` stands in `segments`: after "N messages · " when the line names messages.
  private var shrinking: Int? {
    guard line.text != nil else { return nil }
    return line.messagesText == nil ? 0 : 2
  }

  /// The line's words, as the screen reader has them ahead of the clock and the action.
  private var spokenWords: String {
    [line.messagesText, line.text, line.failedText, line.declinedText, line.durationText].compactMap { $0 }
      .joined(separator: ", ")
  }
}

/// The time since a turn began, once a second. It is the only view that reads the time: the row, the
/// transcript and the projection around it are not drawn again for a tick.
struct ActivityClock: View {
  let start: String

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let seconds = ActivityTime.seconds(since: start, now: context.date)
      Text(ActivityTime.clock(seconds))
        .monospacedDigit()
        .foregroundStyle(LLA.Color.muted)
        .lineLimit(1)
        .accessibilityLabel(ActivityTime.words(seconds))
    }
  }
}

/// The phone's own message before the Mac has it: the user's bubble as the transcript draws it, with
/// "Sending…", "Not confirmed: …", or "Didn't reach your Mac" under it.
struct PendingMessageRow: View {
  let send: PendingSend
  let status: String?

  var body: some View {
    VStack(alignment: .trailing, spacing: LLA.Space.xs) {
      HStack {
        Spacer(minLength: 60)
        Text(send.text)
          .llaBody()
          .textSelection(.enabled)
          .padding(.horizontal, LLA.Space.l)
          .padding(.vertical, LLA.Space.m)
          .background(
            RoundedRectangle(cornerRadius: LLA.Radius.card, style: .continuous).fill(LLA.Color.surface)
          )
          .opacity(send.state == .sending ? 0.7 : 1)
      }
      if let status {
        HStack(spacing: LLA.Space.xs) {
          if send.state == .sending { ProgressView().controlSize(.mini).accessibilityHidden(true) }
          Text(status)
            .font(LLAFont.caption)
            .foregroundStyle(send.state == .sending ? LLA.Color.muted : LLA.Color.danger)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("pending-message")
  }
}

/// A user's message, a reply, a plan row or a system item. Work (a tool, reasoning) reaches the screen
/// as a step row (`StepRowView`), never here.
struct TranscriptRow: View {
  let item: DisplayItem
  let streams: MessageStreamStore

  /// What a user message says under it: "Not sent." for one sent during a turn that the runtime
  /// refused after the Mac stored it (`notSent`), in the muted words of a turn that never ran (D-270).
  /// It stays on its turn, where it was sent; D-275's hiding of a never-sent turn is about turns.
  ///
  /// A B4 reply says "Partial reply." only when it is not known to be growing: while it grows
  /// (`isLiveReply`) it is unfinished, not cut short. Uncertain effects are said either way.
  static func note(for item: DisplayItem) -> String? {
    if item.role == .assistant, item.id.hasPrefix("protocol.v1.") {
      let partial = item.payload["partial"]?.boolValue == true && !item.isLiveReply
      if item.payload["effectsUncertain"]?.boolValue == true {
        return partial ? "Partial reply. External effects are uncertain." : "External effects are uncertain."
      }
      return partial ? "Partial reply." : nil
    }
    return item.role == .user && item.payload["notSent"]?.boolValue == true ? "Not sent." : nil
  }

  /// Native Codex history stores the prompt in ordered content blocks. Keep
  /// workspace-authored text authoritative when a message carries both forms.
  static func userText(_ item: DisplayItem) -> String {
    if let text = item.payload["text"]?.stringValue, !text.isEmpty { return text }
    let blocks = item.payload["content"]?.arrayValue ?? []
    return blocks.compactMap { block in
      block["type"]?.stringValue == "text" ? block["text"]?.stringValue : nil
    }.joined(separator: "\n")
  }

  var body: some View {
    switch item.role {
    case .user:
      VStack(alignment: .trailing, spacing: LLA.Space.xs) {
        HStack {
          Spacer(minLength: 60)
          Text(Self.userText(item))
            .llaBody()
            .textSelection(.enabled)
            .padding(.horizontal, LLA.Space.l)
            .padding(.vertical, LLA.Space.m)
            .background(
              RoundedRectangle(cornerRadius: LLA.Radius.card, style: .continuous).fill(LLA.Color.surface))
        }
        if let note = Self.note(for: item) {
          Text(note)
            .font(LLAFont.caption)
            .foregroundStyle(LLA.Color.muted)
        }
      }
    case .assistant:
      if item.type == "agentMessage" {
        // The parser drops blank lines at either end, so nothing is trimmed here.
        MarkdownText(
          document: streams.document(for: item),
          streaming: item.nativeItemId.map(streams.isStreaming) ?? false,
          thread: item.threadId
        )
        .equatable()
        if let note = Self.note(for: item) { Text(note).llaCaption() }
      }
    case .tool:
      if item.type == TaskList.itemType, let display = TaskListDisplay(item: item) {
        TaskListRow(display: display)
      }
    case .system:
      Text(DenseTranscript.systemText(of: item)).llaCaption()
    }
  }
}

/// A fenced block: its language, Copy, and the code at its full height, scrolling sideways inside the
/// block when a line is wider than the column. Copy takes the code exactly, without fence or language.
struct CodeFence: View, Equatable {
  let language: String?
  let code: String
  let copyable: Bool
  @State private var copied = false
  @State private var colours = Colours()

  /// The fence's colouring, kept across body evaluations so a streaming block tokenizes each line once,
  /// when it ends (`CodeColouring`), and colours each `chunkLines` ended lines once into text that is
  /// not built again. A language `CodeHighlight` does not know is drawn plain, in chunks the same way.
  /// A fence streamed as "```" then "swift" is drawn with no language first, so the colouring follows
  /// the language each time it is asked rather than the first.
  final class Colours {
    /// How a fence is drawn.
    enum Drawn {
      /// Closed: one text, so a selection runs across the whole block.
      case whole(AttributedString)
      /// Open: the ended lines in chunks that never change once made, then the rest, last line plain.
      /// `generation` changes when the chunks are made again from an earlier line.
      case streaming(chunks: [AttributedString], generation: Int, tail: AttributedString)
    }

    /// Ended lines per chunk: the tail holds fewer than twice this, and it is what a tick lays out.
    let chunkLines: Int

    var colouring: CodeColouring?
    /// The ended lines, coloured, `chunkLines` at a time, without the newline after a chunk's last line.
    private(set) var chunks: [AttributedString] = []
    /// How many chunks have been made, for tests.
    private(set) var madeChunks = 0
    private var generation = 0
    private var closed: (code: String, text: AttributedString)?

    func drawn(of code: String, language: String?, open: Bool) -> Drawn? {
      let wanted = CodeLanguage(fenceInfo: language)
      if colouring == nil || colouring?.language != wanted {
        colouring = CodeColouring(language: wanted)
        forget()
      }
      guard let colouring, !code.isEmpty else { return nil }
      guard open else {
        if let closed, closed.code == code { return .whole(closed.text) }
        let text = CodeColours.attributed(Substring(code), lines: colouring.lines(of: code)[...])
        closed = (code, text)
        return .whole(text)
      }
      closed = nil
      let lines = colouring.lines(of: code, open: true)
      let keep = min(chunks.count, colouring.keptLines / chunkLines)
      if keep < chunks.count {
        chunks.removeLast(chunks.count - keep)
        generation += 1
      }
      let utf8 = code.utf8
      func start(ofLine index: Int) -> String.Index {
        utf8.index(utf8.startIndex, offsetBy: index == 0 ? 0 : colouring.end(ofLine: index - 1))
      }
      // The tail always holds the last ended line, so it ends as the whole block does.
      let ended = lines.count - 1
      while (chunks.count + 1) * chunkLines < ended {
        let first = chunks.count * chunkLines
        let after = first + chunkLines
        let end = utf8.index(utf8.startIndex, offsetBy: colouring.end(ofLine: after - 1) - 1)
        chunks.append(CodeColours.attributed(code[start(ofLine: first)..<end], lines: lines[first..<after]))
        madeChunks += 1
      }
      let first = chunks.count * chunkLines
      let tail = CodeColours.attributed(code[start(ofLine: first)...], lines: lines[first...])
      return .streaming(chunks: chunks, generation: generation, tail: tail)
    }

    init(chunkLines: Int = 8) { self.chunkLines = chunkLines }

    private func forget() {
      chunks = []
      generation += 1
      closed = nil
    }
  }

  /// One chunk of a streaming fence's ended lines: made once, so it is compared by place, not by text.
  private struct Chunk: View, Equatable {
    let index: Int
    let generation: Int
    let text: AttributedString

    nonisolated static func == (lhs: Chunk, rhs: Chunk) -> Bool {
      lhs.index == rhs.index && lhs.generation == rhs.generation
    }

    var body: some View { Text(text) }
  }

  /// The code as drawn: coloured when its language is one `CodeHighlight` knows, else plain. An open
  /// fence is a column of texts, so a new line lays out only the last; a selection there stays within
  /// one of them until the fence closes.
  @ViewBuilder private var codeText: some View {
    switch colours.drawn(of: code, language: language, open: !copyable) {
    case .whole(let text):
      Text(text)
    case .streaming(let chunks, let generation, let tail):
      VStack(alignment: .leading, spacing: 0) {
        ForEach(chunks.indices, id: \.self) { index in
          Chunk(index: index, generation: generation, text: chunks[index]).equatable()
        }
        Text(tail)
      }
    case nil:
      Text(code.isEmpty ? " " : code)
    }
  }

  nonisolated static func == (lhs: CodeFence, rhs: CodeFence) -> Bool {
    lhs.language == rhs.language && lhs.code == rhs.code && lhs.copyable == rhs.copyable
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: LLA.Space.s) {
        Text(language ?? "code").font(LLAFont.caption).foregroundStyle(LLA.Color.codeFg.opacity(0.7))
        Spacer()
        if copyable {
          Button(copied ? "Copied" : "Copy") {
            Clipboard.copy(code)
            copied = true
            Task {
              try? await Task.sleep(for: .seconds(2))
              copied = false
            }
          }
          .buttonStyle(.plain)
          .font(LLAFont.caption)
          .foregroundStyle(LLA.Color.codeFg)
          .frame(minHeight: LLA.Metrics.row)
          .contentShape(Rectangle())
          .accessibilityLabel(copied ? "Copied" : "Copy code")
          .accessibilityIdentifier("copy-code")
        }
      }
      .padding(.horizontal, LLA.Space.m)
      .frame(minHeight: max(LLA.Metrics.row, 32))
      ScrollView(.horizontal) {
        codeText
          .font(LLAFont.codeSmall)
          .foregroundStyle(LLA.Color.codeFg)
          .textSelection(.enabled)
          .fixedSize(horizontal: true, vertical: true)
          .padding([.horizontal, .bottom], LLA.Space.m)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: LLA.Radius.card, style: .continuous).fill(LLA.Color.codeBg))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(language.map { "\($0) code" } ?? "Code")
  }
}

/// The system pasteboard, for a Copy the reader pressed.
enum Clipboard {
  @MainActor static func copy(_ text: String) {
    #if os(macOS)
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    #else
      UIPasteboard.general.string = text
    #endif
  }
}

/// How a turn that did not complete ended. Only a recorded failure is drawn as one: a turn that is
/// terminal with no outcome (its status synced ahead of its outcome, or an outcome this build does
/// not know) says only that it ended, as the list and the hub's notifications already read it. A send
/// the runtime refused before taking it (failed while its submission is still `prepared`) never ran,
/// and says "Not sent." in muted text (D-270).
struct TurnNoteRow: View {
  let turn: Turn
  var recovery: ArchivedSendRecovery? = nil
  /// Why a B4 server refused the message, for a turn it never took.
  var refusal: String? = nil

  /// Failed before the runtime took it: the coordinator marks every turn it hands over `acknowledged`,
  /// or `unknown` when the answer was lost.
  var neverSent: Bool { DenseTranscript.isNeverSent(turn) }

  var text: String {
    if neverSent { return recovery == nil ? refusal ?? "Not sent." : ArchivedSendRecovery.explanation }
    switch turn.outcome {
    case .failed: return "Turn failed."
    case .cancelled: return "Turn stopped."
    case .completed, nil: return "Turn ended."
    }
  }
  var isFailure: Bool { turn.outcome == .failed && !neverSent }

  var body: some View {
    VStack(alignment: .leading, spacing: LLA.Space.xs) {
      Text(text)
        .font(LLAFont.caption)
        .foregroundStyle(isFailure ? LLA.Color.danger : LLA.Color.muted)
        .fixedSize(horizontal: false, vertical: true)
      if neverSent, let recovery {
        ArchivedSendActions(recovery: recovery)
      }
    }
  }
}

extension TurnNoteRow {
  init(turn: Turn, detail: ThreadDetail) {
    self.init(
      turn: turn, recovery: ArchivedSendRecovery(turn: turn, detail: detail),
      refusal: ServerRefusal.explanation(of: turn, in: detail))
  }
}
