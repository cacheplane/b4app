import SwiftUI
import WorkspaceProtocol

// MARK: - Log out (sign-in plan, Task 12)

/// "Log out of <org name>?" (`pairing.html`, right): with work running, its message lists it and the
/// button is "Stop and log out"; without, the message is one neutral line and the button "Log out".
public struct LogOutConfirmation: Sendable, Equatable {
  public static let neutralMessage =
    "Logging out uploads what hasn't synced and keeps everything on this Mac for when you sign back in."
  public static let cancelTitle = "Cancel"

  public var orgName: String
  /// What the coordinator said is running; empty when nothing is, or it could not be asked.
  public var work: WorkspaceActiveWork.Result

  public init(orgName: String, work: WorkspaceActiveWork.Result?) {
    self.orgName = orgName
    self.work = work ?? WorkspaceActiveWork.Result(turns: [], servers: [])
  }

  /// Whether confirming sends `stopWork`. Remote runs count: the coordinator refuses a log-out while
  /// any turn is open, and leaves those running where they run.
  public var stopsWork: Bool { !work.turns.isEmpty || !work.servers.isEmpty }

  public var title: String { "Log out of \(orgName)?" }
  /// Whether anything on this Mac stops: remote runs alone keep going where they run.
  public var stopsLocalWork: Bool { !work.localTurns.isEmpty || !work.servers.isEmpty }
  public var confirmTitle: String { stopsLocalWork ? "Stop and log out" : "Log out" }
  /// The buttons, in order.
  public var buttons: [String] { [confirmTitle, Self.cancelTitle] }

  public var message: String {
    let turns = work.localTurns.count
    let servers = work.servers.count
    let remote = work.remoteTurns.count
    var running: [String] = []
    if turns > 0 { running.append(turns == 1 ? "1 turn is running" : "\(turns) turns are running") }
    if servers > 0 {
      running.append(servers == 1 ? "1 local server is up" : "\(servers) local servers are up")
    }
    let elsewhere =
      remote == 0
      ? nil
      : remote == 1
        ? "1 remote B4 run keeps going on its server."
        : "\(remote) remote B4 runs keep going on their servers."
    if running.isEmpty {
      return [elsewhere, Self.neutralMessage].compactMap { $0 }.joined(separator: " ")
    }
    let stops =
      "\(running.joined(separator: " and ")). Logging out stops them, uploads what hasn't synced, and keeps everything on this Mac for when you sign back in."
    return [stops, elsewhere].compactMap { $0 }.joined(separator: " ")
  }
}

extension WorkspaceModel {
  /// The profile menu's Log out on the Mac: ask what is running, then ask "Log out of <org name>?".
  /// What runs is read with a short wait; if it cannot be read the question is the plain one, and the
  /// coordinator's `work_running` brings the list back (`confirmLogOut`).
  public func requestLogOut() async {
    guard accountSource == .coordinator, !logOutInFlight else { return }
    logOutFailure = nil
    let work = await activeWork(timeout: .seconds(3))
    guard accountState == .signedIn else { return }
    logOutConfirmation = LogOutConfirmation(
      orgName: accountStatus?.account?.orgName ?? "your account", work: work)
  }

  /// "Stop and log out" or "Log out": the draft is saved first, then `account.logout` goes on its own
  /// connection (`logOut(stopWork:)`). Work that appeared since the question asks again, with the
  /// fresh list; any other refusal is one line in the sidebar.
  public func confirmLogOut(_ asked: LogOutConfirmation? = nil) async {
    guard let confirmation = asked ?? logOutConfirmation, !logOutInFlight else { return }
    logOutConfirmation = nil
    logOutInFlight = true
    defer { logOutInFlight = false }
    switch await logOut(stopWork: confirmation.stopsWork) {
    case .loggedOut:
      break
    case .workRunning(let work):
      logOutConfirmation = LogOutConfirmation(orgName: confirmation.orgName, work: work)
    case .failed(let line):
      logOutFailure = line
    }
  }

  public func cancelLogOut() { logOutConfirmation = nil }

  public func dismissLogOutFailure() { logOutFailure = nil }
}

/// Links the app opens in the default browser.
enum WorkspaceLinks {
  static let github = URL(string: "https://github.com/cacheplane/b4app")!
}

