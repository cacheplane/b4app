import Foundation
import WorkspaceProtocol

/// The one thing that is wrong with a thread, in plain words, and what fixes it. Pure: `CardProblemRow` only
/// draws it.
struct CardProblem: Equatable, Sendable {
  enum Kind: String, Equatable, Sendable {
    /// Nobody knows whether the latest turn is over.
    case lostContact
    case signedOut
    /// The thread's folder is not on the disk any more.
    case folder
    /// The runtime's session is gone, or the account is another one.
    case session
    case connection
    case readOnly
    /// Claude has to start again before it takes the message.
    case restart
    case other
  }

  enum Action: Equatable, Sendable {
    case checkAgain, moveOn, newThread, restartAndSend, dismiss
    case signIn(connectionId: String)
    case openConnections
    case remedy(Remediation.Action)
  }

  struct Button: Equatable, Sendable, Identifiable {
    var action: Action
    var label: String
    var id: String
    var weight: CardRequest.Button.Weight = .primary
  }

  struct Details: Equatable, Sendable {
    var code: String
    var text: String?
  }

  var kind: Kind
  var title: String
  var text: String? = nil
  /// Drawn as code.
  var path: String? = nil
  var buttons: [Button] = []
  /// The work, or the message, waits for the owner: the card's dark outline.
  var needsOwner = false
  /// The runtime's own words, behind Details.
  var details: Details? = nil
  /// It is about the turn in the card, and stands under the step it stopped in.
  var isOfTurn = false

  /// There is more to it than its title.
  var hasMore: Bool { text != nil || path != nil || !buttons.isEmpty || details != nil }

  /// "Codex is signed out. Sign in, then send a message to continue."
  var spoken: String { [title + ".", text ?? path].compactMap { $0 }.joined(separator: " ") }

  /// As it is said under `row`, whose words need not be said twice.
  func saysTitle(under row: String) -> Bool { row != title }

  /// What is known of the thread, beyond its rows.
  struct Facts: Equatable, Sendable {
    var connectionId = ""
    var kind: ConnectionKind? = .codex
    /// The connection's name.
    var label = "The agent"
    var authStatus: AuthStatus = .authenticated
    /// The thread is no longer the runtime's or the account's to go on with, in words.
    var continuity: String? = nil
    /// Why nothing can be sent, whatever is typed.
    var unavailable: String? = nil
    var canAbandon = true
    /// The last error's words, the error itself, and the turn that ended with it.
    var error: String? = nil
    var failure: WorkspaceError? = nil
    var remedy: Remediation? = nil
    var failedTurn: String? = nil
    /// The turn that has just ended, while its card stands still before it closes.
    var settling: String? = nil

    /// What the owner calls it, whatever the connection is named.
    var agent: String {
      switch kind {
      case .codex?: return "Codex"
      case .claude?: return "Claude"
      default: return label
      }
    }

    /// A conversation of a runtime the app no longer runs: it can be read, and nothing more.
    var isReadOnly: Bool { kind == .b4 && unavailable != nil }

    var isSignedOut: Bool {
      kind?.usesHarnessControls == true && (authStatus == .required || authStatus == .authenticating)
    }
  }

  /// The one to say. What the owner can answer goes before all but lost contact. So with a request in view
  /// (`isAsked`) there is only that, and an error: something the owner just did came to nothing. In a conversation
  /// that can only be read nothing can be answered or settled, so it says that and no more.
  static func of(_ detail: ThreadDetail, facts: Facts, isAsked: Bool = false) -> CardProblem? {
    if facts.isReadOnly, let words = facts.unavailable { return readOnly(words) }
    if let turn = WorkCard.turn(in: detail.turns), turn.status == .reconciling {
      return lostContact(facts, hasPlan: hasPlan(turn, in: detail))
    }
    if isAsked, facts.error == nil { return nil }
    return stopsMessages(detail, facts) ?? signedOut(detail, facts) ?? other(detail, facts)
  }

  /// The ended turn the card keeps: for a moment, one that has just ended; and one a button there can still
  /// fix, until that is no longer so or another message is sent.
  static func heldTurn(in detail: ThreadDetail, facts: Facts) -> String? {
    signedOutTurn(in: detail, facts: facts) ?? facts.settling
  }

