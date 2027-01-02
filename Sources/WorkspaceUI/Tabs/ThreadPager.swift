import CoreGraphics
import WorkspaceProtocol

extension ThreadTabs.Side {
  /// The tab a horizontal swipe goes to (D-288): the finger moving left brings in the tab on the right,
  /// as a page turns. Nil unless the swipe travelled more than 60 pt sideways and more than twice as
  /// far sideways as up or down.
  static func swiped(_ translation: CGSize) -> ThreadTabs.Side? {
    let across = abs(translation.width)
    guard across > 60, across > abs(translation.height) * 2 else { return nil }
    return translation.width < 0 ? .right : .left
  }
}

/// A bounded render plan, separate from the relay watch and selection. The
/// destination's existing preview remains on screen until its first live
/// frame. Offscreen pages grow from the bottom, a few rows per frame.
struct TabPageBuffer {
  struct Page {
    var detail: ThreadDetail
    var limit: Int
  }

  private(set) var focus: String?
  private(set) var pages: [String: Page] = [:]
  private static let batch = 4
  private(set) var departing: String?

  /// Keep the exact page that slid out. The editor can now change without
  /// also replacing this page with a fresh, shorter peek from the mirror.
  mutating func leave(_ detail: ThreadDetail) {
    let id = detail.thread.id
    departing = id
    pages[id] = Page(detail: detail, limit: DenseTranscript.tabPage)
  }

  /// Read the latest neighbours on every step so a second tap, removal
  /// or sync update supersedes any work still owed by the previous one.
  mutating func advance(current: String?, neighbours: [String: ThreadDetail]) -> Bool {
    if focus != current {
      // A mounted page gets the latest peek on a later offscreen pass.
      if let focus, pages[focus] == nil, let outgoing = neighbours[focus] {
        pages[focus] = Page(detail: outgoing, limit: DenseTranscript.tabPage)
      }
      departing = nil
      focus = current
      return true
    }
    if let departing {
      // A cancelled landing leaves the original transcript live.
      pages[departing] = nil
      self.departing = nil
      return true
    }
    if let id = pages.keys.first(where: { $0 != current && neighbours[$0] == nil }) {
      pages[id] = nil
      return true
    }
    for (id, detail) in neighbours {
      if let page = pages[id] {
        if page.detail != detail {
          pages[id]?.detail = detail
          return true
        }
        if page.limit < DenseTranscript.tabPage {
          pages[id]?.limit = min(DenseTranscript.tabPage, page.limit + Self.batch)
          return true
        }
      } else {
        // Mounting the scroll view and its controls also costs layout.
        // Start with one message pair, then grow by the usual batch.
        pages[id] = Page(detail: detail, limit: 2)
        return true
      }
    }
    return false
  }
}

