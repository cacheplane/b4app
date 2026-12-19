#if os(iOS)
  import SwiftUI
  import UIKit
  import WorkspaceProtocol

  /// The selected thread expands under native glass. Scrolling browses the open threads,
  /// tapping or paging selects one. A hidden question leads the strip, which disappears while writing.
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

    /// Apply the cap before the individual tabs read their scaled metrics.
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

    var body: some View {
      let threads = Dictionary(model.threads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      let current = model.tabs.onScreen ? model.tabs.current : nil
      let alerts = current.map { model.stripAlerts(threadId: $0) } ?? []
      let entries = model.tabs.stripEntries.filter { threads[$0.id] != nil }
      let selection = model.tabs.onScreen ? model.tabDestination ?? current : nil
      if !hidden, ThreadTabs.showsStrip(entries: entries, alerts: alerts.count) {
        let tabs = entries.compactMap { threads[$0.id].map(TabLabel.init) }
        TabTrack(model: model, tabs: tabs, selection: selection, alerts: alerts, topPadding: topPadding)
          .equatable()
      }
    }
  }

  private struct TabLabel: Identifiable, Equatable {
    let id: String
    let title: String
    let state: ThreadState

    init(_ thread: ConversationThread) {
      id = thread.id
      title = thread.title.isEmpty ? "Untitled" : thread.title
      state = Attention.state(of: thread)
    }
  }

  /// The glass has already moved by the time the live thread changes.
  /// Skip rebuilding the track and all its menus for an identical presentation.
  private struct TabTrack: View, Equatable {
    let model: WorkspaceModel
    let tabs: [TabLabel]
    let selection: String?
    let alerts: [StripAlert]
    let topPadding: CGFloat

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.model === rhs.model && lhs.selection == rhs.selection && lhs.tabs == rhs.tabs
        && lhs.alerts == rhs.alerts && lhs.topPadding == rhs.topPadding
    }

    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrolledUnder = ScrolledUnder()
    private static let fade: CGFloat = 18

    private struct ScrolledUnder: Equatable {
      var leading = false
      var trailing = false
    }

    private var motion: Animation? { reduceMotion ? nil : .smooth(duration: 0.3) }

    var body: some View {
      track
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabs")
        .accessibilityIdentifier("tab-strip")
        .padding(.top, topPadding)
        .padding(.bottom, 5)
    }

    private var track: some View {
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 3) {
            ForEach(alerts) { alert in
              alertCapsule(alert).id("alert-\(alert.id)")
            }
            ForEach(tabs) { label in
              ThreadTabButton(model: model, label: label, active: selection == label.id, glass: glass)
                .equatable()
            }
          }
          // One continuous surface, with geometry supplied by the selected button.
          // Never morph the title itself or rebuild the glass as selection changes.
          .background {
            if let selection, tabs.contains(where: { $0.id == selection }) {
              Color.clear
                .glassEffect(.regular.interactive(), in: .capsule)
                .matchedGeometryEffect(id: "selection", in: glass, isSource: false)
                .allowsHitTesting(false)
            }
          }
          .animation(motion, value: selection)
          .padding(.horizontal, Self.fade)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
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
        // Follow selection changes and late listings (a notification can beat its synced row).
        .onChange(of: selection) { _, id in
          guard let id else { return }
          withAnimation(motion) { proxy.scrollTo(id, anchor: .center) }
        }
        // A notification for the current thread can arrive after browsing away from its tab.
        .onChange(of: model.detailRequest) {
          guard let selection, model.pendingThreadOpen == nil || model.pendingThreadOpen == selection else {
            return
          }
          withAnimation(motion) { proxy.scrollTo(selection, anchor: .center) }
        }
        .onChange(of: alerts.map(\.id)) { _, ids in
          withAnimation(motion) {
            if let first = ids.first {
              proxy.scrollTo("alert-\(first)", anchor: .leading)
            } else if let selection {
              proxy.scrollTo(selection, anchor: .center)
            }
          }
        }
        .onChange(of: tabs.map(\.id), initial: true) { _, ids in
          guard let selection, ids.contains(selection) else { return }
          proxy.scrollTo(selection, anchor: .center)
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

    /// An alert of the thread on screen: an accent capsule whose tap shows what it stands for.
    private func alertCapsule(_ alert: StripAlert) -> some View {
      Button {
        if alert.id == "question", model.tabDestination == nil, let id = model.tabs.current {
          model.showQuestionCard(threadId: id)
        }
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

  private struct ThreadTabButton: View, Equatable {
    let model: WorkspaceModel
    let label: TabLabel
    let active: Bool
    let glass: Namespace.ID

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.model === rhs.model && lhs.label == rhs.label && lhs.active == rhs.active && lhs.glass == rhs.glass
    }

    private func activate(_ id: String) {
      if model.tabs.onScreen {
        model.requestTab(id)
      } else {
        // The new-thread composer also has a strip, but no pager to settle.
        Task { await model.openThread(id: id, from: .tab) }
      }
    }

    var body: some View {
      let state = label.state
      let title = label.title
      Button {
        guard !active else { return }
        activate(label.id)
      } label: {
        TabFace(title: title, state: state, active: active)
          .equatable()
          .geometryGroup()
          .background {
            if active {
              Color.clear.matchedGeometryEffect(id: "selection", in: glass)
            }
          }
          .frame(minHeight: LLA.Metrics.control)
          .contentShape(Rectangle())
          .contentShape(.contextMenuPreview, Capsule())
      }
      .buttonStyle(.plain)
      .contextMenu {
        Button("Open", systemImage: "arrow.up.forward.square") {
          activate(label.id)
        }
        Button("Close tab", systemImage: "xmark.square") {
          Task { await model.closeTab(label.id) }
        }
        Button("Close other tabs", systemImage: "square.on.square") {
          Task { await model.closeOtherTabs(keeping: label.id) }
        }
      }
      .accessibilityLabel(title)
      .accessibilityValue(state.spokenLabel)
      .accessibilityAddTraits(active ? .isSelected : [])
      .accessibilityHint("Switches to this tab")
      // VoiceOver's actions rotor: the long press's menu without the long press.
      .accessibilityAction(named: "Close tab") { Task { await model.closeTab(label.id) } }
      .accessibilityAction(named: "Close other tabs") {
        Task { await model.closeOtherTabs(keeping: label.id) }
      }
      .accessibilityIdentifier(active ? "tab-current" : "tab-\(label.id)")
    }

  }

  /// Keep the model and button actions outside the label. Selecting another tab
  /// only changes the two faces that trade places under the glass.
  private struct TabFace: View, Equatable {
    let title: String
    let state: ThreadState
    let active: Bool
    @ScaledMetric(relativeTo: .footnote) private var compactWidth: CGFloat = 96
    @ScaledMetric(relativeTo: .footnote) private var selectedWidth: CGFloat = 164
    @ScaledMetric(relativeTo: .footnote) private var pillHeight: CGFloat = 35

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.active == rhs.active && lhs.state == rhs.state && lhs.title == rhs.title
    }

    var body: some View {
      HStack(spacing: 5) {
        if state != .quiet {
          ThreadMark(state: state, animated: false, tiny: true)
        }
        TabTitle(title: title)
          .opacity(active ? 1 : 0.8)
      }
      .padding(.horizontal, 8)
      .frame(
        minWidth: active ? 150 : 80, maxWidth: active ? max(150, selectedWidth) : max(80, compactWidth)
      )
      .frame(height: max(35, pillHeight))
    }
  }

  /// Keep one line of glyphs as its available width changes. The mask belongs
  /// to the label's layer, so glass and text never cross-fade together.
  private struct TabTitle: UIViewRepresentable {
    let title: String
    @ScaledMetric(relativeTo: .footnote) private var size: CGFloat = 13

    func makeUIView(context: Context) -> Label {
      let label = Label()
      label.lineBreakMode = .byClipping
      label.fade.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
      label.isUserInteractionEnabled = false
      return label
    }

    func updateUIView(_ label: Label, context: Context) {
      label.text = title
      label.font = .systemFont(ofSize: size)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Label, context: Context) -> CGSize? {
      let ideal = uiView.intrinsicContentSize
      return CGSize(width: min(proposal.width ?? .infinity, ceil(ideal.width)), height: ideal.height)
    }

    final class Label: UILabel {
      let fade = CAGradientLayer()

      override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, intrinsicContentSize.width > bounds.width else {
          layer.mask = nil
          return
        }
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        fade.startPoint = CGPoint(x: rtl ? 1 : 0, y: 0.5)
        fade.endPoint = CGPoint(x: rtl ? 0 : 1, y: 0.5)
        fade.locations = [0, NSNumber(value: Double(max(0, 1 - 10 / bounds.width))), 1]
        if layer.mask !== fade { layer.mask = fade }
        CATransaction.commit()
      }
    }
  }
#endif
