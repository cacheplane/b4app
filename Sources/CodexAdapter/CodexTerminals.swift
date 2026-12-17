import Foundation
import WorkspaceProtocol

/// Codex's background terminals as tasks (the background tasks design, "Codex"). Codex 0.166 has no
/// task entity: a terminal is a `commandExecution` item still running when its turn completes, and
/// `thread/backgroundTerminals/list` confirms it. The tracker keeps the commands each main thread's
/// running turns started and the ones handed over to the task table at their turn's end; the adapter
/// asks the list and reports. A sub-agent's commands are its agent's (D-273) and never tracked here.
struct CodexTerminalTracker: Sendable {
  struct Command: Sendable, Equatable {
    var threadId, turnId, command: String
    var cwd, processId: String?
  }

  /// Started and not completed, by item id; a turn's are dropped when it completes.
  private var running: [String: Command] = [:]
  /// Handed over to the task table, by item id: later frames for these are the task's.
  private var handed: [String: Command] = [:]
  /// Handed over, and missing from the thread's latest list. Kept in `handed` so a late completion still
  /// ends the task, but no longer a reason for `dispose` to wait the long grace.
  private var vanished: Set<String> = []

  /// item/started and item/completed of a commandExecution on a main thread, and `turn/completed`,
  /// which drops what its turn left running and was not handed over.
  mutating func note(_ message: RpcMessage, isAgentThread: (String) -> Bool) {
    guard case .notification(let method, let params) = message else { return }
    switch method {
    case "item/started", "item/completed":
      guard let item = params["item"], item["type"]?.stringValue == "commandExecution",
        let itemId = item["id"]?.stringValue, let threadId = params["threadId"]?.stringValue,
        let turnId = params["turnId"]?.stringValue, !isAgentThread(threadId)
      else { return }
      if method == "item/completed" {
        running[itemId] = nil
      } else if handed[itemId] == nil {
        running[itemId] = Command(
          threadId: threadId, turnId: turnId, command: item["command"]?.stringValue ?? "",
          cwd: item["cwd"]?.stringValue, processId: item["processId"]?.stringValue)
      }
    case "turn/completed":
      guard let turnId = params["turn"]?["id"]?.stringValue else { return }
      running = running.filter { $0.value.turnId != turnId }
    default:
      break
    }
  }

  /// The commands turn `turnId` started that have not completed.
  func unfinished(turnId: String) -> [String: Command] {
    running.filter { $0.value.turnId == turnId }
  }

  /// Hand `itemId` to the table: later frames for it are the task's.
  mutating func handOver(itemId: String, processId: String) {
    guard var command = running.removeValue(forKey: itemId) ?? handed[itemId] else { return }
    command.processId = processId
    handed[itemId] = command
    vanished.remove(itemId)
  }

  func isTask(_ itemId: String) -> Bool { handed[itemId] != nil }

  /// True while any thread has a handed-over terminal its latest list still names.
  var hasTasks: Bool { handed.keys.contains { !vanished.contains($0) } }

  /// The thread's list was read: its handed-over terminals the list leaves out have vanished, and those
  /// it names are back.
  mutating func listed(threadId: String, itemIds: Set<String>) {
    for (itemId, command) in handed where command.threadId == threadId {
      if itemIds.contains(itemId) { vanished.remove(itemId) } else { vanished.insert(itemId) }
    }
  }

  /// The thread's handed-over terminals: item id to process id.
  func tasks(threadId: String) -> [String: String] {
    handed.reduce(into: [:]) { result, entry in
      if entry.value.threadId == threadId, let processId = entry.value.processId {
        result[entry.key] = processId
      }
    }
  }

  mutating func ended(itemId: String) {
    handed[itemId] = nil
    vanished.remove(itemId)
  }

  mutating func reset() {
    running = [:]
    handed = [:]
    vanished = []
  }

  // MARK: - Reports

  /// A terminal's `started` report: `command` is the list's, unwrapped from the shell Codex runs it in.
  static func startedReport(
    itemId: String, processId: String, turnId: String, command: String, cwd: String?
  ) -> BackgroundTaskReport {
    let command = unwrap(command)
    return BackgroundTaskReport(
      nativeId: itemId, phase: .started, nativeItemId: itemId, nativeTurnId: turnId, title: title(command),
      details: [
        "v": 1, "command": .string(command), "cwd": cwd.map(JSONValue.string) ?? .null, "monitor": false,
        "backgroundedBy": "model",
      ],
      stopHandle: processId)
  }

