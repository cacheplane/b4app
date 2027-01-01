import WorkspaceProtocol

/// The Mac's words for a hub that is turning the account away. The coordinator says which refusal it
/// is (`HubStatus.Result.refusal`); the words live here, so the window and Settings agree.
enum HubRefusalCopy {
  /// The sidebar's footer and Settings, Remote access.
  static func notice(_ refusal: HubRefusal) -> String {
    switch refusal {
    case .storageCeiling:
      "The hub is not accepting more history from this account. Work on this Mac is unaffected, and history not yet at the hub stays here."
    case .accountSuspended:
      "This account is suspended at the hub, so sync and phone access are paused. Work on this Mac is unaffected."
    }
  }

  /// The relay link's line in Settings while the account is suspended.
  static let suspendedLink = "The hub has suspended this account"
}