#if os(iOS)
  import SwiftUI

  /// Whether the thread's draft is being written (the composer has focus), for the pager above it.
  struct ComposerFocusKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
  }

  /// The iPhone's thread as a row of pages, one per tab in tab order (D-288). The page of the thread
  /// on screen is today's live transcript; the pages beside it are read-only transcripts of the
  /// neighbours (`neighbourDetails`: no streaming, no read marks, nothing to press), and any other page,
  /// or a neighbour not read yet, is the thread's title and state mark, centred. A swipe that settles
  /// on another page makes it the thread on screen (`openThread(id:from: .tab)`), and the pager follows
  /// the tabs when the thread on screen changes otherwise (the strip, a closed or deleted tab).
  ///
  /// The container is a paging `ScrollView` (`HStack`, `.scrollPosition(id:)`), so the transcript's
  /// own vertical scroll and a code block's or table's sideways scroll keep their swipes. Back is the
  /// system's only from the first tab (`BackGestureGate`). Under Reduce Motion the same scroll view
  /// takes the swipe, but the pages stay where the screen is and cross-fade instead of sliding. While
  /// the draft is being written the pager does not page (`composing`). The title, header, composer and
  /// strip are the thread on screen's and change when a page settles.
  struct ThreadPager: View {
    let model: WorkspaceModel
    @State private var position: String?
    let previews: TabPreviews
    /// The draft is being written: the pager's own swipe is off, so the composer and keyboard stay.
    let composing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var current: String? { model.tabs.current }

    /// Back to the list only from the first tab, or with no tab.
    private var allowsBack: Bool {
      guard model.tabsEnabled, let current else { return true }
      return model.tabs.isFirst(current)
    }

    var body: some View {
      ScrollViewReader { proxy in
        pager(proxy)
      }
    }

    private func pager(_ proxy: ScrollViewProxy) -> some View {
      ScrollView(.horizontal) {
        // Mount the two read-only neighbours before motion starts. A lazy
        // horizontal stack first measured the incoming page during the slide.
        // Only the current page and its neighbours can contain transcripts.
        HStack(spacing: 0) {
          ForEach(model.tabs.ids, id: \.self) { id in
            page(id)
              // Only the page the pager rests on takes touches: under Reduce Motion the others are
              // held over it, faded out, and the live page can be one of them until a settled page's
              // thread is read. A position that is no longer a tab is the current tab's.
              .allowsHitTesting(id == resting)
              .containerRelativeFrame(.horizontal)
              // No page, a placeholder's words at a large size included, makes the pager taller than its room:
              // the composer under it would go under the keyboard.
              .frame(minHeight: 0, maxHeight: .infinity)
              // Under Reduce Motion every page is held where the screen is while the pager scrolls,
              // and fades by how far it has moved: the finger cross-fades the pages.
              .visualEffect { [reduceMotion] content, proxy in
                let moved = reduceMotion ? proxy.frame(in: .scrollView(axis: .horizontal)).minX : 0
                let width = max(proxy.size.width, 1)
                return
                  content
                  .offset(x: -moved)
                  .opacity(1 - min(abs(moved) / width, 1))
              }
          }
        }
        .scrollTargetLayout()
        // Inside the scroll content, so it finds the pager's scroll view.
        .background { BackGestureGate(allowsBack: allowsBack, pages: !composing) }
      }
      .scrollTargetBehavior(.paging)
      .scrollPosition(id: $position)
      .scrollIndicators(.hidden)
      .onChange(of: model.tabDestination ?? current, initial: true) { _, id in
        guard let id else { return }
        // A reordered page can already be at the requested offset. There is then
        // no scroll or idle callback to commit the tap.
        if position == id {
          if model.tabDestination == id, current != id { previews.land(id, model: model) }
          return
        }
        if position == nil {
          position = id
        } else {
          withAnimation(.easeInOut(duration: reduceMotion ? 0.2 : 0.32)) { position = id }
        }
      }
      // Approval tabs can move ahead of the visible page while the app is
      // suspended. Restore the selected ID even if the old offset still names
      // a valid neighbour. Writing an unchanged scroll binding alone does nothing.
      .onChange(of: model.tabs.ids) { old, ids in
        let target = model.tabDestination.flatMap { ids.contains($0) ? $0 : nil } ?? current
        guard let target, let index = ids.firstIndex(of: target),
          old.firstIndex(of: target) != index || position.map({ !ids.contains($0) }) ?? true
        else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
          position = target
          proxy.scrollTo(target, anchor: .center)
        }
        if model.tabDestination == target, current != target { previews.land(target, model: model) }
      }
      .onDisappear {
        previews.disappear()
        model.tabDestination = nil
      }
      .onScrollPhaseChange { old, phase in
        guard phase == .idle, let position else {
          previews.cancelLanding()
          return
        }
        let dragged = old == .interacting || old == .decelerating
        if !dragged, model.tabDestination == position {
          previews.land(position, model: model)
        } else {
          Task { await model.settleTab(position, dragged: dragged) }
        }
      }
      // Recycle offscreen pages independently of the landing. A second
      // selection replaces any outstanding preview work.
      .onChange(of: current) { previews.schedule(model) }
      .onChange(of: model.neighbourDetails, initial: true) { _, _ in
        previews.schedule(model)
      }
    }

    /// The page the pager rests on: its position while that is a tab, else the current tab.
    private var resting: String? {
      if let position, model.tabs.ids.contains(position) { return position }
      return current
    }

    @ViewBuilder private func page(_ id: String) -> some View {
      let selected = id == current
      // On departure the model keeps the previous detail as a neighbour
      // until its bounded read returns. Keep the incoming page in place too.
      let page = previews.buffer.pages[id]
      let previous = previews.buffer.focus
      if selected || page != nil || previous == id {
        let ready = previous == id || page == nil || model.tabDestination == id
        let leaving = previews.buffer.departing == id
        let limit = selected || id == resting || id == model.tabDestination ? nil : page?.limit
        ThreadPage(
          model: model, id: id, selected: selected && ready && !leaving,
          preview: previous == id && !selected && !leaving ? model.neighbourDetails[id] : page?.detail,
          limit: limit == DenseTranscript.tabPage ? nil : limit
        )
        .equatable()
      } else {
        TabPlaceholder(model: model, id: id)
      }
    }
  }

  private struct ThreadPage: View, Equatable {
    // Each page observes its own live model. Growing a neighbour changes
    // the pager's buffer, but none of this page's inputs.
    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.model === rhs.model && lhs.id == rhs.id && lhs.selected == rhs.selected
        && lhs.limit == rhs.limit && lhs.preview == rhs.preview
    }

    let model: WorkspaceModel
    let id: String
    let selected: Bool
    let preview: ThreadDetail?
    let limit: Int?
    @State private var still: MessageStreamStore

    /// The page's store draws from the model's documents, so a reply parsed for one is not parsed again.
    init(model: WorkspaceModel, id: String, selected: Bool, preview: ThreadDetail?, limit: Int?) {
      self.model = model
      self.id = id
      self.selected = selected
      self.preview = preview
      self.limit = limit
      _still = State(initialValue: MessageStreamStore(documents: model.streams.documents))
    }

    var body: some View {
      let live = selected ? model.detail.flatMap { $0.thread.id == id ? $0 : nil } : nil
      if let snapshot = live ?? preview ?? model.neighbourDetails[id] {
        let active = live != nil
        TranscriptView(
          detail: snapshot, streams: active ? model.streams : still,
          pending: active ? model.pendingMessage(for: id) : nil,
          pendingStatus: active ? model.sendStatus(for: id) : nil,
          sent: active ? model.ownSends(in: id) : 0, reveal: active ? model.unansweredReveal : nil,
          revealed: model.revealed, older: active ? model.olderHistory : nil,
          historyIsEmpty: active && model.historyIsEmpty,
          folds: TranscriptFolds(initialRows: DenseTranscript.tabPage), previewLimit: limit,
          settledStreams: still
        )
        .allowsHitTesting(active)
        .accessibilityHidden(!active)
      } else {
        TabPlaceholder(model: model, id: id)
      }
    }
  }

  /// Run only until the display has caught up with the latest selection.
  @MainActor @Observable final class TabPreviews {
    private(set) var buffer = TabPageBuffer()
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private weak var model: WorkspaceModel?

    @ObservationIgnored private var landing: (id: String, generation: Int)?
    private(set) var titleTransfer: (destination: String, previous: String)?

    struct Transfer {
      let destination: String
      let previous: ThreadDetail
      let draft: String
    }

    private(set) var transfer: Transfer?

    func outgoing(for id: String) -> Transfer? {
      guard let transfer, transfer.destination == id || transfer.previous.thread.id == id else { return nil }
      return transfer
    }

    // The idle callback can be late in a scrolling frame. Commit the
    // selection on a fresh frame, then update the editor, title and live page
    // on separate refreshes before recycling offscreen pages.
    func land(_ id: String, model: WorkspaceModel) {
      landing = (id, model.navigationGeneration)
      if let previous = model.detail {
        buffer.leave(previous)
        transfer = Transfer(destination: id, previous: previous, draft: model.composerText)
      }
      schedule(model)
    }

    func cancelLanding() { landing = nil }

    func schedule(_ model: WorkspaceModel) {
      self.model = model
      guard link == nil else { return }
      let link = CADisplayLink(target: self, selector: #selector(step))
      self.link = link
      link.add(to: .main, forMode: .common)
    }

    @objc private func step() {
      guard let model, model.tabs.onScreen else { return stop() }
      if let landing {
        self.landing = nil
        if model.navigationGeneration == landing.generation, model.tabDestination == landing.id {
          // Start in this display callback. Enqueuing another main-actor
          // job can put the editor's layout at the end of the frame.
          model.holdTabRenames()
          if let previous = model.detail?.thread.title {
            titleTransfer = (landing.id, previous)
          }
          Task.immediate { await model.settleTab(landing.id, dragged: false) }
          return
        }
      }
      if transfer != nil {
        transfer = nil
        return
      }
      if titleTransfer != nil {
        titleTransfer = nil
        return
      }
      if !buffer.advance(current: model.tabs.current, neighbours: model.neighbourDetails) { stop() }
    }

    func disappear() {
      stop()
      buffer = TabPageBuffer()
    }

    private func stop() {
      model?.releaseTabRenames()
      landing = nil
      if transfer != nil { transfer = nil }
      if titleTransfer != nil { titleTransfer = nil }
      link?.invalidate()
      link = nil
    }
  }

  /// Title changes on distant pages should not invalidate the pager.
  private struct TabPlaceholder: View {
    let model: WorkspaceModel
    let id: String
    var body: some View {
      let thread = model.threads.first { $0.id == id }
      return VStack(spacing: LLA.Space.s) {
        if let thread { ThreadMark(state: Attention.state(of: thread), animated: false) }
        Text(thread.map { $0.title.isEmpty ? "Untitled" : $0.title } ?? "")
          .font(LLAFont.body)
          .foregroundStyle(LLA.Color.muted)
          .lineLimit(2)
          .multilineTextAlignment(.center)
      }
      .padding(LLA.Space.xxl)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      // Under Reduce Motion it is drawn over the page on screen, faded out.
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }
#endif
