import CoreGraphics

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

#if os(iOS)
  import SwiftUI
  import WorkspaceProtocol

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
  /// The container is a paging `ScrollView` (`LazyHStack`, `.scrollPosition(id:)`), so the transcript's
  /// own vertical scroll and a code block's or table's sideways scroll keep their swipes. Back is the
  /// system's only from the first tab (`BackGestureGate`). Under Reduce Motion the same scroll view
  /// takes the swipe, but the pages stay where the screen is and cross-fade instead of sliding. While
  /// the draft is being written the pager does not page (`composing`). The title, header, composer and
  /// strip are the thread on screen's and change when a page settles.
  struct ThreadPager: View {
    let model: WorkspaceModel
    /// The thread on screen's detail; nil while the page that settled is being read.
    let live: ThreadDetail?
    @State private var position: String?
    /// Neighbours as they were last read: a page that just settled shows its snapshot until its live
    /// detail is read, rather than its title alone.
    @State private var held: [String: ThreadDetail] = [:]
    /// The streams of read-only pages: always empty.
    @State private var still = MessageStreamStore()
    /// The draft is being written: the pager's own swipe is off, so the composer and keyboard stay.
    let composing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: WorkspaceModel, live: ThreadDetail?, composing: Bool = false) {
      self.model = model
      self.live = live
      self.composing = composing
    }

    private var current: String? { model.tabs.current }

    /// Back to the list only from the first tab, or with no tab.
    private var allowsBack: Bool {
      guard model.tabsEnabled, let current else { return true }
      return model.tabs.isFirst(current)
    }

    var body: some View {
      ScrollView(.horizontal) {
        LazyHStack(spacing: 0) {
          ForEach(model.tabs.ids, id: \.self) { id in
            page(id)
              // Only the page the pager rests on takes touches: under Reduce Motion the others are
              // held over it, faded out, and the live page can be one of them until a settled page's
              // thread is read. A position that is no longer a tab is the current tab's.
              .allowsHitTesting(id == resting)
              .containerRelativeFrame(.horizontal)
              .frame(maxHeight: .infinity)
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
      .onChange(of: current, initial: true) { _, id in
        guard let id, position != id else { return }
        if position == nil {
          position = id
        } else {
          withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.3)) { position = id }
        }
      }
      // A closed or deleted tab can be the one the pager rested on: it rests on the current tab again,
      // without a slide, so a page always takes touches.
      .onChange(of: model.tabs.ids) { _, ids in
        guard let current, position.map({ !ids.contains($0) }) ?? true else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { position = current }
      }
      .onScrollPhaseChange { _, phase in
        if phase == .idle { settle() }
      }
      .onChange(of: model.neighbourDetails) { old, _ in
        let near = Set(nearIds)
        held = held.merging(old) { _, read in read }.filter { near.contains($0.key) }
      }
    }

    /// The page the pager rests on: its position while that is a tab, else the current tab.
    private var resting: String? {
      if let position, model.tabs.ids.contains(position) { return position }
      return current
    }

    /// The page a swipe settled on becomes the thread on screen.
    private func settle() {
      guard let position, position != model.tabs.current, model.tabs.ids.contains(position) else { return }
      Task { await model.openThread(id: position, from: .tab) }
    }

    /// The tab on screen and the one on each side of it.
    private var nearIds: [String] {
      guard let current else { return [] }
      return [current] + model.neighbourIds
    }

    @ViewBuilder private func page(_ id: String) -> some View {
      if let live, live.thread.id == id {
        TranscriptView(
          detail: live, streams: model.streams, pending: model.pendingMessage(for: id),
          pendingStatus: model.sendStatus(for: id), sent: model.ownSends(in: id),
          reveal: model.transcriptReveal)
      } else if nearIds.contains(id), let detail = model.neighbourDetails[id] ?? held[id] {
        TranscriptView(detail: detail, streams: still)
          .allowsHitTesting(false)
          .disabled(true)
          // A preview; VoiceOver reaches the other tabs through the strip.
          .accessibilityHidden(true)
      } else {
        placeholder(id)
      }
    }

    /// A page not built: the thread's state mark and title, centred.
    private func placeholder(_ id: String) -> some View {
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
