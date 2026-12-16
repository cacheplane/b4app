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
  }

  func isTask(_ itemId: String) -> Bool { handed[itemId] != nil }

  /// The thread's handed-over terminals: item id to process id.
  func tasks(threadId: String) -> [String: String] {
    handed.reduce(into: [:]) { result, entry in
      if entry.value.threadId == threadId, let processId = entry.value.processId {
        result[entry.key] = processId
      }
    }
  }

  mutating func ended(itemId: String) { handed[itemId] = nil }

  mutating func reset() {
    running = [:]
    handed = [:]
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
