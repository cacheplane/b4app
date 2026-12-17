import Foundation

/// One question of a Codex async question (`request_user_input_async`, Codex 0.178.0): a title and the
/// options Codex offered, empty when it asked for free text.
public struct AsyncQuestion: Sendable, Equatable {
  public var id: String
  public var title: String
  public var options: [String]

  public init(id: String, title: String, options: [String]) {
    self.id = id
    self.title = title
    self.options = options
  }
}

/// The stored shape of an async question (the Codex async questions design): a `user_question`
/// request whose `request` is `{ async: true, itemId, questions: [{ id, title, options }] }`. Codex
/// does not wait for the answer; the owner's answer reaches it as a message.
public enum AsyncQuestions {
  /// Whether a stored request payload (`{ kind, method, answerable, request }`) is an async question.
  public static func isAsync(_ payload: JSONValue) -> Bool {
    payload["request"]?["async"]?.boolValue == true
  }

  /// The questions of a stored async request payload; empty for anything else.
  public static func questions(_ payload: JSONValue) -> [AsyncQuestion] {
    guard isAsync(payload), let entries = payload["request"]?["questions"]?.arrayValue else { return [] }
    return entries.compactMap { entry in
      guard let id = entry["id"]?.stringValue, let title = entry["title"]?.stringValue else { return nil }
      return AsyncQuestion(
        id: id, title: title, options: entry["options"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    }
  }

  /// The `request` object stored for an async `agentMessage` item's questions, as Codex sent them
  /// (`[{ title, options }]`), with ids `q0`, `q1`, ….
  public static func requestPayload(itemId: String, questions: [JSONValue]) -> JSONValue {
    let typed: [JSONValue] = questions.enumerated().map { index, question in
      [
        "id": .string("q\(index)"), "title": question["title"] ?? .string(""),
        "options": question["options"].flatMap { $0.arrayValue.map(JSONValue.array) } ?? .null,
      ]
    }
    return ["async": true, "itemId": .string(itemId), "questions": .array(typed)]
  }

  /// The message that answers them: one line per answered question, `<title> <answer>`, in question
  /// order, several answers joined by ", ". Nil when nothing is answered.
  public static func answerText(_ questions: [AsyncQuestion], answers: [String: [String]]) -> String? {
    let lines = questions.compactMap { question -> String? in
      let picked = (answers[question.id] ?? [])
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
      return picked.isEmpty ? nil : "\(question.title) \(picked.joined(separator: ", "))"
    }
    return lines.isEmpty ? nil : lines.joined(separator: "\n")
  }
}
