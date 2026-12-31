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
  /// Skip rebuilding the track and all its tabs for an identical presentation.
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
    /// An alert's glyph is as large as its words.
    @ScaledMetric(relativeTo: .subheadline) private var alertGlyph = LLAFont.scale.small
    /// Read only by the faces, the glass and the timer, so a wake during a switch rebuilds no tab.
    @State private var attention = TabStripAttention()
    private static let fade: CGFloat = 18

    /// The tabs that need the owner: one joining them brings the strip back into focus.
    private var needing: Set<String> {
      Set(tabs.filter { [.approve, .reply].contains($0.state) }.map(\.id)).union(
        alerts.map { "alert-\($0.id)" })
    }

    private struct ScrolledUnder: Equatable {
      var leading = false
      var trailing = false
    }

    private var motion: Animation? { reduceMotion ? nil : .smooth(duration: 0.3) }

    var body: some View {
      track
        .environment(attention)
        .background { RestTimer(attention: attention) }
        .onChange(of: selection) { attention.wake(reduceMotion) }
        .onChange(of: needing) { old, new in
          if !new.isSubset(of: old) { attention.wake(reduceMotion) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabs")
        .accessibilityIdentifier("tab-strip")
        .padding(.top, topPadding)
        .padding(.bottom, 5)
        // Behind the padded strip, so its whole area counts as the strip.
        .background {
          TouchWatch(attention: attention) { [attention, reduceMotion] touch in
            attention.touched(touch, reduceMotion)
          }
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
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
                .modifier(Recedes(active: selection == label.id))
            }
          }
          // One continuous surface, with geometry supplied by the selected button.
          // Never morph the title itself or rebuild the glass as selection changes.
          .background {
            if let selection, tabs.contains(where: { $0.id == selection }) {
              SelectionGlass()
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
          GlyphImage(.question, role: .controlOnFill(alertGlyph)).accessibilityHidden(true)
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

    @State private var lift = MenuLift()
    @Environment(TabStripAttention.self) private var attention

    /// The long press's menu.
    private var menu: [TouchMenuItem] {
      [
        TouchMenuItem(title: "Open", glyph: .openThread) { activate(label.id) },
        TouchMenuItem(title: "Close tab", glyph: .close) { Task { await model.closeTab(label.id) } },
        TouchMenuItem(title: "Close other tabs", glyph: .closeOtherTabs) {
          Task { await model.closeOtherTabs(keeping: label.id) }
        },
      ]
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
        let face = TabFace(title: title, state: state, active: active)
        face
          .equatable()
          .modifier(GivesWayToPicture(lift: lift))
          .background { TouchMenuAnchor(face: face, items: menu, lift: lift, menus: attention.menus) }
          .geometryGroup()
          .background {
            if active {
              Color.clear.matchedGeometryEffect(id: "selection", in: glass)
            }
          }
          .frame(minHeight: LLA.Metrics.control)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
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

  /// The strip's focus (`TabStripFocus`) for the views that draw it. The faces and the glass read it
  /// from the environment, so coming into focus or going to rest re-evaluates only them.
  @MainActor @Observable private final class TabStripAttention {
    private(set) var focus = TabStripFocus()
    /// The strip's area, which knows what lies over it.
    @ObservationIgnored weak var field: TouchWatch.Field?
    /// The tabs' long-press menus.
    @ObservationIgnored let menus = TouchMenus()

    /// Increase Contrast keeps the strip in focus: nothing there dims.
    func isFocused(_ contrast: ColorSchemeContrast) -> Bool { focus.isFocused || contrast == .increased }

    func wake(_ reduceMotion: Bool) {
      withAnimation(Self.waking(reduceMotion)) { focus.wake() }
    }

    func touched(_ touch: StripTouch, _ reduceMotion: Bool) {
      switch touch {
      case .held: withAnimation(Self.waking(reduceMotion)) { focus.hold() }
      case .released: withAnimation(Self.waking(reduceMotion)) { focus.release() }
      case .elsewhere:
        guard focus.isFocused, !menus.isUp else { return }
        withAnimation(reduceMotion ? .linear(duration: 0.15) : .easeOut(duration: 0.25)) { focus.turnAway() }
      }
    }

    func rest(after interaction: Int, _ reduceMotion: Bool) {
      withAnimation(reduceMotion ? .linear(duration: 0.2) : .easeInOut(duration: 0.6)) {
        focus.rest(after: interaction)
      }
    }

    /// Quick, so the strip is bright by the time a finger that came down on it moves.
    private static func waking(_ reduceMotion: Bool) -> Animation {
      reduceMotion ? .linear(duration: 0.15) : .easeOut(duration: 0.15)
    }
  }

  /// Sends the strip to rest when the linger after its last interaction runs out, and never under a tab's
  /// open menu, which stands over it and is still in use. The linger starts over until the menu is gone.
  private struct RestTimer: View {
    let attention: TabStripAttention
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
      let focus = attention.focus
      Color.clear
        .task(id: focus.interaction) {
          guard focus.waits else { return }
          repeat {
            do { try await Task.sleep(for: TabStripFocus.linger) } catch { return }
          } while attention.field?.isCovered == true || attention.menus.isUp
          attention.rest(after: focus.interaction, reduceMotion)
        }
        .accessibilityHidden(true)
    }
  }

  /// Dims a tab at rest, from outside its button, so a change of focus evaluates neither the button
  /// nor its label again.
  private struct Recedes: ViewModifier {
    let active: Bool
    @Environment(TabStripAttention.self) private var attention
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
      content.opacity(TabStripFocus.opacity(active: active, focused: attention.isFocused(contrast)))
    }
  }

  /// The glass under the selected tab. At rest it is gone, leaving the brighter title.
  private struct SelectionGlass: View {
    @Environment(TabStripAttention.self) private var attention
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
      Color.clear.glassEffect(
        attention.isFocused(contrast) ? .regular.interactive() : .identity, in: .capsule)
    }
  }

  /// Where a finger came down, for the strip's focus.
  private enum StripTouch {
    /// On the strip.
    case held
    /// The last finger that came down on the strip left it.
    case released
    /// A tap or a drag up or down anywhere else in the strip's window: the transcript, the composer,
    /// the bars. A sideways drag there is not reported.
    case elsewhere
  }

  /// Reports every finger that comes down on the app's own views in the strip's window, on the strip
  /// or off it. Its recogniser sits on the window and never recognises anything, so scrolling, taps
  /// and long presses there are untouched. A touch on what UIKit puts over the app (a tab's own
  /// long-press menu, a sheet) or in another window (the keyboard) says nothing.
  private struct TouchWatch: UIViewRepresentable {
    let attention: TabStripAttention
    let changed: (StripTouch) -> Void

    func makeUIView(context: Context) -> Field {
      let field = Field()
      field.isUserInteractionEnabled = false
      field.recognizer.cancelsTouchesInView = false
      field.recognizer.delaysTouchesBegan = false
      field.recognizer.delaysTouchesEnded = false
      field.recognizer.field = field
      field.recognizer.changed = changed
      attention.field = field
      return field
    }

    func updateUIView(_ field: Field, context: Context) {
      field.recognizer.changed = changed
    }

    /// The strip's own area. It moves its recogniser to whichever window holds it.
    final class Field: UIView {
      let recognizer = Recognizer()

      /// UIKit has put something over the strip, outside the app's own views: a tab's long-press menu, a
      /// sheet.
      var isCovered: Bool {
        guard let window, let root = window.rootViewController?.view else { return false }
        let middle = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: window)
        guard let top = window.hitTest(middle, with: nil), top !== window else { return false }
        return !top.isDescendant(of: root)
      }

      override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        recognizer.view?.removeGestureRecognizer(recognizer)
        newWindow?.addGestureRecognizer(recognizer)
      }
    }

    final class Recognizer: UIGestureRecognizer {
      weak var field: Field?
      var changed: ((StripTouch) -> Void)?
      private var tracking = false
      private var held = false
      /// The first finger, while it is off the strip and has not yet shown what it is.
      private var away: (touch: UITouch, start: CGPoint, reading: OffStripTouch)?

      /// Only the first finger of a touch says where the owner turned. On the strip it says so at
      /// once; off it, only once it is a tap or a drag up or down (`OffStripTouch`).
      override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard !tracking, let touch = touches.first, let field else { return }
        tracking = true
        guard let root = field.window?.rootViewController?.view, touch.view?.isDescendant(of: root) == true
        else { return }
        held = field.bounds.contains(touch.location(in: field))
        if held {
          changed?(.held)
        } else {
          away = (touch, touch.location(in: nil), OffStripTouch())
        }
      }

      override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard var reading = away, touches.contains(reading.touch) else { return }
        let point = reading.touch.location(in: nil)
        let turned = reading.reading.moved(dx: point.x - reading.start.x, dy: point.y - reading.start.y)
        away = reading.reading.isOpen ? reading : nil
        if turned { changed?(.elsewhere) }
      }

      override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if var reading = away, touches.contains(reading.touch) {
          away = nil
          if reading.reading.lifted() { changed?(.elsewhere) }
        }
        finish(touches, event)
      }

      /// A touch the system took away says nothing.
      override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if let reading = away, touches.contains(reading.touch) { away = nil }
        finish(touches, event)
      }

      /// The last finger left: fail, so UIKit resets the recogniser for the next touch.
      private func finish(_ touches: Set<UITouch>, _ event: UIEvent) {
        let left = event.touches(for: self)?.subtracting(touches) ?? []
        if left.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) { state = .failed }
      }

      override func reset() {
        super.reset()
        tracking = false
        away = nil
        guard held else { return }
        held = false
        changed?(.released)
      }

      override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
      override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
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
