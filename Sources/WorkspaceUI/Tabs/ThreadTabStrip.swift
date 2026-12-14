#if os(iOS)
  import SwiftUI
  import WorkspaceProtocol

  /// The iPhone's tabs under the composer (D-288): one glass track, scrolling sideways, of the open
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
    /// The strip's text grows no further than this: at the accessibility sizes the cluster above stops
    /// growing at 1.5 times (`ComposerField.scale`), and the strip stops at about the same.
    static let largestText = DynamicTypeSize.accessibility1

    init(model: WorkspaceModel, hidden: Bool = false, topPadding: CGFloat = 0) {
      self.model = model
      self.hidden = hidden
      self.topPadding = topPadding
    }

    /// The cap is set here, above the strip, so the strip's own scaled measurements (`titleMax`,
    /// `endInset`) read the capped size as its text does: set inside the strip's body, they read the
    /// system's size and grew to about three times while the text stopped.
    var body: some View {
      CappedTabStrip(model: model, hidden: hidden, topPadding: topPadding)
        .dynamicTypeSize(...Self.largestText)
    }
  }

  /// The strip itself, under `ThreadTabStrip`'s cap on its text size.
  private struct CappedTabStrip: View {
    let model: WorkspaceModel
    let hidden: Bool
    let topPadding: CGFloat
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The tabs' own width, so a short strip hugs its tabs and a long one scrolls.
    @State private var contentWidth: CGFloat = 0
    /// The most a tab's title takes before it truncates: 160 pt at the default size, growing with the
    /// titles' Dynamic Type.
    @ScaledMetric(relativeTo: .subheadline) private var titleMax: CGFloat = 160
    /// The track's room at each end, growing with the strip's height so a tab at either end stays
    /// clear of the capsule's rounded ends.
    @ScaledMetric(relativeTo: .subheadline) private var endInset: CGFloat = LLA.Space.m
    /// Which ends have tabs scrolled under them: those ends fade, so a tab cut by the strip's end
    /// reads as scrolled, not clipped.
    @State private var scrolledUnder = ScrolledUnder()
    private static let gapId = "tab-gap"
    /// How far in from an end its fade runs.
    private static let fade: CGFloat = 32

    private struct ScrolledUnder: Equatable {
      var leading = false
      var trailing = false
    }

    private enum Entry: Identifiable {
      case tab(ConversationThread)
      case gap

      var isTab: Bool { if case .tab = self { true } else { false } }

      var id: String {
        switch self {
        case .tab(let thread): "tab-\(thread.id)"
        case .gap: CappedTabStrip.gapId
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
          // Each entry carries `xs` on both sides (a tab for its lifted pill), so entries sit `m` apart.
          HStack(spacing: LLA.Space.m - 2 * LLA.Space.xs) {
            ForEach(entries) { entry in
              switch entry {
              case .tab(let thread): tab(thread)
              case .gap: gap
              }
            }
          }
          .padding(.horizontal, max(endInset, LLA.Space.m))
          .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { contentWidth = $0 }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(maxWidth: contentWidth > 0 ? contentWidth : nil)
        .onScrollGeometryChange(for: ScrolledUnder.self) { geometry in
          let offset = geometry.contentOffset.x + geometry.contentInsets.leading
          return ScrolledUnder(
            leading: offset > 1,
            trailing: offset + geometry.containerSize.width < geometry.contentSize.width - 1)
        } action: { _, new in
          scrolledUnder = new
        }
        .mask { edgeFade }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: scrolledUnder)
        // Tabs scrolled past an end go under the capsule's edge, not past it.
        .clipShape(.capsule)
        .onChange(of: entries.map(\.id), initial: true) { _, ids in
          guard ids.contains(Self.gapId) else { return }
          // The hairline last: the track's end, so the tab before it shows whole.
          proxy.scrollTo(Self.gapId, anchor: ids.last == Self.gapId ? .trailing : .center)
        }
      }
    }

    /// Opaque across the track, running out to clear at an end with tabs scrolled under it.
    private var edgeFade: some View {
      HStack(spacing: 0) {
        LinearGradient(
          colors: [.black.opacity(scrolledUnder.leading ? 0 : 1), .black],
          startPoint: .leading, endPoint: .trailing
        )
        .frame(width: Self.fade)
        Rectangle().fill(.black)
        LinearGradient(
          colors: [.black, .black.opacity(scrolledUnder.trailing ? 0 : 1)],
          startPoint: .leading, endPoint: .trailing
        )
        .frame(width: Self.fade)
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
            .frame(maxWidth: titleMax, alignment: .leading)
        }
        // The strip's height is the tabs' own, so the whole 44 pt row is the tab's to tap.
        .padding(.vertical, LLA.Space.s)
        .frame(minHeight: LLA.Metrics.control)
        .contentShape(Rectangle())
        // The long press lifts the tab as a pill, not its bare title.
        .padding(.horizontal, LLA.Space.xs)
        .contentShape(.contextMenuPreview, Capsule())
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
      .accessibilityHint("Switches to this tab")
      // VoiceOver's actions rotor: the long press's menu without the long press.
      .accessibilityAction(named: "Close tab") { Task { await model.closeTab(thread.id) } }
      .accessibilityAction(named: "Close other tabs") {
        Task { await model.closeOtherTabs(keeping: thread.id) }
      }
      .accessibilityIdentifier("tab-\(thread.id)")
    }

    /// Where the thread on screen sits: a 1 by 14 pt hairline.
    private var gap: some View {
      Rectangle()
        .fill(LLA.Color.rule)
        .frame(width: 1, height: 14)
        .padding(.horizontal, LLA.Space.xs)
        .accessibilityHidden(true)
    }
  }
#endif
