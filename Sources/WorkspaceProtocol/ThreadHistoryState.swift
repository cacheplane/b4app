/// Where a thread's transcript is, as the phone knows it.
public enum ThreadHistoryState: String, Codable, Sendable {
  /// In the phone's own mirror, as far as the hub has it.
  case local
  /// Served by the hub again; the phone is about to fetch it, or is fetching it.
  case loading
  /// Not served by the hub: only the Mac has it.
  case onMac
}
