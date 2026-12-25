import SwiftUI
import WorkspaceProtocol

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The row under a composer on the iPad and the phone (the new-thread composer spec, "Inside a
/// thread"): where the thread starts on the leading side; its permission, then its runtime · model,
/// on the trailing side. Each is plain muted words with no chevron that take the raised fill and ink
/// on hover (the thread list and environments design, "Starting a thread"), the runtime led by its
/// ghosted mark; no chips, icons, or colour (LLA). The permission and runtime are system menus. The
/// place opens a "Start in" sheet, which the row opens itself.
///
/// For a new thread every menu is live and acts on the draft. For a thread the place is shown but
/// fixed (muted, no hover), and the permission and model change what its next turn uses
/// (`setThreadRuntime`), the model limited to the thread's own connection; a B4 thread, whose route
/// decides both, shows neither. The items each menu lists are `PickerMenus`.
struct ComposerPickerRow: View {
  enum Source {
    case draft(NewThreadDraft)
    case thread(ConversationThread)
  }

  @Bindable var model: WorkspaceModel
  let source: Source
  /// Opens the place palette. No Mac view passes it since D-298 (the Mac draws
  /// `ComposerSummaryLine`); the phone shows its own sheet.
  var openPlaces: () -> Void = {}
  @Environment(\.dynamicTypeSize) private var typeSize
  #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showingPlaces = false
  #endif

  init(model: WorkspaceModel, _ source: Source, openPlaces: @escaping () -> Void = {}) {
    self.model = model
    self.source = source
    self.openPlaces = openPlaces
  }

  var body: some View {
    Group {
      if typeSize.isAccessibilitySize {
        // One picker a line, so none is cut to a sliver or pushed past the edge.
        VStack(alignment: .leading, spacing: 0) {
          place
          permissionMenu
          runtimeMenu
        }
      } else {
        HStack(alignment: .center, spacing: 2) {
          // The place gives way first, but keeps enough to show its name's ends.
          place.keepsWidth(Self.placeFloor)
          Spacer(minLength: LLA.Space.s)
          // Room goes to the permission first, then the runtime, so at the narrowest window the place
          // truncates first and the runtime's label (a long connection label and model id) next.
          permissionMenu.layoutPriority(2)
          runtimeMenu.layoutPriority(1)
        }
      }
    }
    .foregroundStyle(LLA.Color.muted)
    #if os(iOS)
      .font(LLAFont.small)
      // Row and label padding together match the field's inner text inset.
      .padding(.horizontal, ComposerField<EmptyView>.textLeading - PickerLabel.horizontalInset)
      .placeSheet(for: source, isPresented: $showingPlaces)
    #else
      // 12 pt on the Mac, the design's size for these words.
      .font(LLAFont.caption)
      .padding(.horizontal, LLA.Space.xs)
    #endif
  }

  /// The least the place keeps when the row is short of room (a shorter name keeps its own width).
  static let placeFloor: CGFloat = 88

  /// What the source has chosen, and the menus' items.
  private var menus: ComposerPickerMenu { ComposerPickerMenu(model: model, source) }

  /// The phone's compact width shortens the runtime to its mark and the model's name.
  private var compact: Bool {
    #if os(iOS)
      sizeClass == .compact
    #else
      false
    #endif
  }

  // MARK: Environment · folder

  @ViewBuilder private var place: some View {
    switch source {
    case .draft(let draft):
      // A folderless agent can be the only runtime here. Keep a path back to managed projects.
      let text = draft.isRemoteB4 ? "No folder" : placeText(draft)
      Button {
        #if os(iOS)
          showingPlaces = true
        #else
          openPlaces()
        #endif
      } label: {
        // A new choice fades up into the label.
        PickerLabel(text: text, swaps: true)
      }
      .buttonStyle(.plain)
      .quietPicker()
      .animation(.easeOut(duration: 0.18), value: text)
      .accessibilityLabel("Environment")
      .accessibilityValue(text)
      .accessibilityIdentifier("picker-place")
    case .thread(let thread):
      PickerLabel(text: placeText(thread))
        .accessibilityLabel("Environment")
        .accessibilityValue(placeText(thread))
        .accessibilityIdentifier("picker-place")
    }
  }

  /// The draft's place; the line's words (`ComposerSummary`) are the same.
  func placeText(_ draft: NewThreadDraft) -> String {
    ComposerSummary.placeText(draft)
  }

  /// A thread's place; the line's words (`ComposerSummary`) are the same.
  func placeText(_ thread: ConversationThread) -> String {
    ComposerSummary.placeText(thread, in: model)
  }

  // MARK: Permissions

  @ViewBuilder private var permissionMenu: some View {
    if let kind = menus.connection?.kind, kind.usesHarnessControls {
      let text = menus.permissionText
      Menu {
        menus.permissionItems
      } label: {
        PickerLabel(text: text)
      }
      .pickerMenu()
      .quietPicker()
      .accessibilityLabel("Permissions")
      .accessibilityValue(text)
      .accessibilityIdentifier("picker-permission")
    }
  }

  // MARK: Runtime · model

  @ViewBuilder private var runtimeMenu: some View {
    if menus.hasRuntimeMenu {
      let label = menus.runtimeLabel
      Menu {
        menus.runtimeItems
      } label: {
        PickerLabel(mark: menus.connection?.kind, text: compact ? label.short : label.full)
      }
      .pickerMenu()
      .quietPicker()
      .accessibilityLabel(menus.runtimeTitle)
      .accessibilityValue(label.full)
      .accessibilityIdentifier("picker-runtime")
    }
  }

  static func folderName(_ path: String) -> String {
    let name = URL(fileURLWithPath: path).lastPathComponent
    return name.isEmpty ? path : name
  }

  static func modelName(_ id: String?, in connection: Connection) -> String {
    guard let id else { return RuntimeOptions.defaultModelLabel }
    return connection.models?.first { $0.id == id }?.label ?? id
  }
}

/// The picker row's three menus as content for one `Menu` (the iPhone's glass ＋, D-288): the place,
/// named as the row names it, then the permission and the runtime · model as submenus, each titled as
/// the row's accessibility label and carrying its choice as a subtitle. A thread's place is shown but fixed; a draft's calls
/// `openPlaces` (the phone's "Start in" sheet, which the caller hosts with `placeSheet`, since a sheet
/// cannot hang off a menu's item). Also the row's own source of what is chosen and what each menu lists.
struct ComposerPickerMenu: View {
  @Bindable var model: WorkspaceModel
  let source: ComposerPickerRow.Source
  var openPlaces: () -> Void = {}

  init(model: WorkspaceModel, _ source: ComposerPickerRow.Source, openPlaces: @escaping () -> Void = {}) {
    self.model = model
    self.source = source
    self.openPlaces = openPlaces
  }

  var body: some View {
    place
    if let kind = connection?.kind, kind.usesHarnessControls {
      Menu {
        permissionItems
      } label: {
        Text("Permissions")
        Text(permissionText)
      }
      .accessibilityIdentifier("menu-permission")
    }
    if hasRuntimeMenu {
      Menu {
        runtimeItems
      } label: {
        Text(runtimeTitle)
        Text(runtimeLabel.full)
      }
      .accessibilityIdentifier("menu-runtime")
    }
  }

  /// The place in its own words, as the row shows it: a draft's opens the "Start in" sheet, a thread's
  /// is shown but fixed. One title, no subtitle: a button's subtitle did not always draw in the menu.
  /// VoiceOver reads it as the row's place does, "Environment, <place>": in one label, since a menu
  /// item drops an accessibility value.
  @ViewBuilder private var place: some View {
    switch source {
    case .draft(let draft):
      let text = draft.isRemoteB4 ? "No folder" : ComposerSummary.placeText(draft)
      Button(text) { openPlaces() }
        .accessibilityLabel("Environment, \(text)")
        .accessibilityIdentifier("menu-place")
    case .thread(let thread):
      let text = ComposerSummary.placeText(thread, in: model)
      Button(text) {}
        .disabled(true)
        .accessibilityLabel("Environment, \(text)")
        .accessibilityIdentifier("menu-place")
    }
  }

  // MARK: What the source has chosen

  /// The connection the permission and runtime menus speak for.
  var connection: Connection? {
    switch source {
    case .draft(let draft): draft.connection
    case .thread(let thread): model.connection(id: thread.connectionId)
    }
  }

  private var chosenModel: String? {
    switch source {
    case .draft(let draft): draft.model
    case .thread(let thread): thread.model
    }
  }

  private var chosenPermission: String? {
    switch source {
    case .draft(let draft): draft.permission
    case .thread(let thread): thread.permission
    }
  }

  private var isThread: Bool {
    if case .thread = source { return true }
    return false
  }

  // MARK: Permissions

  /// The chosen permission's words.
  var permissionText: String {
    guard let kind = connection?.kind else { return RuntimeOptions.asConfiguredLabel }
    return RuntimeOptions.permissionLabel(chosenPermission, kind: kind)
  }

  /// The permission menu's items; none for B4, whose route decides.
  @ViewBuilder var permissionItems: some View {
    if let kind = connection?.kind {
      ForEach(PickerMenus.permissions(kind: kind, chosen: chosenPermission, forThread: isThread)) { item in
        choice(item.title, selected: item.selected) { choosePermission(item.value) }
      }
    }
  }

  private func choosePermission(_ id: String?) {
    switch source {
    case .draft(let draft): draft.selectPermission(id)
    case .thread(let thread):
      guard let id, thread.permission != id else { return }
      Task { await model.setThreadRuntime(threadId: thread.id, model: nil, permission: id) }
    }
  }

  // MARK: Runtime · model

  /// A draft offers runtimes when it has any; a thread offers its own connection's models, and a B4
  /// thread, whose route decides, none.
  var hasRuntimeMenu: Bool {
    switch source {
    case .draft(let draft): !draft.connections.isEmpty
    case .thread: connection?.kind.usesHarnessControls == true
    }
  }

  /// "Runtime and model" for a draft, "Model" for a thread (only its model changes).
  var runtimeTitle: String { isThread ? "Model" : "Runtime and model" }

  /// "Claude Code · Sonnet" in full; "Sonnet" short, beside the mark. A B4 agent by its route's name.
  var runtimeLabel: (full: String, short: String) {
    guard let connection else { return ("Runtime", "Runtime") }
    let full = ComposerSummary.runtimeText(connection, model: chosenModel, in: model)
    if !connection.kind.usesHarnessControls { return (full, full) }
    return (full, ComposerPickerRow.modelName(chosenModel, in: connection))
  }

  /// The runtime menu's items: for a draft every runtime it offers, for a thread its connection's models.
  @ViewBuilder var runtimeItems: some View {
    switch source {
    case .draft(let draft):
      draftRuntimeItems(draft)
    case .thread(let thread):
      if let connection {
        Section {
          modelItems(connection, chosen: thread.model, isChosenConnection: true, choose: chooseModel)
        } header: {
          MenuTitle(title: connection.label, kind: connection.kind)
        }
      }
    }
  }

  /// One group per Codex or Claude connection (Claude Code first, then Codex), then this environment's
  /// local B4 agents, then on the Mac the remote ones. Built from what the draft offers, so no item is
  /// one `selectRuntime` would ignore.
  @ViewBuilder private func draftRuntimeItems(_ draft: NewThreadDraft) -> some View {
    let sections = PickerMenus.runtimeSections(draft.connections)
    ForEach(sections.harness) { connection in
      let selected = draft.connectionId == connection.id
      Section {
        modelItems(connection, chosen: selected ? draft.model : nil, isChosenConnection: selected) {
          chosen in
          draft.selectRuntime(connectionId: connection.id, model: chosen)
        }
      } header: {
        MenuTitle(title: connection.label, kind: connection.kind)
      }
    }
    agentSections(draft)
  }

  /// This environment's local B4 agents, then the remote ones, each group under its heading.
  @ViewBuilder private func agentSections(_ draft: NewThreadDraft) -> some View {
    let providers = providerChoices
    if !providers.local.isEmpty {
      Section {
        agentItems(providers.local, draft)
      } header: {
        MenuTitle(
          title: draft.environment.map { "B4 agents in \($0.displayName)" } ?? "B4 agents", kind: .b4)
      }
    }
    if !providers.remote.isEmpty {
      Section {
        agentItems(providers.remote, draft)
      } header: {
        MenuTitle(title: "Remote B4", kind: .b4)
      }
    }
  }

  private func agentItems(_ agents: [PickerChoice], _ draft: NewThreadDraft) -> some View {
    ForEach(agents) { agent in
      choice(agent.title, selected: agent.selected) { draft.selectProvider(connectionId: agent.id) }
    }
  }

  // MARK: Provider

  /// The provider's own menu: a draft's Claude Code and Codex connections by their marks, then its B4
  /// agents under the runtime menu's headings. None for a thread, whose provider is fixed.
  @ViewBuilder var providerItems: some View {
    if case .draft(let draft) = source {
      Section {
        ForEach(providerChoices.harness) { item in
          Toggle(isOn: isOn(item.selected) { draft.selectProvider(connectionId: item.id) }) {
            if let kind = draft.connections.first(where: { $0.id == item.id })?.kind {
              MenuTitle(title: item.title, kind: kind)
            } else {
              Text(item.title)
            }
          }
        }
      }
      agentSections(draft)
    }
  }

  /// What `providerItems` lists: a B4 agent by its route's name, as `startLabel` gives it.
  var providerChoices: (harness: [PickerChoice], local: [PickerChoice], remote: [PickerChoice]) {
    guard case .draft(let draft) = source else { return ([], [], []) }
    let offered = draft.connections
    let named = { (agents: [PickerChoice]) in
      agents.map { item in
        var item = item
        if let agent = offered.first(where: { $0.id == item.id }) {
          item.title = model.startLabel(for: agent)
        }
        return item
      }
    }
    let providers = PickerMenus.providers(offered, chosen: draft.connectionId)
    return (providers.harness, named(providers.local), named(providers.remote))
  }

  // MARK: Model

  /// The model's own menu: the chosen connection's models only.
  @ViewBuilder var modelItems: some View {
    ForEach(modelChoices) { item in
      choice(item.title, selected: item.selected) { chooseModel(item.value) }
    }
  }

  /// What `modelItems` lists. With no provider's name beside it, "Default" reads "Default model".
  var modelChoices: [PickerChoice] {
    guard let connection else { return [] }
    return PickerMenus.models(
      connection, chosen: chosenModel, isChosenConnection: true, forThread: isThread
    ).map { item in
      var item = item
      if item.value == nil { item.title = ComposerChoices.defaultModel }
      return item
    }
  }

  /// A model of the chosen connection; nil is its default, which a thread cannot go back to.
  private func chooseModel(_ id: String?) {
    switch source {
    case .draft(let draft):
      guard let connection else { return }
      draft.selectRuntime(connectionId: connection.id, model: id)
    case .thread(let thread):
      guard let id, id != thread.model else { return }
      Task { await model.setThreadRuntime(threadId: thread.id, model: id, permission: nil) }
    }
  }

  private func modelItems(
    _ connection: Connection, chosen: String?, isChosenConnection: Bool,
    choose: @escaping (String?) -> Void
  ) -> some View {
    let items = PickerMenus.models(
      connection, chosen: chosen, isChosenConnection: isChosenConnection, forThread: isThread)
    return ForEach(items) { item in
      choice(item.title, selected: item.selected) { choose(item.value) }
    }
  }

  /// A menu item with a checkmark while it is the current choice. Choosing the current one again
  /// changes nothing.
  private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Toggle(title, isOn: isOn(selected, action: action))
  }

  private func isOn(_ selected: Bool, action: @escaping () -> Void) -> Binding<Bool> {
    Binding(get: { selected }, set: { _ in action() })
  }
}

