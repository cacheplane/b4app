import Darwin
import Foundation
import WorkspaceProtocol

enum ClaudeSessionPreview {
  // A byte cut is not a record boundary. A malformed last record cannot be
  // silently replaced by a previous question.
  static func extract(_ data: Data, ref: NativeSessionRef) throws -> ThreadPreview.Result {
    guard data.last == 10 else { return .unavailable }
    var records = [String: JSONValue]()
    var latest: String?
    var latestUser: String?
    var branch = Set<String>()
    var futureParents = Set<String>()
    for line in data.split(separator: 10) {
      try Task.checkCancellation()
      guard line.count <= 65536, String(validating: line, as: UTF8.self) != nil,
        let row = try? JSONCoding.decoder.decode(JSONValue.self, from: line),
        let type = row["type"]?.stringValue
      else { return .unavailable }
      if row["isSidechain"]?.boolValue == true { continue }
      guard row["isSidechain"] == nil || row["isSidechain"] == false else { return .unavailable }
      let chat = type == "user" || type == "assistant"
      guard let id = row["uuid"]?.stringValue, !id.isEmpty else {
        if chat { return .unavailable }
        continue
      }
      if futureParents.contains(id) { return .unavailable }
      if let parent = row["parentUuid"]?.stringValue, records[parent] == nil { futureParents.insert(parent) }
      guard records.updateValue(row, forKey: id) == nil else { return .unavailable }
      guard chat else { continue }
      guard row["sessionId"]?.stringValue == ref.nativeSessionId else { throw SessionPreviewBudget.changed }
      try ref.checkImportDirectory(row["cwd"]?.stringValue)
      guard let msg = row["message"], msg["role"]?.stringValue == type else {
        return .unavailable
      }
      latest = id
      if type == "user", !toolResult(msg["content"]) { latestUser = id; branch.removeAll() }
      branch.insert(id)
    }
    guard var current = latest, let latestUser else { return .unavailable }
    var answer: String?
    var visited = Set<String>()
    while visited.insert(current).inserted, let row = records[current] {
      branch.remove(current)
      let type = row["type"]?.stringValue
      if type != "user" && type != "assistant" {
        guard type == "attachment" || type == "system" || type == "progress" else { return .unavailable }
        if let session = row["sessionId"], session.stringValue != ref.nativeSessionId {
          throw SessionPreviewBudget.changed
        }
        if let cwd = row["cwd"] { try ref.checkImportDirectory(cwd.stringValue) }
      }
      let content = row["message"]?["content"]
      if type == "user" || type == "assistant" {
        let flags = [
          "isMeta", "isCompactSummary", "isVisibleInTranscriptOnly", "isApiErrorMessage",
          "is_api_error_message",
        ]
        guard flags.allSatisfy({ row[$0] == nil || row[$0] == false }),
          row["message"]?["model"]?.stringValue != "<synthetic>",
          row["origin"].map({ $0.isNull }) != false,
          row["error"].map({ $0.isNull }) != false
        else { return .unavailable }
      }
      if type == "user", !toolResult(content) {
        guard branch.isEmpty, current == latestUser, let prompt = text(content, user: true),
          !prompt.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<")
        else { return .unavailable }
        return PreviewText.pair(prompt, answer == "" ? nil : answer)
      }
      if answer == nil,
        toolResult(content)
          || content?.arrayValue?.contains(where: { $0["type"]?.stringValue == "tool_use" }) == true
      {
        // No final reply yet. Do not mislabel a tool preamble as one.
        answer = ""
      }
      if type == "assistant", answer == nil {
        if let value = text(content, user: false) {
          answer = value
        } else if let blocks = content?.arrayValue, !blocks.isEmpty,
          blocks.allSatisfy({
            ["tool_use", "thinking", "redacted_thinking"].contains($0["type"]?.stringValue ?? "")
          })
        {
          // No final answer following this tool or reasoning record.
          answer = ""
        } else {
          return .unavailable
        }
      }
      guard let parent = row["parentUuid"]?.stringValue else { return .unavailable }
      current = parent
    }
    return .unavailable
  }

  private static func toolResult(_ content: JSONValue?) -> Bool {
    guard let blocks = content?.arrayValue, !blocks.isEmpty else { return false }
    return blocks.allSatisfy { $0["type"]?.stringValue == "tool_result" }
  }

  private static func text(_ content: JSONValue?, user: Bool) -> String? {
    if let prompt = content?.stringValue { return prompt }
    guard let blocks = content?.arrayValue else { return nil }
    if user && !blocks.allSatisfy({ $0["type"]?.stringValue == "text" }) { return nil }
    guard
      blocks.allSatisfy({ block in
        switch block["type"]?.stringValue {
        case "text": return block["text"]?.stringValue != nil
        case "thinking", "redacted_thinking", "tool_use": return !user
        default: return false
        }
      })
    else { return nil }
    let parts = blocks.filter { $0["type"]?.stringValue == "text" }.compactMap { $0["text"]?.stringValue }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
  }
}

