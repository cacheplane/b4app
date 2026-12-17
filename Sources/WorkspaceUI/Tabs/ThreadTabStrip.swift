#if os(iOS)
  import SwiftUI
  import WorkspaceProtocol

  /// The iPhone's tabs under the composer (D-288, amended by the Codex async questions design): one
  /// glass track, scrolling sideways, of the open threads, each its state mark and title, muted. The
  /// thread on screen is a filled ink pill in its place, so the owner sees where they are, and the track
  /// scrolls to keep it in view (none is current in the new-thread composer). The open thread's alerts
  /// (a hidden question card) lead the track as accent capsules; a tap on one shows what it stands for.
  /// A tap on a tab moves to it; a long press offers Open, Close tab and Close other tabs. No counts on
  /// tabs or close buttons. Shown with any tab or alert in it (in a thread, the current tab alone is
  /// enough); hidden while the keyboard is up (`hidden`). A tab whose thread is not listed yet (still
  /// settling) is left out.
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
    /// The current tab's title cap, 40% of a tab's: its title is already in the navigation bar above, and
    /// at the largest text a full-width pill pushed the tab beside it out of the strip.
    @ScaledMetric(relativeTo: .subheadline) private var currentTitleMax: CGFloat = 64
    /// The track's room at each end, growing with the strip's height so a tab at either end stays
    /// clear of the capsule's rounded ends.
    @ScaledMetric(relativeTo: .subheadline) private var endInset: CGFloat = LLA.Space.m
    /// Which ends have tabs scrolled under them: those ends fade, so a tab cut by the strip's end
    /// reads as scrolled, not clipped.
    @State private var scrolledUnder = ScrolledUnder()
    private static let gapId = "tab-gap"
    private static let trackId = "tab-track"
    /// How far in from an end its fade runs.
    private static let fade: CGFloat = 32

    private struct ScrolledUnder: Equatable {
      var leading = false
      var trailing = false
    }

    private enum Entry: Identifiable {
      case alert(StripAlert)
      case tab(ConversationThread)
      case current(ConversationThread)

      var id: String {
        switch self {
        case .alert(let alert): "alert-\(alert.id)"
        case .tab(let thread): "tab-\(thread.id)"
        case .current: CappedTabStrip.gapId
        }
      }
    }

    /// The open thread's alerts, then the listed tabs in order, the one on screen marked current.
    private var entries: [Entry] {
      let threads = Dictionary(model.threads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      var entries: [Entry] = []
      let tabs = model.tabs.stripEntries
      for entry in tabs {
        if case .current(let id) = entry {
          entries += model.stripAlerts(threadId: id).map(Entry.alert)
        }
      }
      for entry in tabs {
        switch entry {
        case .tab(let id): if let thread = threads[id] { entries.append(.tab(thread)) }
        case .current(let id): if let thread = threads[id] { entries.append(.current(thread)) }
        }
      }
      return entries
    }

    /// Nothing at all when not shown, so the composer's stack keeps no room or spacing for it.
    var body: some View {
      let entries = self.entries
      if !hidden, !entries.isEmpty {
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
              case .alert(let alert): alertCapsule(alert)
              case .tab(let thread): tab(thread)
              case .current(let thread): currentTab(thread)
              }
            }
          }
          .padding(.horizontal, max(endInset, LLA.Space.m))
          .id(Self.trackId)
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
          // The current tab last: the track's very end, its inset included, so the pill is clear of the
          // trailing fade and the tab beside it shows whole.
          if ids.last == Self.gapId {
            proxy.scrollTo(Self.trackId, anchor: .trailing)
          } else {
            proxy.scrollTo(Self.gapId, anchor: .center)
          }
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

    /// The thread on screen: its mark and title on a filled ink pill. A tap does nothing; it is here.
    private func currentTab(_ thread: ConversationThread) -> some View {
      let state = Attention.state(of: thread)
      let title = thread.title.isEmpty ? "Untitled" : thread.title
      return HStack(spacing: LLA.Space.xs) {
        ThreadMark(state: state, animated: false, tiny: true)
        Text(title)
          .font(LLAFont.smallStrong)
          .foregroundStyle(LLA.Color.bg)
          .lineLimit(1)
          .frame(maxWidth: currentTitleMax, alignment: .leading)
      }
      .padding(.horizontal, LLA.Space.m)
      .padding(.vertical, LLA.Space.xs)
      .background(Capsule().fill(LLA.Color.ink))
      .padding(.vertical, LLA.Space.xs)
      .frame(minHeight: LLA.Metrics.control)
      .padding(.horizontal, LLA.Space.xs)
      .accessibilityElement(children: .combine)
      .accessibilityLabel(title)
      .accessibilityValue(state.spokenLabel)
      .accessibilityAddTraits(.isSelected)
      .accessibilityIdentifier("tab-current")
    }

    /// An alert of the thread on screen: an accent capsule whose tap shows what it stands for.
    private func alertCapsule(_ alert: StripAlert) -> some View {
      Button {
        if alert.id == "question", let id = model.tabs.current { model.showQuestionCard(threadId: id) }
      } label: {
        HStack(spacing: LLA.Space.xs) {
          Image(systemName: "questionmark.circle.fill").accessibilityHidden(true)
          Text(alert.text).font(LLAFont.smallStrong).lineLimit(1)
        }
        .foregroundStyle(LLA.Color.bg)
        .padding(.horizontal, LLA.Space.m)
        .padding(.vertical, LLA.Space.xs)
        .background(Capsule().fill(LLA.Color.accent))
        .padding(.vertical, LLA.Space.xs)
        .frame(minHeight: LLA.Metrics.control)
        .contentShape(Rectangle())
        .padding(.horizontal, LLA.Space.xs)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Codex asked \(alert.text.lowercased()), show")
      .accessibilityIdentifier("tab-alert-\(alert.id)")
    }
  }
#endif
