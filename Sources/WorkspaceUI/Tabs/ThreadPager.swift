import CoreGraphics

extension ThreadTabs.Side {
  /// The tab a horizontal swipe goes to (D-287): the finger moving left brings in the tab on the right,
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

  /// The iPhone's thread as a row of pages, one per tab in tab order (D-287). The page of the thread
  /// on screen is today's live transcript; the pages beside it are read-only transcripts of the
  /// neighbours (`neighbourDetails`: no streaming, no read marks, nothing to press), and any other page,
  /// or a neighbour not read yet, is the thread's title and state mark, centred. A swipe that settles
  /// on another page makes it the thread on screen (`openThread(id:from: .tab)`), and the pager follows
  /// the tabs when the thread on screen changes otherwise (the strip, a closed or deleted tab).
  ///
  /// The container is a paging `ScrollView` (`LazyHStack`, `.scrollPosition(id:)`), so the transcript's
  /// own vertical scroll and a code block's or table's sideways scroll keep their swipes. Back is the
  /// system's only from the first tab (`BackGestureGate`). Under Reduce Motion the pages cross-fade: one
  /// page at a time, changed by a sideways swipe on release. The title, header, composer and strip are
  /// the thread on screen's and change when a page settles.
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: WorkspaceModel, live: ThreadDetail?) {
      self.model = model
      self.live = live
    }

    private var current: String? { model.tabs.current }

    /// Back to the list only from the first tab, or with no tab.
    private var allowsBack: Bool {
      guard model.tabsEnabled, let current else { return true }
      return model.tabs.isFirst(current)
    }

    var body: some View {
      Group {
        if reduceMotion { fading } else { paging }
      }
      .onChange(of: model.neighbourDetails) { old, _ in
        let near = Set(nearIds)
        held = held.merging(old) { _, read in read }.filter { near.contains($0.key) }
      }
    }

    private var paging: some View {
      ScrollView(.horizontal) {
        LazyHStack(spacing: 0) {
          ForEach(model.tabs.ids, id: \.self) { id in
            page(id)
              .containerRelativeFrame(.horizontal)
              .frame(maxHeight: .infinity)
          }
        }
        .scrollTargetLayout()
        // Inside the scroll content, so it finds the pager's scroll view.
        .background { BackGestureGate(allowsBack: allowsBack) }
      }
      .scrollTargetBehavior(.paging)
      .scrollPosition(id: $position)
      .scrollIndicators(.hidden)
      .onChange(of: current, initial: true) { _, id in
        guard let id, position != id else { return }
        if position == nil {
          position = id
        } else {
          withAnimation(.smooth(duration: 0.3)) { position = id }
        }
      }
      .onScrollPhaseChange { _, phase in
        if phase == .idle { settle() }
      }
    }

    /// One page at a time; a sideways swipe on release changes it, cross-fading.
    private var fading: some View {
      ZStack {
        if let current {
          page(current)
            .id(current)
            .transition(.opacity)
        }
      }
      .animation(.easeInOut(duration: 0.2), value: current)
      .simultaneousGesture(
        DragGesture(minimumDistance: 24).onEnded { value in
          guard let side = ThreadTabs.Side.swiped(value.translation) else { return }
          Task { await model.moveTab(side) }
        }
      )
      .background { BackGestureGate(allowsBack: allowsBack, inPager: false) }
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
          pendingStatus: model.sendStatus(for: id), sent: model.ownSends(in: id))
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
      .accessibilityHidden(true)
    }
  }
#endif
