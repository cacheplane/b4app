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
