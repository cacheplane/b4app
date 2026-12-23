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
/// group shows its roll-up at the trailing edge: the roll-up's mark, which never pulses, and its time.
/// Given no roll-up it shows its most urgent thread's mark, acknowledged (not pulsing) only when every
/// thread in that state is.
struct EnvironmentHeading: View {
  @Bindable var model: WorkspaceModel
  let group: ListLayout.Group
  let isCollapsed: Bool
  /// The roll-up (`SidebarLayout`): while collapsed, its thread's mark, and that thread's time before it
  /// when it needs the owner, in place of the group's most urgent mark. `ThreadListView` passes none.
  var rollup: SidebarLayout.Rollup? = nil
  let toggle: () -> Void
  @Environment(\.sidebarMetrics) private var metrics
  /// What the text has grown by; 1 on the Mac.
  @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
  #if os(macOS)
    @State private var hovering = false
  #endif

  /// Between one group's last row and the next heading.
  static let groupGap: CGFloat = LLA.Space.s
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
          Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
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
    .accessibilityValue(Self.accessibilityValue(isCollapsed: isCollapsed, mostUrgent: group.mostUrgent))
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
        Button("New thread here", systemImage: "square.and.pencil") { openNewThread() }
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

  /// The heading's trailing edge: the roll-up while collapsed and given one, else `mark`.
  @ViewBuilder private var trailing: some View {
    if isCollapsed, let rollup {
      HStack(spacing: LLA.Space.s) {
        if rollup.needsOwner {
          // The time is relative, so it is read again every minute, as the rows' are.
          TimelineView(.periodic(from: .now, by: 60)) { _ in
            if let time = SidebarTime.text(for: rollup.thread, now: model.now()) {
              ListTime(text: time, ink: true)
            }
          }
        }
        ThreadMark(state: rollup.state, acknowledged: true)
      }
    } else {
      mark
    }
  }

  /// A collapsed group's most urgent mark; quiet, or an expanded group, draws nothing and keeps the
  /// box's place.
  private var mark: some View {
    let state = isCollapsed ? group.mostUrgent ?? .quiet : .quiet
    let acknowledged = group.threads.allSatisfy { model.state(of: $0) != state || model.isAcknowledged($0) }
    return ThreadMark(state: state, acknowledged: acknowledged)
  }

  private func openNewThread() {
    Task { await model.openNewThread(in: group) }
  }

  #if os(macOS)
    /// New thread here, then (for an environment, not "No folder") edit, as in the design's mockup; each 28
    /// by 28, the last centred on the marks' column (the mark's 12 pt box ends 8 pt inside the heading).
    private var hoverButtons: some View {
      HStack(spacing: 0) {
        hoverButton(
          "square.and.pencil", label: Self.newThreadTitle(group), id: "environment-new-thread",
          disabledReason: model.newThreadEntryReason, action: openNewThread)
        if let id = group.environmentId {
          hoverButton("slider.horizontal.3", label: Self.editTitle(group), id: "environment-edit") {
            model.openEnvironmentForm(id: id)
          }
        }
        // The marks' column stays the mark's when no enabled button takes it.
        if !takesMarkColumn { Color.clear.frame(width: TopBarButton.side, height: TopBarButton.side) }
      }
      .padding(.trailing, ThreadRow.contentInset + LLA.Metrics.mark / 2 - TopBarButton.side / 2)
    }

    private func hoverButton(
      _ symbol: String, label: String, id: String, disabledReason: String? = nil,
      action: @escaping () -> Void
    ) -> some View {
      Button(action: action) {
        Image(systemName: symbol)
          .foregroundStyle(LLA.Color.ink)
          .frame(width: TopBarButton.side, height: TopBarButton.side)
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
