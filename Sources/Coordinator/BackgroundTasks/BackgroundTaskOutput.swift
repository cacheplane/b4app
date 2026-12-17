import Foundation
import WorkspaceProtocol
import WorkspaceStorage

/// A running terminal's address ("URL detection"): one `TerminalURLScanner` per open row that has no
/// `details.url`, fed by a report's `outputDelta`, by the transcript's output (`feedOutput`), and by a
/// tail of the report's `outputPath`. The first match is written into `details.url` once.
extension BackgroundTaskService {
  /// Output the transcript already holds for a task.
  public func feedOutput(taskId: String, text: String) async {
    guard !closed, let row = try? database.backgroundTask(id: taskId), row.isOpen else { return }
    _ = await scan(row.id, text)
  }

  /// A report's output: its delta is scanned, and its path starts the tail.
  func receiveOutput(
    of row: BackgroundTask, report: BackgroundTaskReport, thread: ConversationThread
  ) async {
    guard !closed, row.isOpen else { return }
    if let delta = report.outputDelta { _ = await scan(row.id, delta) }
    if let path = outputPaths[row.id] { startTail(row.id, path: path) }
  }

  /// Feed text to the row's scanner and write a match. True when the scanner has nothing more to find
  /// (a match, the cap, or the row has no use for it).
  @discardableResult
  private func scan(_ id: String, _ text: String) async -> Bool {
    guard !closed, let row = try? database.backgroundTask(id: id), row.isOpen, row.url == nil else {
      return true
    }
    var scanner = scanners[id] ?? TerminalURLScanner()
    if scanner.isDone { return true }
    let found = scanner.feed(text)
    scanners[id] = scanner
    if let found { await writeURL(found, to: id) }
    return found != nil || scanner.isDone
  }

  private func writeURL(_ url: String, to id: String) async {
    guard !closed, let before = try? database.backgroundTask(id: id), before.url == nil,
      let after = try? database.updateOpenBackgroundTask(
        id: id,
        {
          guard case .object(var members) = $0.details, members["v"]?.numberValue == 1 else {
            $0.details = .object(["v": .number(1), "url": .string(url)])
            return
          }
          if members["url"]?.stringValue == nil { members["url"] = .string(url) }
          $0.details = .object(members)
        }), after != before
    else { return }
    await publishChanged(after)
  }

  // MARK: The tail

  private func startTail(_ id: String, path: String) {
    guard tails[id] == nil, scanners[id]?.isDone != true else { return }
    generation += 1
    let token = generation
    tails[id] = (
      token,
      Task { [weak self] in await self?.tail(id, path: path, token: token) }
    )
  }

  func cancelTail(_ id: String) {
    tails.removeValue(forKey: id)?.task.cancel()
  }

  /// Read the file from its start, then whatever is added, every `tailEvery`, until the scanner has
  /// nothing more to find, the row is no longer open, or the service closes. Never throws.
  private func tail(_ id: String, path: String, token: Int) async {
    var offset = 0
    var held = Data()
    while !Task.isCancelled {
      guard !closed, tails[id]?.token == token else { return }
      guard let row = try? database.backgroundTask(id: id), row.isOpen, row.url == nil else {
        return finishTail(id, token: token)
      }
      if let chunk = Self.read(path, from: offset, limit: TerminalURLScanner.limit - offset),
        !chunk.isEmpty
      {
        offset += chunk.count
        held.append(chunk)
        let (text, rest) = Self.decode(held)
        held = rest
        if !text.isEmpty, await scan(id, text) { return finishTail(id, token: token) }
        // The scan awaited: the row may have gone, or the service closed.
        guard !closed, tails[id]?.token == token else { return }
        if offset >= TerminalURLScanner.limit { return finishTail(id, token: token) }
        continue
      }
      try? await Task.sleep(for: timing.tailEvery)
    }
  }

  private func finishTail(_ id: String, token: Int) {
    if tails[id]?.token == token { tails[id] = nil }
  }

  /// Up to `limit` bytes of the file from `offset`; nil when it cannot be read.
  private static func read(_ path: String, from offset: Int, limit: Int) -> Data? {
    guard limit > 0, let handle = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? handle.close() }
    do {
      try handle.seek(toOffset: UInt64(offset))
      return try handle.read(upToCount: min(limit, 16 * 1024))
    } catch {
      return nil
    }
  }

  /// The text of the bytes, and the undecoded tail of a character cut at the end.
  private static func decode(_ data: Data) -> (String, Data) {
    for cut in 0...min(3, data.count) {
      if let text = String(data: data.dropLast(cut), encoding: .utf8) {
        return (text, Data(data.suffix(cut)))
      }
    }
    return (String(decoding: data, as: UTF8.self), Data())
  }
}
