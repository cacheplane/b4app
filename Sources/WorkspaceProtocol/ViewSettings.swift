import Foundation

/// How the account's thread list is arranged: one synced row (`viewSettings`, id `view`) that every
/// device of the account reads and any of them may write. Decoding is lenient per field: a missing,
/// null, or unknown value is that field's default, so a value a newer build wrote reads as the default
/// here (and stays in the row, since a write names only the fields it changes).
public struct ViewSettings: Codable, Sendable, Equatable {
  public enum Arrangement: String, Codable, Sendable, CaseIterable { case needsYouFirst, byEnvironment }

  /// Default `.needsYouFirst`.
  public var arrangement: Arrangement
  /// Default false.
  public var showArchived: Bool

  /// The id of the one row.
  public static let rowId = "view"

  public init(arrangement: Arrangement = .needsYouFirst, showArchived: Bool = false) {
    self.arrangement = arrangement
    self.showArchived = showArchived
  }

  /// The stored values read leniently: nil or unknown is the default. The row's retired columns
  /// (`SyncColumns` names them) are read by nothing.
  public init(arrangement: String?, showArchived: Bool?) {
    self.init(
      arrangement: arrangement.flatMap(Arrangement.init(rawValue:)) ?? .needsYouFirst,
      showArchived: showArchived ?? false)
  }

  private enum CodingKeys: String, CodingKey { case arrangement, showArchived }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      arrangement: (try? container.decodeIfPresent(String.self, forKey: .arrangement)) ?? nil,
      showArchived: (try? container.decodeIfPresent(Bool.self, forKey: .showArchived)) ?? nil)
  }
}