#if os(iOS)
  extension View {
    /// The phone's "Start in" sheet for a draft's place, open while `isPresented`. A start accepted
    /// while the sheet is up (a retry, a lookup) opens the thread: the sheet goes.
    func placeSheet(for source: ComposerPickerRow.Source, isPresented: Binding<Bool>) -> some View {
      let finished: Bool =
        if case .draft(let draft) = source { draft.finished } else { false }
      return
        self
        .sheet(isPresented: isPresented) {
          if case .draft(let draft) = source { PlaceSheet(draft: draft) }
        }
        .onChange(of: finished) { _, finished in if finished { isPresented.wrappedValue = false } }
    }
  }
#endif

/// A picker's face: the runtime's mark when there is one, and the choice in one line. No chevron:
/// the hover fill says it opens.
private struct PickerLabel: View {
  static let horizontalInset = LLA.Space.s
  var mark: ConnectionKind? = nil
  let text: String
  /// A changed text fades up in place of the old one (the place, after a choice).
  var swaps = false

  var body: some View {
    HStack(spacing: 6) {
      if let mark { RuntimeMark(kind: mark, height: 12) }
      if swaps {
        Text(text).lineLimit(1).truncationMode(.middle)
          .id(text)
          .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 4)), removal: .opacity))
      } else {
        Text(text).lineLimit(1).truncationMode(.middle)
      }
    }
    .padding(.horizontal, Self.horizontalInset)
    .padding(.vertical, LLA.Space.xs)
    // The phone's target reaches 44 pt without making the row that tall.
    #if os(iOS)
      .contentShape(Rectangle().inset(by: -LLA.Space.s))
    #else
      .contentShape(Rectangle())
    #endif
  }
}

