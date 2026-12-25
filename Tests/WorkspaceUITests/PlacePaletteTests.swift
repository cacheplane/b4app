import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// The place sheet's list: one row per environment, then one indented row per folder of an
/// environment with several, with a check on the current place.
@Suite struct PlacePaletteTests {
  static func environment(_ id: String, _ name: String, _ paths: [String]) -> WorkEnvironment {
    WorkEnvironment(
      id: id, name: name, createdAt: "2026-11-01T00:00:00Z", updatedAt: "2026-11-01T00:00:00Z",
      folders: paths.enumerated().map {
        EnvironmentFolder(
          id: "\(id)-\($0.offset)", environmentId: id, path: $0.element,
          createdAt: "2026-11-01T00:00:0\($0.offset)Z")
      })
  }

  static let b4app = environment("b4app", "b4app", ["/Users/me/repos/b4app"])
  static let infra = environment(
    "infra", "infra", ["/Users/me/repos/infra", "/Users/me/repos/infra-modules"])
  static let all = [b4app, infra]

  @Test func eachEnvironmentIsARowAndSeveralFoldersAreIndentedUnderIt() {
    let rows = PlacePalette.rows(Self.all, place: .noFolder)
    #expect(rows.map(\.title) == ["b4app", "infra", "infra", "infra-modules"])
    #expect(rows.map(\.indented) == [false, false, true, true])
    // An environment's own row starts in its first folder.
    #expect(rows[1].folder == "/Users/me/repos/infra")
    #expect(rows[3].folder == "/Users/me/repos/infra-modules")
    #expect(rows.allSatisfy { $0.environmentId == ($0.title == "b4app" ? "b4app" : "infra") })
  }

  @Test func theCurrentPlaceIsChecked() {
    let single = PlacePalette.rows(Self.all, place: .environment("b4app", folder: "/Users/me/repos/b4app"))
    #expect(single.map(\.checked) == [true, false, false, false])
    // With several folders the check is on the folder, not on the environment's own row.
    let second = PlacePalette.rows(
      Self.all, place: .environment("infra", folder: "/Users/me/repos/infra-modules"))
    #expect(second.map(\.checked) == [false, false, false, true])
    #expect(PlacePalette.rows(Self.all, place: .noFolder).allSatisfy { !$0.checked })
  }

  /// A folder from "Choose folder…" that no environment has is where the draft starts: it is a row of
  /// its own after the environments, the only one checked.
  @Test func aChosenFolderIsARowOfItsOwn() {
    let rows = PlacePalette.rows(Self.all, place: .chosenFolder("/Users/me/scratch/tool"))
    #expect(rows.map(\.title) == ["b4app", "infra", "infra", "infra-modules", "tool"])
    let chosen = rows[4]
    #expect(chosen.checked && rows.filter(\.checked).count == 1)
    #expect(chosen.environmentId.isEmpty && !chosen.indented)
    #expect(chosen.folder == "/Users/me/scratch/tool")
    // With no environments it is the only row, so the list is not empty.
    #expect(PlacePalette.rows([], place: .chosenFolder("/tmp/x")).map(\.title) == ["x"])
  }

  /// A folder's row says which environment it is in, for a reader who cannot see the indent.
  @Test func folderRowsNameTheirEnvironment() {
    let rows = PlacePalette.rows(Self.all, place: .noFolder)
    #expect(rows.map(\.environmentName) == ["b4app", "infra", "infra", "infra"])
    #expect(rows.map(\.indented) == [false, false, true, true])
  }

  @Test func pathsShowTheHomeAsATilde() {
    #expect(PlacePalette.shownPath("/Users/me/repos/b4app", home: "/Users/me") == "~/repos/b4app")
    #expect(PlacePalette.shownPath("/Users/me", home: "/Users/me") == "~")
    #expect(PlacePalette.shownPath("/Users/meta/x", home: "/Users/me") == "/Users/meta/x")
    #expect(PlacePalette.shownPath("/opt/work", home: "/Users/me") == "/opt/work")
  }

}
