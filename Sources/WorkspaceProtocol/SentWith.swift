import Foundation

/// The model and the permission a turn was sent with, kept with the message that made it. Nil for one the
/// owner had not chosen, which left it to the runtime.
public struct SentWith: Codable, Sendable, Equatable {
  public var model: String?
  public var permission: String?

  public init(model: String?, permission: String?) {
    self.model = model
    self.permission = permission
  }

  /// Its place in a user message's payload.
  static let key = "sentWith"

  private var json: JSONValue {
    var fields: [String: JSONValue] = [:]
    fields["model"] = model.map { .string($0) }
    fields["permission"] = permission.map { .string($0) }
    return .object(fields)
  }

  /// `payload`, a message's own, with this record beside its text.
  public func recorded(in payload: [String: JSONValue]) -> JSONValue {
    .object(payload.merging([Self.key: json]) { $1 })
  }
}

extension DisplayItem {
  /// What the turn this message made was sent with. Nil when it was not recorded: a message sent before
  /// recording began, one that joined a running turn, and one for a B4 agent, which has neither choice.
  public var sentWith: SentWith? {
    guard role == .user, let record = payload[SentWith.key], record.objectValue != nil else { return nil }
    return SentWith(model: record["model"]?.stringValue, permission: record["permission"]?.stringValue)
  }
}