/// A menu group's header, or a provider's item: the label after its runtime's mark. A system menu draws only
/// images, so the mark is rendered once per runtime into a template image the menu tints.
private struct MenuTitle: View {
  let title: String
  let kind: ConnectionKind
  @Environment(\.displayScale) private var displayScale

  var body: some View {
    Label {
      Text(title)
    } icon: {
      MenuMark.image(kind, scale: displayScale)
    }
  }
}

@MainActor private enum MenuMark {
  private struct Key: Hashable {
    var kind: ConnectionKind
    var scale: CGFloat
  }

  private static var cache: [Key: Image] = [:]

  static func image(_ kind: ConnectionKind, scale: CGFloat) -> Image {
    let key = Key(kind: kind, scale: scale)
    if let image = cache[key] { return image }
    let renderer = ImageRenderer(content: RuntimeMark(kind: kind, height: 14))
    renderer.scale = scale
    #if os(macOS)
      let rendered = renderer.nsImage ?? NSImage()
      rendered.isTemplate = true
      let image = Image(nsImage: rendered)
    #else
      let image = Image(uiImage: renderer.uiImage ?? UIImage()).renderingMode(.template)
    #endif
    cache[key] = image
    return image
  }
}

extension View {
  /// A system menu whose face is the label as drawn, with no button chrome or indicator.
  fileprivate func pickerMenu() -> some View {
    menuIndicator(.hidden).buttonStyle(.plain)
  }