extension WorkspaceModel {
  /// The line under the account name in a few words: the coordinator link on the Mac. The phone has
  /// no coordinator: its threads are its own mirror, so once they are open the line follows its hub
  /// link. The error itself, when there is one, goes in the notice above the button.
  var linkStatusText: String {
    if relaysThroughHub {
      switch link {
      case .ready: return hubLinkPhase == .connected ? "Connected to the hub" : RelayCopy.connecting
      case .connecting: return "Connecting…"
      case .unavailable: return "Threads unavailable"
      }
    }
    switch link {
    case .ready: return "Coordinator connected"
    case .connecting: return "Connecting to coordinator…"
    case .unavailable: return "Coordinator unavailable"
    }
  }

  /// The connection whose allowance runs out first, on the Mac while its coordinator answers: a link in trouble
  /// is what its owner needs to hear of first.
  func usageWarning(now: Date) -> UsagePace.Warning? {
    guard link == .ready, !relaysThroughHub else { return nil }
    return UsagePace.soonest(connections, usage: usage, now: now)
  }

  /// The words under the account name on the Mac.
  func profileLine(now: Date) -> String { usageWarning(now: now)?.full ?? linkStatusText }
}

/// The account's notices (the coordinator is unreachable, the host's note, a failed log-out, a version
/// mismatch), each clamped to three lines (D-047). The Mac shows them above the profile button; the
/// iPhone above the list's "New thread" field. Draws `shown(in:)`, which the Mac's sidebar also watches
/// to hold its cards' answers (`SidebarList.Around`), so a new notice goes there.
struct AccountNotices: View {
  @Bindable var model: WorkspaceModel

  /// One notice as it is drawn: its words and its action's, which decide its height.
  struct Notice: Equatable, Identifiable {
    enum Kind: String {
      case link = "link-note"
      case host = "host-note"
      case hub = "hub-note"
      case logOutFailure = "logout-failure"
      case version = "version-note"
    }
    var kind: Kind
    var text: String
    var actionTitle: String?
    var id: String { kind.rawValue }
  }

  /// The notices drawn now, in order.
  static func shown(in model: WorkspaceModel) -> [Notice] {
    var notices: [Notice] = []
    if model.link == .unavailable {
      notices.append(
        Notice(
          kind: .link, text: "\(model.linkStatusText): \(model.linkMessage ?? "")", actionTitle: "Retry"))
    }
    if let note = model.hostNote {
      notices.append(Notice(kind: .host, text: note, actionTitle: model.hostActionTitle))
    }
    if let refusal = model.hubRefusal, model.link == .ready {
      notices.append(Notice(kind: .hub, text: HubRefusalCopy.footer(refusal)))
    }
    if let failure = model.logOutFailure {
      notices.append(Notice(kind: .logOutFailure, text: failure, actionTitle: "OK"))
    }
    if let mismatch = model.versionMismatch {
      notices.append(
        Notice(
          kind: .version, text: mismatch,
          actionTitle: model.restartCoordinator == nil ? nil : "Restart coordinator"))
    }
    return notices
  }

  var body: some View {
    ForEach(Self.shown(in: model)) { notice in
      NoticeLine(notice.text, id: notice.id, actionTitle: notice.actionTitle) { act(on: notice.kind) }
    }
  }

  private func act(on kind: Notice.Kind) {
    switch kind {
    case .link: model.connect()
    case .host: if let action = model.hostAction { Task { await action() } }
    case .hub: break
    case .logOutFailure: model.dismissLogOutFailure()
    case .version: if let restart = model.restartCoordinator { Task { await restart() } }
    }
  }
}

/// One muted line of a notice, clamped to three lines, with an optional link at its trailing end.
struct NoticeLine: View {
  let text: String
  let id: String
  var actionTitle: String?
  var action: () -> Void = {}

  init(_ text: String, id: String, actionTitle: String? = nil, action: @escaping () -> Void = {}) {
    self.text = text
    self.id = id
    self.actionTitle = actionTitle
    self.action = action
  }

  var body: some View {
    HStack(alignment: .top, spacing: LLA.Space.s) {
      Text(text).font(LLAFont.caption).foregroundStyle(LLA.Color.muted).lineLimit(3)
      Spacer(minLength: 0)
      if let actionTitle {
        Button(actionTitle, action: action).buttonStyle(.llaLink).font(LLAFont.caption).fixedSize()
      }
    }
    #if os(iOS)
      .padding(.horizontal, LLA.Metrics.margin)
    #else
      .padding(.horizontal, SidebarRow.sidebarPadding)
    #endif
    .padding(.top, 10)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(id)
  }
}

