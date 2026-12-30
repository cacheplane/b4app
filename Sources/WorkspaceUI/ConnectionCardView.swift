import SwiftUI
import WorkspaceProtocol

/// The line under a connection's name: the plan and account, the try while checking, or the reason in
/// a few words when it needs you. Pure, so the copy is pinned by tests.
enum ConnectionSummary {
  static func usesCodexAPI(_ connection: Connection) -> Bool {
    connection.kind == .codex && connection.nativeScope == "apiKey"
  }

  static func subtitle(
    _ connection: Connection, reading: UsageReading?, check: ConnectionCheck?, now: Date = Date()
  ) -> String {
    if connection.kind == .agentProtocol { return connection.agentId ?? connection.label }
    if let check {
      return check.attempt > 1 ? "Checking… try \(check.attempt) of \(check.attempts)" : "Checking…"
    }
    let api = usesCodexAPI(connection)
    if let reason = reason(connection, blocked: !api && (reading.map { isBlocked($0, now: now) } ?? false)) {
      return reason
    }
    if api { return "OpenAI API billing" }
    if connection.kind == .b4 { return host(connection.target) ?? connection.target }
    let plan = reading?.planType.flatMap(planName)
    guard let account = connection.nativeScope, !account.isEmpty else { return plan ?? "Not signed in" }
    return [plan, account].compactMap { $0 }.joined(separator: " · ")
  }

  /// Why the status icon says "needs you", or nil when it does not.
  static func reason(_ connection: Connection, blocked: Bool) -> String? {
    switch connection.status {
    case .offline:
      return connection.kind == .b4 ? "Can't reach \(host(connection.target) ?? "the server")" : "Not running"
    case .incompatible:
      return connection.kind == .b4 ? "Not an agent route" : "Update needed"
    case .error:
      return "Unavailable"
    default:
      break
    }
    if [.required, .error].contains(connection.authStatus) { return "Sign-in needed" }
    if blocked { return "Usage limit reached" }
    return nil
  }

  /// Whether the plan still refuses use. A refusal ends when the window that ran out resets (Claude
  /// reports only during a turn, so the reading can outlive it); with no window at its cap, when the
  /// first window resets. Without a reset time it holds.
  static func isBlocked(_ reading: UsageReading, now: Date) -> Bool {
    guard reading.blocked else { return false }
    let windows = [reading.fiveHour, reading.weekly].compactMap { $0 }
    let capped = windows.filter { $0.usedPercent >= 100 }
    let resets = (capped.isEmpty ? windows : capped).compactMap { $0.resetsAt.flatMap(Timestamp.date(from:)) }
    guard !resets.isEmpty else { return true }
    return capped.isEmpty ? resets.min()! > now : resets.contains { $0 > now }
  }

  /// The two token figures' titles. The Mac counts them for its local day and week; read later (on
  /// the phone, or after midnight) they are named by that day and week rather than "Today".
  static func tokenTitles(_ totals: TokenTotals, now: Date, calendar: Calendar = .current) -> (String, String)
  {
    let current = UsageDay.local(now, calendar: calendar)
    let day = totals.day.flatMap { $0 == current.day ? nil : date($0, calendar) }
    let week = totals.weekStart.flatMap { $0 == current.weekStart ? nil : date($0, calendar) }
    var style = Date.FormatStyle(
      date: .omitted, time: .omitted, locale: calendar.locale ?? .current, calendar: calendar)
    style.timeZone = calendar.timeZone
    return (
      day.map { $0.formatted(style.weekday(.abbreviated).month(.abbreviated).day()) } ?? "Today",
      week.map { "Week of " + $0.formatted(style.month(.abbreviated).day()) } ?? "This week"
    )
  }

  private static func date(_ day: String, _ calendar: Calendar) -> Date? {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
  }

  /// The line in place of usage before a runtime has reported any.
  static func noUsage(_ kind: ConnectionKind) -> String {
    switch kind {
    case .codex: return "Usage unavailable"
    case .claude: return "Usage appears after the first turn"
    case .b4: return "Token use appears after the first turn"
    case .agentProtocol: return "Usage is not available"
    }
  }