  /// A terminal's `ended` report, from its late `item/completed`: the outcome, and `details.exitCode`
  /// when there is one.
  static func endedReport(itemId: String, item: JSONValue) -> BackgroundTaskReport {
    let code = item["exitCode"]?.numberValue.flatMap { Int(exactly: $0) }
    let end = outcome(status: item["status"]?.stringValue, exitCode: code)
    return BackgroundTaskReport(
      nativeId: itemId, phase: .ended, nativeItemId: itemId,
      details: end.exitCode.map { ["exitCode": .number(Double($0))] },
      outcome: end.outcome, endReason: end.endReason)
  }

  /// A terminal's `updated` report: output it printed after it was handed over, for the URL scan.
  static func outputReport(itemId: String, delta: String) -> BackgroundTaskReport {
    BackgroundTaskReport(nativeId: itemId, phase: .updated, nativeItemId: itemId, outputDelta: delta)
  }

  /// How a late completion ended, as the coordinator stores it. Codex 0.166.0 reads every late completion
  /// `failed`, so the exit code decides (the live checks,
  /// `docs/verification/2026-12-15-codex-background-terminal-live-checks.md`): `terminate` exits 137 or -1,
  /// `clean` -1, an outside SIGTERM 143, and the model's own Ctrl-C 130 or 1. With no Stop pending (a
  /// pending Stop wins in the coordinator, as `userStop`), -1, 130, 137 and 143 are `stopped` (130 as
  /// `modelStop`, the others `unknown`; -1 keeps no code), 0 is `completed`, and any other code is
  /// `failed`. Without a code, Codex's own `completed` is believed and anything else is `stopped`.
  ///
  /// Known limit: the model stopping its own terminal sometimes exits 1, which cannot be told apart from
  /// a real failure, and reads as `failed`. On Codex 0.178.0 (D-317, three runs) the codes moved:
  /// `terminate` exited 1 or 137, `clean` 143 or 1, an outside SIGTERM 1 or 143, and the model's Ctrl-C
  /// 1 twice and 130 once, so
  /// an ending the app did not ask for reads `failed` more often; the app's own Stop is unaffected (a
  /// pending Stop wins).
  static func outcome(status: String?, exitCode: Int?) -> (outcome: String, endReason: String, exitCode: Int?)
  {
    switch exitCode {
    case 0: return ("completed", "exited", 0)
    case -1: return ("stopped", "unknown", nil)
    case 130: return ("stopped", "modelStop", 130)
    case 137, 143: return ("stopped", "unknown", exitCode)
    case .some(let code): return ("failed", "exited", code)
    case nil: return status == "completed" ? ("completed", "exited", nil) : ("stopped", "unknown", nil)
    }
  }

  /// One line for the tile: the first non-empty line, trimmed, and " …" when more lines follow.
  static func title(_ command: String) -> String {
    let lines = command.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard let first = lines.first else { return command.trimmingCharacters(in: .whitespacesAndNewlines) }
    return lines.count == 1 ? first : first + " …"
  }

  private static let shells: Set<String> = ["sh", "bash", "zsh"]
  private static let commandFlags: Set<String> = ["-c", "-lc", "-cl"]

  /// The command as the owner would type it: Codex runs each one as `/bin/zsh -lc '<command>'`. A shell
  /// and `-c` flag followed by one quoted word lose both and the quoting; anything else is kept as it is.
  static func unwrap(_ command: String) -> String {
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = trimmed.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
    guard parts.count == 3, let shell = parts[0].split(separator: "/").last,
      shells.contains(String(shell)), commandFlags.contains(String(parts[1]))
    else { return command }
    let script = String(parts[2]).trimmingCharacters(in: .whitespaces)
    return unquote(script) ?? script
  }

  /// One POSIX shell word's text: single quotes (with `'\''` inside), double quotes (with `\"`, `\\`,
  /// `\$` and `` \` ``), or a bare word. Nil when `word` is more than one word or is not closed.
  private static func unquote(_ word: String) -> String? {
    var result = ""
    var index = word.startIndex
    while index < word.endIndex {
      let character = word[index]
      switch character {
      case "'":
        guard let close = word[word.index(after: index)...].firstIndex(of: "'") else { return nil }
        result += word[word.index(after: index)..<close]
        index = word.index(after: close)
      case "\"":
        index = word.index(after: index)
        var closed = false
        while index < word.endIndex {
          let inner = word[index]
          if inner == "\"" {
            closed = true
            index = word.index(after: index)
            break
          }
          if inner == "\\", word.index(after: index) < word.endIndex,
            "\"\\$`".contains(word[word.index(after: index)])
          {
            index = word.index(after: index)
          }
          result.append(word[index])
          index = word.index(after: index)
        }
        if !closed { return nil }
      case "\\":
        let next = word.index(after: index)
        guard next < word.endIndex else { return nil }
        result.append(word[next])
        index = word.index(after: next)
      default:
        if character.isWhitespace { return nil }
        result.append(character)
        index = word.index(after: index)
      }
    }
    return result
  }
}
