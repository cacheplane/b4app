import Foundation

extension DisplayItem {
  /// In an Agent Protocol message's payload, a JSON `true` while the message is still being written. The
  /// coordinator writes it with each image it reads of the thread, beside `partial`, and never writes `false`:
  /// a missing key means the message is not known to be growing.
  public static let liveKey = "live"

  /// Whether this is a B4 reply that is still growing. Only an item the coordinator made from a protocol
  /// image is asked: another runtime's raw payload may use the word for something else.
  public var isLiveReply: Bool {
    id.hasPrefix("protocol.v1.") && payload[Self.liveKey]?.boolValue == true
  }
}
