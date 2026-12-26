import SwiftUI
import WorkspaceProtocol

/// The collapsed "By environment" groups' ids (`ListLayout.Group.id`), kept as one comma-joined string
/// in `@SceneStorage` (per device and window, never synced; decision 13).
enum CollapsedEnvironments {
  static func parse(_ raw: String) -> Set<String> {
    Set(raw.split(separator: ",").map(String.init))
  }

  static func encode(_ ids: Set<String>) -> String { ids.sorted().joined(separator: ",") }
}

/// A "By environment" group's heading (decision 9), at the environment's `sidebarMetrics`: the name in
/// medium, muted, with no count and no rule. Activating it collapses or expands the group. A chevron after
/// the name says which: always on the phone; on the Mac under the pointer, where the name turns ink too
/// and a new-thread button takes the mark's column. On the phone a long press offers "New thread here".
/// Either opens the composer in the group's environment, or with no folder under "No folder". A collapsed
/// group shows its roll-up at the trailing edge: the roll-up's mark, which never pulses, and on the phone
/// its time. Without one (every thread in it is quiet) it shows no mark.
struct EnvironmentHeading: View {
  @Bindable var model: WorkspaceModel
  let group: ListLayout.Group
  let isCollapsed: Bool
  /// The roll-up (`SidebarLayout`): while collapsed, its thread's mark, and where rows show times that
  /// thread's before it when it needs the owner.
  let rollup: SidebarLayout.Rollup?
  let toggle: () -> Void
  @Environment(\.sidebarMetrics) private var metrics
  /// What the text has grown by; 1 on the Mac.
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
  #if os(macOS)
    @State private var hovering = false
  #endif

  static let height = SidebarMetrics.current.headingHeight

  static func newThreadTitle(_ group: ListLayout.Group) -> String { "New thread in \(group.title)" }
  static func editTitle(_ group: ListLayout.Group) -> String { "Edit \(group.title)" }

  /// "expanded", or "collapsed" and the spoken label of the group's most urgent state; an all-quiet
  /// group draws no mark (the quiet mark is hidden from VoiceOver), so it is "collapsed" alone.
  static func accessibilityValue(isCollapsed: Bool, mostUrgent: ThreadState?) -> String {
    guard isCollapsed else { return "expanded" }
    let mark = mostUrgent.flatMap { $0 == .quiet ? nil : $0.spokenLabel }
    return ["collapsed", mark].compactMap { $0 }.joined(separator: ", ")
  }

  /// Whether the hover buttons put an enabled button in the marks' column, hiding the mark: the edit
  /// button (an environment's last), or "No folder"'s new-thread button while new thread is allowed.
  /// A disabled new-thread button moves left of the column instead, so the mark stays.
  static func hoverTakesMarkColumn(hasEditButton: Bool, newThreadEnabled: Bool) -> Bool {
    hasEditButton || newThreadEnabled
  }

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: metrics.chevronGap) {
        Text(group.title)
          .font(LLAFont.sans(metrics.headingSize, weight: .medium))
          .foregroundStyle(highlighted ? LLA.Color.ink : LLA.Color.muted)
          .lineLimit(1)
        if highlighted || metrics.chevronStays {
          Image(systemName: (isCollapsed ? Glyph.disclosureClosed : .disclosureOpen).symbol)
            .font(.system(size: 9 * scale, weight: .semibold))
            .foregroundStyle(highlighted ? LLA.Color.ink : LLA.Color.muted)
        }
        Spacer(minLength: LLA.Space.s)
        trailing.opacity(highlighted && takesMarkColumn ? 0 : 1)
      }
      .padding(.horizontal, metrics.contentInset)
      .frame(minHeight: metrics.headingHeight)
      // As a row's: the phone's inset is inside the button, the Mac's reach outside it.
      .padding(.horizontal, max(metrics.fillPadding, 0))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    #if os(macOS)
      .overlay(alignment: .trailing) { if hovering { hoverButtons } }
      .onHover { hovering = $0 }
    #endif
    .padding(.horizontal, min(metrics.fillPadding, 0))
    .accessibilityLabel(group.title)
    .accessibilityValue(Self.accessibilityValue(isCollapsed: isCollapsed, mostUrgent: rollup?.state))
    .accessibilityIdentifier("environment-header")
    #if os(macOS)
      // The hover buttons are out of reach of VoiceOver and the keyboard; the heading offers the same.
      .accessibilityAction(named: Self.newThreadTitle(group)) { openNewThread() }
      .accessibilityActions {
        if let id = group.environmentId {
          Button(Self.editTitle(group)) { model.openEnvironmentForm(id: id) }
        }
      }
    #else
      .contextMenu {
        Button("New thread here", systemImage: Glyph.newThread.symbol) { openNewThread() }
        .disabled(model.newThreadEntryReason != nil)
      }
    #endif
  }

  /// The pointer is over the heading (the Mac only).
  private var highlighted: Bool {
    #if os(macOS)
      hovering
    #else
      false
    #endif
  }

  private var takesMarkColumn: Bool {
    Self.hoverTakesMarkColumn(
      hasEditButton: group.environmentId != nil, newThreadEnabled: model.newThreadEntryReason == nil)
  }

  /// The heading's trailing edge: the roll-up while collapsed and given one, else the mark's empty place.
  @ViewBuilder private var trailing: some View {
    if isCollapsed, let rollup {
      HStack(spacing: LLA.Space.s) {
        if metrics.showsTime, rollup.needsOwner {
          // The time is relative, so it is read again every minute, as the rows' are.
          TimelineView(.periodic(from: .now, by: 60)) { _ in
            if let time = SidebarTime.text(for: rollup.thread, now: model.now()) {
              ListTime(text: time, ink: true)
            }
          }
        }
        TrailingMark(state: rollup.state)
      }
    } else {
      ThreadMark(state: .quiet)
    }
  }

  private func openNewThread() {
    Task { await model.openNewThread(in: group) }
  }

  #if os(macOS)
    /// What a symbol's image leaves empty after its ink, to half a point for the two the heading draws.
    private static let glyphBearing: CGFloat = 1

    /// New thread here, then (for an environment, not "No folder") edit; each 28 by 28, its glyph ending
    /// `contentInset` before its side does, so the last one's ends on the margin, where the marks do, and
    /// its target at the heading's own edge.
    private var hoverButtons: some View {
      HStack(spacing: 0) {
        hoverButton(
          .newThread, label: Self.newThreadTitle(group), id: "environment-new-thread",
          disabledReason: model.newThreadEntryReason, action: openNewThread)
        if let id = group.environmentId {
          hoverButton(.editEnvironment, label: Self.editTitle(group), id: "environment-edit") {
            model.openEnvironmentForm(id: id)
          }
        }
        // The marks' column stays the mark's when no enabled button takes it.
        if !takesMarkColumn { Color.clear.frame(width: TopBarButton.side, height: TopBarButton.side) }
      }
    }

    private func hoverButton(
      _ glyph: Glyph, label: String, id: String, disabledReason: String? = nil,
      action: @escaping () -> Void
    ) -> some View {
      Button(action: action) {
        Image(systemName: glyph.symbol)
          .foregroundStyle(LLA.Color.ink)
          .padding(.trailing, metrics.contentInset - Self.glyphBearing)
          .frame(width: TopBarButton.side, height: TopBarButton.side, alignment: .trailing)
          .contentShape(Rectangle())
      }
      .buttonStyle(.borderless)
      .disabled(disabledReason != nil)
      .help(disabledReason ?? label)
      .accessibilityLabel(label)
      .accessibilityIdentifier(id)
    }
  #endif
}