extension ClaudeSessionDiscovery {
  static func preview(
    executable: String, environment: [String: String], ref: NativeSessionRef
  ) async throws -> ThreadPreview.Result {
    guard SessionPreviewBudget.validID(ref.nativeSessionId), ref.importDirectory != nil else {
      throw SessionPreviewBudget.changed
    }
    let deadline = ContinuousClock.now + SessionPreviewBudget.timeout(for: .claude)
    @Sendable func verify() async throws -> String {
      try await verifiedProjects(
        executable: executable, environment: environment, expectedScope: ref.nativeScope, deadline: deadline)
    }
    let projects = try await verify()
    return try await previewFile(projects: projects, ref: ref, deadline: deadline) {
      guard try await verify() == projects else { throw SessionPreviewBudget.changed }
    }
  }

  @concurrent
  static func previewFile(
    projects: String, ref: NativeSessionRef, deadline: ContinuousClock.Instant,
    revalidate: @Sendable () async throws -> Void
  ) async throws -> ThreadPreview.Result {
    guard SessionPreviewBudget.validID(ref.nativeSessionId), ref.importDirectory != nil else {
      throw SessionPreviewBudget.changed
    }
    let name = ref.nativeSessionId + ".jsonl"
    let root = Darwin.open(projects, directoryFlags)
    guard root >= 0 else { throw SessionPreviewBudget.changed }
    defer { close(root) }
    let writers = try registeredWriters(projects: projects, deadline: deadline)
    if writers.ids.contains(ref.nativeSessionId) { throw SessionPreviewBudget.busy }
    func locate(_ root: Int32) throws -> (String, stat) {
      var match: String?
      var info = stat()
      var remaining = 10000
      try visit(root, deadline: deadline) { project in
        remaining -= 1
        guard remaining >= 0, !project.isEmpty else { throw SessionPreviewBudget.changed }
        let folder = openat(root, project, directoryFlags)
        if folder < 0 {
          if errno == ENOTDIR { return }
          throw SessionPreviewBudget.changed
        }
        defer { close(folder) }
        var candidate = stat()
        if fstatat(folder, name, &candidate, AT_SYMLINK_NOFOLLOW) != 0 {
          if errno == ENOENT { return }
          throw SessionPreviewBudget.changed
        }
        guard match == nil, candidate.st_mode & S_IFMT == S_IFREG, candidate.st_nlink == 1 else {
          throw SessionPreviewBudget.changed
        }
        match = project
        info = candidate
      }
      guard let match else { throw SessionPreviewBudget.changed }
      return (match, info)
    }
    let (match, info) = try locate(root)
    let dir = openat(root, match, directoryFlags)
    guard dir >= 0 else { throw SessionPreviewBudget.changed }
    defer { close(dir) }
    let fd = openat(dir, name, openFlags)
    guard fd >= 0 else { throw SessionPreviewBudget.changed }
    defer { close(fd) }
    func stable(_ current: stat) -> Bool {
      current.st_mode & S_IFMT == S_IFREG && current.st_nlink == 1 && info.st_dev == current.st_dev
        && info.st_ino == current.st_ino && info.st_size == current.st_size
        && info.st_mtimespec.tv_sec == current.st_mtimespec.tv_sec
        && info.st_mtimespec.tv_nsec == current.st_mtimespec.tv_nsec
    }
    var opened = stat()
    guard fstat(fd, &opened) == 0, stable(opened), info.st_size > 0 else {
      throw SessionPreviewBudget.changed
    }
    func bytes(_ offset: Int, _ count: Int) throws -> Data {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw CancellationError() }
      var data = Data(count: count)
      let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, off_t(offset)) }
      guard n == count else { throw SessionPreviewBudget.changed }
      return data
    }
    func readPair() throws -> ThreadPreview.Result {
      let size = Int(info.st_size)
      let limit = 256 * 1024
      let header = try bytes(0, min(65536, size))
      guard let cwd = try workingDirectory(header, id: ref.nativeSessionId, verifyingSelection: true) else {
        return .unavailable
      }
      try ref.checkImportDirectory(cwd)
      let start = max(0, size - limit)
      let offset = max(start, header.count)
      var tail = Data(header.dropFirst(start))
      if size > offset { tail.append(try bytes(offset, size - offset)) }
      if start > 0 {
        guard let boundary = tail.firstIndex(of: 10) else { return .unavailable }
        tail.removeSubrange(...boundary)
      }
      return try ClaudeSessionPreview.extract(tail, ref: ref)
    }
    let pair = try readPair()
    try await revalidate()
    let checkRoot = Darwin.open(projects, directoryFlags)
    guard checkRoot >= 0 else { throw SessionPreviewBudget.changed }
    defer { close(checkRoot) }
    let (again, confirmed) = try locate(checkRoot)
    guard match.utf8.elementsEqual(again.utf8), stable(confirmed) else { throw SessionPreviewBudget.changed }
    if try registeredWriters(projects: projects, deadline: deadline).ids.contains(ref.nativeSessionId) {
      throw SessionPreviewBudget.busy
    }
    let check = openat(checkRoot, match, directoryFlags)
    guard check >= 0 else { throw SessionPreviewBudget.changed }
    defer { close(check) }
    guard fstat(fd, &opened) == 0, stable(opened), let named = regular(check, name), stable(named) else {
      throw SessionPreviewBudget.changed
    }
    return pair
  }
}
