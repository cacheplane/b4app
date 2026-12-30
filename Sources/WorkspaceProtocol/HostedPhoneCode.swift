import Foundation

/// Returned only in-process to the hosted Mac's project sheet. Never a socket event or a receipt.
public struct HostedPhoneCode: Decodable, Sendable, CustomStringConvertible, CustomReflectable {
  package let code: String
  package let expiresAt: Int

  public static func accepts(_ value: String) -> Bool {
    value.utf8.count == 47 && value.wholeMatch(of: /b4s_[a-zA-Z0-9_-]{43}/) != nil
  }

  package func isValid(at now: Date) -> Bool {
    let remaining = Double(expiresAt) - now.timeIntervalSince1970
    return remaining > 0 && remaining <= 960 && Self.accepts(code)
  }

  public var description: String { "HostedPhoneCode(redacted)" }
  public var customMirror: Mirror { Mirror(self, children: EmptyCollection<(label: String?, value: Any)>()) }
}

/// SwiftUI may retain old view values. A reference contains only an opaque key and an expiry.
/// The bytes live in this process alone and are removed explicitly when a presentation ends.
@MainActor public final class HostedCodeReference {
  private final class Entry {
    let owner: ObjectIdentifier?
    var bytes: Data

    init(_ secret: String, owner: AnyObject?) {
      self.owner = owner.map { ObjectIdentifier($0) }
      bytes = Data(secret.utf8)
    }
  }

  private static var values: [UUID: Entry] = [:]
  public let id = UUID()
  public let expiresAt: Date

  public init(_ secret: String, expiresAt: Date, owner: AnyObject? = nil) {
    self.expiresAt = expiresAt
    if expiresAt > Date() { Self.values[id] = Entry(secret, owner: owner) }
  }

  public func read(at now: Date = Date()) -> String? {
    guard now < expiresAt else {
      erase()
      return nil
    }
    guard let entry = Self.values[id] else { return nil }
    return String(decoding: entry.bytes, as: UTF8.self)
  }

  public func consume() -> String? {
    defer { erase() }
    return read()
  }

  public func erase() { Self.erase(id) }

  private static func erase(_ id: UUID) {
    guard let entry = values.removeValue(forKey: id) else { return }
    entry.bytes.resetBytes(in: 0..<entry.bytes.count)
  }

  package static func eraseAll(for owner: AnyObject) {
    let key = ObjectIdentifier(owner)
    for (id, entry) in values where entry.owner == key { erase(id) }
  }

  isolated deinit { erase() }
}
