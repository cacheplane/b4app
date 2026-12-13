#if os(iOS)
  import SwiftUI
  import WorkspaceProtocol

  /// The iPhone's tabs under the composer (D-287): one glass track, scrolling sideways, of the open
  /// threads other than the one on screen, each its state mark and title, muted. A 1 pt hairline marks
  /// where the thread on screen sits among them (none in the new-thread composer), and the track scrolls
  /// to keep it in view. A tap moves to the tab; a long press offers Open, Close tab and Close other
  /// tabs. No counts, badges or close buttons. Hidden when there is no other tab, and while the keyboard
  /// is up (`hidden`). A tab whose thread is not listed yet (still settling) is left out.
  ///
  /// The only motion is the glass: the track grows or shrinks as tabs come and go; nothing moves under
  /// Reduce Motion.
  struct ThreadTabStrip: View {
    let model: WorkspaceModel
    /// The composer is being written in.
    let hidden: Bool
    /// Room above the strip, when its container has no spacing of its own.
    let topPadding: CGFloat
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The tabs' own width, so a short strip hugs its tabs and a long one scrolls.
    @State private var contentWidth: CGFloat = 0

    /// The most a tab's title takes before it truncates.
    static let titleMax: CGFloat = 160
    private static let gapId = "tab-gap"

    init(model: WorkspaceModel, hidden: Bool = false, topPadding: CGFloat = 0) {
      self.model = model
      self.hidden = hidden
      self.topPadding = topPadding
    }

    private enum Entry: Identifiable {
      case tab(ConversationThread)
      case gap

      var isTab: Bool { if case .tab = self { true } else { false } }

      var id: String {
        switch self {
        case .tab(let thread): "tab-\(thread.id)"
        case .gap: ThreadTabStrip.gapId
        }
      }
    }

    /// The listed other tabs in order, with the hairline where the thread on screen sits.
    private var entries: [Entry] {
      let others = model.tabs.others
      let threads = Dictionary(model.threads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      var entries: [Entry] = []
      for (index, tab) in others.tabs.enumerated() {
        if index == others.gap { entries.append(.gap) }
        if let thread = threads[tab.id] { entries.append(.tab(thread)) }
      }
      if let gap = others.gap, gap >= others.tabs.count { entries.append(.gap) }
      return entries
    }

    /// Nothing at all when not shown, so the composer's stack keeps no room or spacing for it.
    var body: some View {
      let entries = self.entries
      if !hidden, entries.contains(where: \.isTab) {
        GlassEffectContainer {
          track(entries)
            .glassEffect(.regular, in: .capsule)
            .glassEffectID("tab-strip", in: glass)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Tabs")
            .accessibilityIdentifier("tab-strip")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, topPadding)
        // The track's glass grows or shrinks to take a tab coming or going.
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: entries.map(\.id))
      }
    }

    private func track(_ entries: [Entry]) -> some View {
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: LLA.Space.m) {
            ForEach(entries) { entry in
              switch entry {
              case .tab(let thread): tab(thread)
              case .gap: gap
              }
            }
          }
          .padding(.horizontal, LLA.Space.m)
          .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { contentWidth = $0 }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(maxWidth: contentWidth > 0 ? contentWidth : nil)
        .onChange(of: entries.map(\.id), initial: true) { _, ids in
          guard ids.contains(Self.gapId) else { return }
          proxy.scrollTo(Self.gapId, anchor: .center)
        }
      }
    }

    private func tab(_ thread: ConversationThread) -> some View {
      let state = Attention.state(of: thread)
      let title = thread.title.isEmpty ? "Untitled" : thread.title
      return Button {
        Task { await model.openThread(id: thread.id, from: .tab) }
      } label: {
        HStack(spacing: LLA.Space.xs) {
          ThreadMark(state: state, animated: false, tiny: true)
          Text(title)
            .font(LLAFont.small)
            .foregroundStyle(LLA.Color.muted)
            .lineLimit(1)
            .frame(maxWidth: Self.titleMax, alignment: .leading)
        }
        // The strip's height is the tabs' own, so the whole 44 pt row is the tab's to tap.
        .padding(.vertical, LLA.Space.s)
        .frame(minHeight: LLA.Metrics.control)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .contextMenu {
        Button("Open", systemImage: "arrow.up.forward.square") {
          Task { await model.openThread(id: thread.id, from: .tab) }
        }
        Button("Close tab", systemImage: "xmark.square") {
          Task { await model.closeTab(thread.id) }
        }
        Button("Close other tabs", systemImage: "square.on.square") {
          Task { await model.closeOtherTabs(keeping: thread.id) }
        }
      }
      .accessibilityLabel(title)
      .accessibilityValue(state.spokenLabel)
      .accessibilityIdentifier("tab-\(thread.id)")
    }

    /// Where the thread on screen sits: a 1 by 14 pt hairline.
    private var gap: some View {
      Rectangle()
        .fill(LLA.Color.rule)
        .frame(width: 1, height: 14)
        .accessibilityHidden(true)
    }
  }
#endif