  /// It failed for being signed out, and the connection still is.
  private static func signedOutTurn(in detail: ThreadDetail, facts: Facts) -> String? {
    guard facts.isSignedOut, let latest = detail.turns.last(where: { !DenseTranscript.isNeverSent($0) }),
      latest.id == detail.turns.last?.id, latest.status == .terminal, latest.outcome == .failed,
      cause(of: latest.id, in: detail) == .signedOut,
      // What keeps any message from going is said in its place, and the turn has its line.
      stopsMessages(detail, facts) == nil
    else { return nil }
    return latest.id
  }

  /// Whether the card says the last error, given what it says: else another place has to. A turn's own is its line's,
  /// or its card's.
  static func isErrorSaid(
    _ problem: CardProblem?, isAsked: Bool, in detail: ThreadDetail, facts: Facts
  ) -> Bool {
    if let id = facts.failedTurn, let turn = detail.turns.first(where: { $0.id == id }),
      // One that never left has a note, which does not say why, and one whose agents still work has no line yet.
      !DenseTranscript.isNeverSent(turn), turn.status != .terminal || !DenseTranscript.hasOpenWork(turn)
    {
      return true
    }
    switch problem?.kind {
    case .other?, .folder?, .restart?: return true
    case .signedOut?: return facts.failure?.code == .authRequired
    case .session?:
      return Remediation.coveredByContinuity(facts.failure, continuity: detail.thread.continuity)
    case .lostContact?, .connection?, .readOnly?: return false
    case nil: return !isAsked
    }
  }

  private static func cause(of turnId: String, in detail: ThreadDetail) -> TurnFailure? {
    detail.items.lazy.filter { $0.turnId == turnId }.compactMap(\.turnFailure).first
  }

  private static func hasPlan(_ turn: Turn, in detail: ThreadDetail) -> Bool {
    detail.items.contains { $0.turnId == turn.id && $0.type == TaskList.itemType }
  }

  private static func lostContact(_ facts: Facts, hasPlan: Bool) -> CardProblem {
    var buttons = [Button(action: .checkAgain, label: "Check again", id: "check-again")]
    if facts.canAbandon {
      buttons.append(Button(action: .moveOn, label: "Move on", id: "abandon", weight: .words))
    }
    let what = hasPlan ? "finished this step" : "finished"
    return CardProblem(
      kind: .lostContact, title: "Lost contact with \(facts.agent)",
      text: "It may have \(what), or still be running."
        + (facts.canAbandon ? " Move on to send a new message." : ""),
      buttons: buttons, needsOwner: true, isOfTurn: true)
  }

  private static let newThread = Button(action: .newThread, label: "New thread", id: "problem-new-thread")

  private static func reason(_ error: WorkspaceError?) -> String? {
    error?.details?["reason"]?.stringValue
  }

  /// What keeps any message from going.
  private static func stopsMessages(_ detail: ThreadDetail, _ facts: Facts) -> CardProblem? {
    if reason(facts.failure) == "folder_gone" {
      return CardProblem(
        kind: .folder, title: "This thread's folder is gone",
        path: (facts.failure?.details?["folder"]?.stringValue ?? detail.thread.context).map {
          ($0 as NSString).abbreviatingWithTildeInPath
        }, buttons: [newThread], needsOwner: true)
    }
    if let words = facts.continuity {
      return CardProblem(
        kind: .session, title: "Continuation is unavailable", text: words,
        buttons: [
          newThread, Button(action: .checkAgain, label: "Check again", id: "check-again", weight: .words),
        ])
    }
    if let words = facts.unavailable {
      let title = words.hasSuffix(".") ? String(words.dropLast()) : words
      return CardProblem(
        kind: .connection, title: title,
        buttons: [
          Button(
            action: .openConnections, label: "Open Connections", id: "problem-connections", weight: .quiet)
        ])
    }
    if reason(facts.failure) == "restart_required" { return restart(detail, facts) }
    return nil
  }

  private static func readOnly(_ words: String) -> CardProblem {
    CardProblem(kind: .readOnly, title: words.hasSuffix(".") ? String(words.dropLast()) : words)
  }

