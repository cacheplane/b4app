import Foundation
import WorkspaceProtocol

/// The list the phone's place sheet shows (the thread list and environments design, "Starting a thread"),
/// apart from the views that draw it: one row per environment, then one indented row per folder of an
/// environment with several, so a thread can start in any of them. An environment's own row starts in
/// its first folder.
enum PlacePalette {
  /// Where a draft starts, as the place sheet checks it.
  enum Place: Equatable {
    case environment(String, folder: String?)
    /// A folder from "Choose folder…" that no environment has yet.
    case chosenFolder(String)
    case noFolder
  }

  struct Row: Equatable, Identifiable {
    var id: String
    var environmentId: String
    /// The environment's name: a folder's row is read out with it.
    var environmentName: String
    var title: String
    /// The folder choosing this row starts in; nil for an environment with no folder.
    var folder: String?
    var indented: Bool
    var checked: Bool
  }

  /// The rows for `environments`, in their order.
  static func rows(_ environments: [WorkEnvironment], place: Place) -> [Row] {
    var rows: [Row] = []
    for environment in environments {
      let name = environment.displayName
      let first = environment.folders.first?.path
      let several = environment.folders.count > 1
      let current: String?? = {
        if case .environment(let id, let folder) = place, id == environment.id { return .some(folder) }
        return .none
      }()
      rows.append(
        Row(
          id: environment.id, environmentId: environment.id, environmentName: name, title: name,
          folder: first, indented: false,
          // With several folders the check sits on the folder, unless none is chosen yet.
          checked: current != nil && (!several || current == .some(nil))))
      guard several else { continue }
      for folder in environment.folders {
        rows.append(
          Row(
            id: "\(environment.id):\(folder.path)", environmentId: environment.id, environmentName: name,
            title: PickerMenus.folderName(folder.path), folder: folder.path,
            indented: true, checked: current == .some(folder.path)))
      }
    }
    // A folder from "Choose folder…" that no environment has yet is where the draft starts: a row of
    // its own after the environments, checked, with no environment.
    if case .chosenFolder(let path) = place {
      rows.append(
        Row(
          id: "chosen:\(path)", environmentId: "", environmentName: "",
          title: PickerMenus.folderName(path), folder: path, indented: false, checked: true))
    }
    return rows
  }

  /// `path` with the home folder written as "~", as the command palette and environment form show it.
  static func shownPath(_ path: String, home: String = NSHomeDirectory()) -> String {
    guard !home.isEmpty, home != "/" else { return path }
    if path == home { return "~" }
    if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
    return path
  }

}

extension NewThreadDraft {
  /// Where this draft starts, as the place sheet checks it.
  var palettePlace: PlacePalette.Place {
    if let chosenFolder { return .chosenFolder(chosenFolder) }
    if let environmentId { return .environment(environmentId, folder: folder) }
    return .noFolder
  }

  /// Start where a place row says: its folder in its environment, or the environment when it has none;
  /// the chosen folder's row (no environment) keeps that folder.
  func choose(_ row: PlacePalette.Row) {
    if row.environmentId.isEmpty {
      if let folder = row.folder { chooseFolder(folder) }
    } else if let folder = row.folder {
      selectFolder(folder, in: row.environmentId)
    } else {
      selectEnvironment(row.environmentId)
    }
  }
}