/// The account's initials in an ink circle (a person without an account), with the coordinator link's
/// status as a dot at its corner.
struct ProfileAvatar: View {
  @Bindable var model: WorkspaceModel
  let size: CGFloat

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      Circle().fill(LLA.Color.ink).frame(width: size, height: size)
        .overlay {
          if let account = model.account {
            Text(account.initials)
              .font(LLAFont.sans(fixed: size * 0.38, weight: .semibold)).foregroundStyle(LLA.Color.bg)
              .lineLimit(1).minimumScaleFactor(0.6)
          } else {
            GlyphImage(.person, role: .fitted(size * 0.45))
              .foregroundStyle(LLA.Color.bg)
          }
        }
      Circle().fill(statusColor).frame(width: size * 0.27, height: size * 0.27)
        .overlay(Circle().strokeBorder(LLA.Color.surface, lineWidth: 1.5))
        .offset(x: 1, y: 1)
    }
    .accessibilityHidden(true)
  }

  private var statusColor: Color {
    switch model.link {
    case .ready: return LLA.Color.ink
    case .connecting: return LLA.Color.muted
    case .unavailable: return LLA.Color.danger
    }
  }
}

/// One of the profile menu's items, shared by the Mac's panel and the iPhone's header menu.
struct ProfileMenuItem {
  var title: String
  var systemImage: Glyph
  var shortcut: String?
  var dividerBefore = false
  var choose: () -> Void

  /// Settings, GitHub, and Log out (while there is an account to log out of). `dismiss` closes the
  /// Mac's panel before an item acts; the iPhone's menu closes itself.
  @MainActor static func items(
    model: WorkspaceModel, openURL: OpenURLAction, dismiss: @escaping () -> Void,
    requestLogOut: @escaping () -> Void
  ) -> [ProfileMenuItem] {
    var items = [
      ProfileMenuItem(title: "Settings", systemImage: .settings, shortcut: shortcut("⌘,")) {
        dismiss()
        model.openSettings()
      },
      ProfileMenuItem(title: "GitHub", systemImage: .openElsewhere, shortcut: nil) {
        dismiss()
        openURL(WorkspaceLinks.github)
      },
    ]
    if model.canLogOut {
      items.append(
        ProfileMenuItem(
          title: "Log out", systemImage: .logOut, shortcut: nil,
          dividerBefore: true, choose: requestLogOut))
    }
    return items
  }

  private static func shortcut(_ text: String) -> String? {
    #if os(macOS)
      return text
    #else
      return nil
    #endif
  }
}

/// The profile menu's Log out, asked: the phone's host unlinks after a plain question
/// (`confirmingHostLogOut`); the Mac asks "Log out of <org name>?" with the work that would stop
/// (`WorkspaceModel.logOutConfirmation`).
struct ProfileLogOutAlerts: ViewModifier {
  @Bindable var model: WorkspaceModel
  @Binding var confirmingHostLogOut: Bool

  /// The phone's log-out (its host ends the session and empties the mirror).
  static let hostLogOutMessage =
    "This iPhone stops showing your threads until you sign in again. Nothing on your Mac changes."

  /// Log out chosen: the host's question, or the coordinator's, which first asks what is running.
  @MainActor static func begin(model: WorkspaceModel, confirmingHostLogOut: Binding<Bool>) {
    if model.accountSource == .host {
      confirmingHostLogOut.wrappedValue = true
    } else {
      Task { await model.requestLogOut() }
    }
  }

  func body(content: Content) -> some View {
    content
      .alert(
        "Log out of \(model.accountStatus?.account?.orgName ?? "the hub")?",
        isPresented: $confirmingHostLogOut
      ) {
        Button("Log out", role: .destructive) { Task { await model.logOut() } }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(Self.hostLogOutMessage)
      }
      .alert(
        model.logOutConfirmation?.title ?? "", isPresented: logOutBinding,
        presenting: model.logOutConfirmation
      ) { confirmation in
        Button(confirmation.confirmTitle, role: .destructive) {
          Task { await model.confirmLogOut(confirmation) }
        }
        Button(LogOutConfirmation.cancelTitle, role: .cancel) { model.cancelLogOut() }
      } message: { confirmation in
        Text(confirmation.message)
      }
  }