  private static func restart(_ detail: ThreadDetail, _ facts: Facts) -> CardProblem {
    func count(_ key: String) -> Int { facts.failure?.details?[key]?.numberValue.map { Int($0) } ?? 0 }
    let (agents, commands) = (count("agents"), count("commands"))
    let text: String
    if agents + commands == 0 {
      text = "The conversation carries on. Anything allowed for the session is asked again."
    } else {
      // Named when each of them is known, counted otherwise.
      let open = detail.items.filter {
        DenseTranscript.startsAgent($0) && $0.payload["status"]?.stringValue == "inProgress"
      }.map(DenseTranscript.agentName)
      let tasks =
        facts.failure?.details?["backgroundTasks"]?.arrayValue?.compactMap(\.stringValue) ?? []
      let names = open.compactMap { $0 } + tasks
      if open.count == agents, tasks.count == commands, names.count == agents + commands {
        text = "This ends what is still running: \(names.joined(separator: ", "))."
      } else {
        let counts = [
          agents == 0 ? nil : agents == 1 ? "1 agent" : "\(agents) agents",
          commands == 0 ? nil : commands == 1 ? "1 background command" : "\(commands) background commands",
        ].compactMap { $0 }
        text = "This ends \(counts.joined(separator: " and ")) still running."
      }
    }
    return CardProblem(
      kind: .restart, title: "\(facts.agent) has to restart to use the new settings", text: text,
      buttons: [Button(action: .restartAndSend, label: "Restart and send", id: "restart-and-send")],
      needsOwner: true)
  }

  private static func signedOut(_ detail: ThreadDetail, _ facts: Facts) -> CardProblem? {
    let isOfTurn = signedOutTurn(in: detail, facts: facts) != nil
    // Or it refused the message before there was a turn.
    guard isOfTurn || facts.isSignedOut && facts.failure?.code == .authRequired else { return nil }
    return CardProblem(
      kind: .signedOut, title: "\(facts.agent) is signed out",
      text: "Sign in, then send a message to continue.",
      buttons: [Button(action: .signIn(connectionId: facts.connectionId), label: "Sign in", id: "sign-in")],
      needsOwner: true, isOfTurn: isOfTurn)
  }

  /// The turn failed while agents it started go on. It has no line yet to say why.
  private static func failedWithAgents(_ detail: ThreadDetail, _ facts: Facts) -> CardProblem? {
    guard let turn = WorkCard.turn(in: detail.turns), turn.status == .terminal, turn.outcome == .failed,
      DenseTranscript.hasOpenWork(turn), let cause = cause(of: turn.id, in: detail)
    else { return nil }
    return CardProblem(kind: .other, title: cause.phrase, text: cause.sentence(agent: facts.agent))
  }

  private static func other(_ detail: ThreadDetail, _ facts: Facts) -> CardProblem? {
    let ofTurn = failedWithAgents(detail, facts)
    guard let error = facts.error else { return ofTurn }
    // A turn's own failure is its line's to say, where the line knows why. While that turn runs, its end is
    // still to come. A message that never left has a note and no line.
    if let id = facts.failedTurn, let turn = detail.turns.first(where: { $0.id == id }),
      !DenseTranscript.isNeverSent(turn), turn.status != .terminal || cause(of: id, in: detail) != nil
    {
      return ofTurn
    }
    let remedy = facts.remedy
    let message = remedy?.message ?? error
    var buttons: [Button] = []
    if let remedy, let label = remedy.actionTitle, remedy.action != .none {
      buttons.append(
        Button(action: .remedy(remedy.action), label: label, id: "remediation", weight: .quiet))
    }
    buttons.append(Button(action: .dismiss, label: "Dismiss", id: "recovery-dismiss", weight: .words))
    // Its first sentence is the row, and the rest is under it.
    var (title, text) = (message, String?.none)
    if let end = message.range(of: ". ") {
      title = String(message[..<end.lowerBound])
      text = String(message[end.upperBound...])
    }
    return CardProblem(
      kind: .other, title: title, text: text, buttons: buttons,
      details: facts.failure.map { failure in
        let native =
          failure.details?["nativeMessage"]?.stringValue
          ?? failure.details?["cause"]?["nativeMessage"]?.stringValue
        return Details(
          code: failure.code.rawValue, text: native ?? (failure.message == message ? nil : failure.message))
      })
  }
}

extension TurnFailure? {
  /// What the command's row says while the runtime tries again by itself.
  var retrying: String {
    switch self {
    case .connection?: return "Connection problem. Trying again."
    case .providerBusy?: return "The service is busy. Trying again."
    case .rateLimit?, .usageLimit?: return "Too many requests. Trying again."
    default: return "Something went wrong. Trying again."
    }
  }
}