  /// A live picker's hover: the raised fill and ink text while the pointer is over it.
  fileprivate func quietPicker() -> some View {
    modifier(QuietPicker())
  }

  /// However narrow its container, this view keeps its ideal width up to `floor`: a stack short of
  /// room can cut it that far and no further, and a view narrower than `floor` is never widened.
  func keepsWidth(_ floor: CGFloat) -> some View {
    KeepsWidth(floor: floor) { self }
  }
}

private struct QuietPicker: ViewModifier {
  @State private var hovering = false

  func body(content: Content) -> some View {
    content
      .foregroundStyle(hovering ? LLA.Color.ink : LLA.Color.muted)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(hovering ? LLA.Color.surfaceRaised : .clear)
      )
      .onHover { hovering = $0 }
  }
}

/// `keepsWidth(_:)`'s layout: one subview, offered at least `min(ideal, floor)` of width.
private struct KeepsWidth: Layout {
  var floor: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let view = subviews.first else { return .zero }
    let least = min(view.sizeThatFits(.unspecified).width, floor)
    var offered = proposal
    if let width = offered.width { offered.width = max(width, least) }
    let size = view.sizeThatFits(offered)
    return CGSize(width: max(size.width, least), height: size.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(
      at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
  }
}

// MARK: - What the menus list

/// One menu item: its title, what choosing it selects, and whether it is the current choice.
struct PickerChoice: Equatable, Identifiable {
  var title: String
  var value: String?
  var selected: Bool
  var id: String { value ?? "" }
}

/// The picker row's menus as lists, apart from the views that draw them.
enum PickerMenus {
  /// A runtime's permissions. "As configured" (nil) comes first for a new thread always, and for a
  /// thread only while it has no override: Codex keeps a `turn/start` override "for this turn and
  /// subsequent turns" and has no way to clear it, and Claude follows the same rule. A thread's own
  /// choice is listed even when the runtime no longer offers it. None for B4, whose route decides.
  static func permissions(kind: ConnectionKind, chosen: String?, forThread: Bool) -> [PickerChoice] {
    guard kind.usesHarnessControls else { return [] }
    var items: [PickerChoice] = []
    if !forThread || chosen == nil {
      items.append(PickerChoice(title: RuntimeOptions.asConfiguredLabel, value: nil, selected: chosen == nil))
    }
    let options = RuntimeOptions.permissions(for: kind)
    items += options.map { PickerChoice(title: $0.label, value: $0.id, selected: chosen == $0.id) }
    if let chosen, !options.contains(where: { $0.id == chosen }) {
      items.append(PickerChoice(title: chosen, value: chosen, selected: true))
    }
    return items
  }