  private var logOutBinding: Binding<Bool> {
    Binding(
      get: { model.logOutConfirmation != nil },
      set: { if !$0 { model.cancelLogOut() } })
  }
}

#if os(iOS)
  /// The iPhone's profile menu, at the leading end of the list's header (new-thread composer spec,
  /// "The iPhone"): the avatar, and a native menu of the profile items.
  struct ProfileToolbarMenu: View {
    @Bindable var model: WorkspaceModel
    @State private var confirmingLogOut = false
    @Environment(\.openURL) private var openURL

    /// The avatar's size in the navigation bar, whose height does not follow the text size.
    static let avatarSize: CGFloat = 32

    var body: some View {
      let items = ProfileMenuItem.items(model: model, openURL: openURL, dismiss: {}) {
        ProfileLogOutAlerts.begin(model: model, confirmingHostLogOut: $confirmingLogOut)
      }
      Menu {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          if item.dividerBefore { Divider() }
          Button(item.title, systemImage: item.systemImage.symbol, action: item.choose)
        }
      } label: {
        ProfileAvatar(model: model, size: Self.avatarSize)
      }
      .accessibilityLabel(model.account?.name ?? "Not signed in")
      .accessibilityValue(model.linkStatusText)
      .accessibilityHint("Opens the profile menu")
      .accessibilityIdentifier("profile-button")
      .modifier(ProfileLogOutAlerts(model: model, confirmingHostLogOut: $confirmingLogOut))
    }
  }
#endif

