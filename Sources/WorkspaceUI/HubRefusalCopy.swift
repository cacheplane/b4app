import WorkspaceProtocol

/// The Mac's words for a hub that is turning the account away. The coordinator says which refusal it
/// is (`HubStatus.Result.refusal`); the words live here, so the window and Settings agree.
enum HubRefusalCopy {
  /// The sidebar's footer, which clamps a notice to three lines at the sidebar's narrowest.
  static func footer(_ refusal: HubRefusal) -> String {
    switch refusal {
    case .storageCeiling:
      "The hub is not accepting more history from this account. Work on this Mac is unaffected."
    case .accountSuspended: notice(refusal)
    }
  }

  /// Settings, Remote access, which has room for the whole of it.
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