  /// A connection's models. "Default" (nil) comes first for a new thread always, for every connection,
  /// and for a thread only while it has no override (the rule above). The chosen model is listed even
  /// when the connection's catalog lacks it, by its id. Only `isChosenConnection` has a checked item.
  /// None for B4, which has no model.
  static func models(
    _ connection: Connection, chosen: String?, isChosenConnection: Bool, forThread: Bool
  ) -> [PickerChoice] {
    guard connection.kind.usesHarnessControls else { return [] }
    let chosen = isChosenConnection ? chosen : nil
    var items: [PickerChoice] = []
    if !forThread || chosen == nil {
      items.append(
        PickerChoice(
          title: RuntimeOptions.defaultModelLabel, value: nil, selected: isChosenConnection && chosen == nil))
    }
    let catalog = connection.models ?? []
    items += catalog.map {
      PickerChoice(title: $0.label, value: $0.id, selected: isChosenConnection && chosen == $0.id)
    }
    if let chosen, !catalog.contains(where: { $0.id == chosen }) {
      items.append(PickerChoice(title: chosen, value: chosen, selected: true))
    }
    return items
  }

  /// The runtime menu's groups, from what a draft offers: Claude Code connections, then Codex (one
  /// group each), then local B4 agents, then remote B4 (which only the Mac offers).
  static func runtimeSections(
    _ offered: [Connection]
  ) -> (harness: [Connection], local: [Connection], remote: [Connection]) {
    (
      offered.filter { $0.kind == .claude } + offered.filter { $0.kind == .codex },
      offered.filter { !$0.kind.usesHarnessControls && $0.b4Mode != .remote },
      offered.filter { !$0.kind.usesHarnessControls && $0.b4Mode == .remote }
    )
  }

  /// The provider menu's groups: `runtimeSections` as choices of a connection, by its id and label.
  static func providers(
    _ offered: [Connection], chosen: String?
  ) -> (harness: [PickerChoice], local: [PickerChoice], remote: [PickerChoice]) {
    let choices = { (connections: [Connection]) in
      connections.map { PickerChoice(title: $0.label, value: $0.id, selected: $0.id == chosen) }
    }
    let sections = runtimeSections(offered)
    return (choices(sections.harness), choices(sections.local), choices(sections.remote))
  }
}