#if os(macOS)
  /// The bottom of the Mac's sidebar: any notice, then the profile button, whose menu opens upward
  /// over the list. It sits outside the sidebar's scroll view, so every notice is clamped to three
  /// lines (D-047).
  struct SidebarFooter: View {
    @Bindable var model: WorkspaceModel
    @State private var hovering = false
    @State private var confirmingLogOut = false
    @State private var buttonHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The avatar follows the name's text size; 26 pt at the default size.
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 26

    /// Seconds between readings of a usage warning, which counts down and then goes.
    private let tick: TimeInterval

    init(model: WorkspaceModel, tick: TimeInterval = 60) {
      self.model = model
      self.tick = tick
    }

    var body: some View {
      VStack(spacing: 0) {
        Hairline()
        AccountNotices(model: model)
        profileButton
          // As a row does, the button's fill reaches past the margin its avatar and chevrons are on.
          .padding(.horizontal, SidebarRow.sidebarPadding - LLA.Space.s)
          .padding(.vertical, 6)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            buttonHeight = $0
          }
          .overlay(alignment: .bottom) {
            if model.showProfileMenu {
              ProfileMenuPanel(model: model, dismiss: { setMenu(open: false) }) {
                setMenu(open: false)
                ProfileLogOutAlerts.begin(model: model, confirmingHostLogOut: $confirmingLogOut)
              }
              // Its own height, not the button's: the overlay proposes the button's size.
              .fixedSize(horizontal: false, vertical: true)
              .padding(.horizontal, SidebarRow.sidebarPadding)
              // Bottom-aligned and lifted by the button's height: the panel's bottom edge sits 6 pt
              // above the button's top. (An alignment guide on the overlay was ignored.)
              .padding(.bottom, buttonHeight + 6)
              .transition(
                reduceMotion ? .identity : .opacity.combined(with: .offset(y: 6)))
            }
          }
      }
      .background(LLA.Color.surface)
      .modifier(ProfileLogOutAlerts(model: model, confirmingHostLogOut: $confirmingLogOut))
    }

    private func setMenu(open: Bool) {
      if open { Task { await model.refreshAccount() } }
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { model.showProfileMenu = open }
    }

    // MARK: The button

    /// What the chevrons' image leaves empty after their ink, to a quarter of a point.
    private static let chevronBearing: CGFloat = 1.5

    private var profileButton: some View {
      TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: tick)) { context in
        profileButton(now: context.date)
      }
    }

    @ViewBuilder private func line(now: Date) -> some View {
      if let warning = model.usageWarning(now: now) {
        UsageLine(warning: warning)
      } else {
        Text(model.linkStatusText).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
      }
    }

    private func profileButton(now: Date) -> some View {
      Button {
        setMenu(open: !model.showProfileMenu)
      } label: {
        HStack(spacing: LLA.Space.s) {
          ProfileAvatar(model: model, size: avatarSize)
          VStack(alignment: .leading, spacing: 1) {
            Text(model.account?.name ?? "Not signed in")
              .font(LLAFont.rowStrong).foregroundStyle(LLA.Color.ink).lineLimit(1)
            line(now: now).font(LLAFont.caption).foregroundStyle(LLA.Color.muted)
          }
          Spacer(minLength: 0)
          GlyphImage(.opensProfileMenu, role: .indicator).foregroundStyle(LLA.Color.muted)
            .padding(.trailing, -Self.chevronBearing)
        }
        .padding(.horizontal, LLA.Space.s)
        .padding(.vertical, 6)
        .frame(minHeight: LLA.Metrics.row)
        .background(
          RoundedRectangle(cornerRadius: LLA.Radius.input, style: .continuous)
            .fill(hovering || model.showProfileMenu ? LLA.Color.surfaceRaised : .clear)
        )
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hovering = $0 }
      .accessibilityLabel(model.account?.name ?? "Not signed in")
      .accessibilityValue(model.profileLine(now: now))
      .accessibilityHint("Opens the profile menu")
      .accessibilityIdentifier("profile-button")
    }
  }

  /// The warning by the owner's name. In a narrow sidebar the connection's name gives way, never the time.
  struct UsageLine: View {
    let warning: UsagePace.Warning
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      if typeSize.isAccessibilitySize {
        // Two lines, as the link's words have there.
        VStack(alignment: .leading, spacing: 0) {
          Text(warning.name).lineLimit(1)
          ViewThatFits(in: .horizontal) {
            Text("runs out \(warning.when)").lineLimit(1)
            Text(warning.left).lineLimit(1)
            Text(warning.left).lineLimit(1).minimumScaleFactor(0.4)
          }
        }
      } else {
        ViewThatFits(in: .horizontal) {
          Text(warning.full).lineLimit(1)
          Text(warning.short).lineLimit(1)
          HStack(spacing: 0) {
            Text(warning.name).lineLimit(1)
            Text(warning.rest).lineLimit(1).fixedSize()
          }
        }
      }
    }
  }

  /// The Mac's profile menu: the app's own panel rather than `Menu`, so it can open upward from the
  /// button at the button's width. Up, Down, and Return choose; Escape closes.
  struct ProfileMenuPanel: View {
    @Bindable var model: WorkspaceModel
    let dismiss: () -> Void
    let requestLogOut: () -> Void
    @State private var highlighted: Int?
    @FocusState private var focused: Bool
    @Environment(\.openURL) private var openURL

    init(model: WorkspaceModel, dismiss: @escaping () -> Void, requestLogOut: @escaping () -> Void = {}) {
      self.model = model
      self.dismiss = dismiss
      self.requestLogOut = requestLogOut
    }

    var body: some View {
      let items = ProfileMenuItem.items(
        model: model, openURL: openURL, dismiss: dismiss, requestLogOut: requestLogOut)
      VStack(alignment: .leading, spacing: 2) {
        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
          if item.dividerBefore { Hairline().padding(.vertical, LLA.Space.xs) }
          Button(action: item.choose) {
            SidebarRowLabel(
              title: item.title, systemImage: item.systemImage, trailing: item.shortcut,
              selected: highlighted == index)
          }
          .buttonStyle(.llaRow)
          .onHover { if $0 { highlighted = index } }
        }
      }
      .padding(6)
      .background(LLA.Color.bg, in: RoundedRectangle(cornerRadius: LLA.Radius.menu, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: LLA.Radius.menu, style: .continuous).strokeBorder(LLA.Color.rule)
      )
      .llaPopoverShadow()
      .focusable()
      .focusEffectDisabled()
      .focused($focused)
      .onAppear { focused = true }
      .onKeyPress(.escape) {
        dismiss()
        return .handled
      }
      .onKeyPress(.downArrow) {
        highlighted = ThreadSearch.step((highlighted ?? -1), by: 1, count: items.count)
        return .handled
      }
      .onKeyPress(.upArrow) {
        highlighted = ThreadSearch.step((highlighted ?? items.count), by: -1, count: items.count)
        return .handled
      }
      .onKeyPress(.return) {
        guard let highlighted, items.indices.contains(highlighted) else { return .ignored }
        items[highlighted].choose()
        return .handled
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("profile-menu")
    }
  }
#endif