  /// "localhost:3000" from "http://localhost:3000".
  static func host(_ target: String) -> String? {
    guard let url = URL(string: target), let host = url.host() else { return nil }
    return url.port.map { "\(host):\($0)" } ?? host
  }

  /// The plan as people say it: "promax" → "Pro Max". Codes without a common name are title-cased;
  /// "unknown" is no name at all.
  static func planName(_ raw: String) -> String? {
    let known = [
      "free": "Free", "go": "Go", "plus": "Plus", "pro": "Pro", "prolite": "Pro Lite", "promax": "Pro Max",
      "team": "Team", "business": "Business", "enterprise": "Enterprise", "edu": "Edu",
    ]
    if raw == "unknown" || raw.isEmpty { return nil }
    if let name = known[raw] { return name }
    return raw.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
  }

  /// The windows a reading has, in order (5-hour, then weekly), so a plan with one window shows it
  /// at the leading edge.
  static func windows(_ reading: UsageReading) -> [(title: String, window: UsageWindow)] {
    [("5-hour", reading.fiveHour), ("Weekly", reading.weekly)].compactMap { fallback, window in
      window.map { (UsageFormat.windowTitle($0.windowMinutes, fallback: fallback), $0) }
    }
  }
}

/// One connection (settings connections design, card option B): the mark, name, and one line of
/// detail, the status icon, a "…" menu on the Mac, and the plan's windows (Codex, Claude) or the tokens
/// used (B4) beneath.
struct ConnectionCardView: View {
  @Bindable var model: WorkspaceModel
  let connection: Connection
  let edit: () -> Void
  let remove: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .body) private var markSlot: CGFloat = 24

  private var usage: ConnectionUsage? {
    // A previous ChatGPT reading can still be in the phone mirror after a billing change.
    ConnectionSummary.usesCodexAPI(connection) ? nil : model.usage[connection.id]
  }
  private var check: ConnectionCheck? { model.checks[connection.id] }

  var body: some View {
    // The card ages with the clock: reset times count down and a refusal ends when its window resets.
    TimelineView(.periodic(from: .now, by: 30)) { context in
      let blocked = usage?.reading.map { ConnectionSummary.isBlocked($0, now: context.date) } ?? false
      LLACard(fill: .surface) {
        VStack(alignment: .leading, spacing: LLA.Space.m) {
          header(
            LLAStatus(connection: connection, checking: check != nil, blocked: blocked), blocked: blocked,
            now: context.date)
          details(now: context.date)
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("connection-\(connection.id)")
  }

  /// One row: the mark, the name over its detail, the status icon and menu. At accessibility sizes the
  /// name and detail take a row of their own under the mark and icon, so they wrap at words.
  @ViewBuilder private func header(_ status: LLAStatus, blocked: Bool, now: Date) -> some View {
    let subtitle = ConnectionSummary.subtitle(connection, reading: usage?.reading, check: check, now: now)
    let names = VStack(alignment: .leading, spacing: 2) {
      Text(connection.label).font(LLAFont.bodyStrong).foregroundStyle(LLA.Color.ink)
        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
      Text(subtitle)
        .font(connection.kind == .b4 && status == .ok ? LLAFont.codeSmall : LLAFont.small)
        .foregroundStyle(LLA.Color.muted)
        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
        .truncationMode(.middle)
    }
    let icons = HStack(spacing: LLA.Space.s) {
      LLAStatusIcon(
        status: status,
        detail: ConnectionSummary.reason(connection, blocked: blocked))
      if WorkspaceDevice.managesWorkspace && (connection.kind != .b4 || connection.canRemoveIndividually) {
        menu
      }
    }
    let mark = RuntimeMark(kind: connection.kind, height: 16).frame(width: markSlot, height: markSlot)
    if typeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: LLA.Space.s) {
        HStack(spacing: LLA.Space.s) {
          mark
          Spacer(minLength: LLA.Space.s)
          icons
        }
        names
      }
    } else {
      HStack(spacing: LLA.Space.s) {
        mark
        names
        Spacer(minLength: LLA.Space.s)
        icons
      }
    }
  }

  private var menu: some View {
    Menu {
      if connection.kind != .agentProtocol && connection.kind != .b4 {
        Button("Check") { Task { await model.checkConnection(id: connection.id) } }
      }
      if connection.kind != .b4 { Button("Edit…", action: edit) }
      if connection.kind == .codex || connection.kind == .claude, connection.authStatus != .authenticated {
        if ConnectionSummary.usesCodexAPI(connection) {
          Text("Check the API key login in Codex.")
        } else {
          Button(connection.kind == .codex ? "Sign in with ChatGPT…" : "Sign in to Claude…") {
            Task { await model.login(connectionId: connection.id) }
          }
        }
      }
      if connection.canRemoveIndividually {
        Divider()
        Button("Remove…", role: .destructive, action: remove)
      }
    } label: {
      GlyphImage(.more, role: .control)
        .foregroundStyle(LLA.Color.muted)
        .frame(width: LLA.Metrics.control, height: LLA.Metrics.control)
        .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel("Connection actions")
    .disabled(model.busy && check == nil)
  }

  @ViewBuilder private func details(now: Date) -> some View {
    if connection.kind == .agentProtocol {
      note(
        model.canUseProtocol(connection)
          ? (model.relaysThroughHub ? "Agent Protocol · Via Mac" : "Agent Protocol · Local conversations")
          : "Agent Protocol · Runtime disabled during rollout")
    } else if connection.kind == .b4 {
      note("Historical connection · Read-only")
      if let tokens = usage?.tokens {
        let titles = ConnectionSummary.tokenTitles(tokens, now: now)
        HStack(alignment: .top, spacing: LLA.Space.l) {
          figure(titles.0, tokens.today)
          figure(titles.1, tokens.week)
        }
      } else {
        note(ConnectionSummary.noUsage(.b4))
      }
    } else if ConnectionSummary.usesCodexAPI(connection) {
      note("API charges are separate from ChatGPT plans.")
    } else if let reading = usage?.reading, reading.fiveHour != nil || reading.weekly != nil {
      VStack(alignment: .leading, spacing: LLA.Space.s) {
        meters(reading, now: now)
        if connection.kind == .claude {
          note("\(UsageFormat.age(reading.observedAt, now: now)), from the last turn")
        }
      }
    } else {
      note(ConnectionSummary.noUsage(connection.kind))
    }
  }

  @ViewBuilder private func meters(_ reading: UsageReading, now: Date) -> some View {
    let layout =
      typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: LLA.Space.m))
      : AnyLayout(HStackLayout(alignment: .top, spacing: LLA.Space.l))
    let windows = ConnectionSummary.windows(reading)
    layout {
      Group {
        ForEach(windows, id: \.title) { shown in
          UsageMeter(
            title: shown.title, window: shown.window,
            pace: UsagePace.of(
              shown.window, observedAt: reading.observedAt,
              blocked: ConnectionSummary.isBlocked(reading, now: now), now: now),
            now: now)
        }
        // One window keeps the two-column grid, so its bar is as long as on a card with two.
        if windows.count == 1, !typeSize.isAccessibilitySize { Color.clear.frame(height: 0) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func figure(_ title: String, _ count: Int) -> some View {
    VStack(alignment: .leading, spacing: LLA.Space.xs) {
      Text(title).font(LLAFont.caption).foregroundStyle(LLA.Color.muted)
      HStack(alignment: .firstTextBaseline, spacing: LLA.Space.xs) {
        Text(UsageFormat.tokens(count)).font(LLAFont.title).monospacedDigit().foregroundStyle(LLA.Color.ink)
        Text("tokens").font(LLAFont.caption).foregroundStyle(LLA.Color.muted)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  private func note(_ text: String) -> some View {
    Text(text).font(LLAFont.caption).foregroundStyle(LLA.Color.muted)
  }
}
