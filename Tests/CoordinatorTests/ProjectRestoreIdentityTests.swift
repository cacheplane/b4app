import Darwin
import Foundation
import Synchronization
import Testing
import WorkspaceProtocol
import WorkspaceSync

@testable import Coordinator

struct ProjectRestoreIdentityTests {
  @Test func needsALocalVolumeThatEnforcesOwnership() {
    #expect(ProjectRestore.supportsRestore(mountFlags: UInt32(MNT_LOCAL)))
    #expect(!ProjectRestore.supportsRestore(mountFlags: 0))
    #expect(!ProjectRestore.supportsRestore(mountFlags: UInt32(MNT_LOCAL | MNT_IGNORE_OWNERSHIP)))
  }

  private enum Change: CaseIterable {
    case fileMode, directoryMode, stageMode, fileReplaced, directoryReplaced, unrelatedFile
  }

  @Test(arguments: Change.allCases)
  private func verifiesPrivateEntriesAndPreservesReplacements(_ change: Change) async throws {
    let f = try SourceFixture()
    defer { f.close() }
    let fm = FileManager.default
    let snapshot = try await ProjectSourceRoot(path: f.project.path).capture()
    let revision = ProjectRevision(
      generation: 1, treeSha256: snapshot.tree, files: snapshot.files, blobs: snapshot.contents)
    let target = f.root.appending(path: "copy")
    let request = ProjectSyncRestore.Params(
      id: UUID(), generation: 1, treeSha256: snapshot.tree, destination: target.path)
    let restore = try ProjectRestore(request, journal: f.journal(), watched: [])
    let original = f.root.appending(path: "moved")
    let changed = Mutex(false)
    await #expect(throws: WorkspaceError.self) {
      try await restore.publish(revision, gate: ScopeGate()) {
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(at: f.root, includingPropertiesForKeys: nil)
        let stage = try #require(entries.first { $0.lastPathComponent.hasPrefix(".b4-restore-") })
        let file = stage.appending(path: "package.json")
        let directory = stage.appending(path: "src")
        switch change {
        case .fileMode:
          try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        case .directoryMode, .stageMode:
          let path = change == .directoryMode ? directory.path : stage.path
          try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        case .fileReplaced, .directoryReplaced:
          // Preserve the entire inventory, contents and modes but replace the underlying object.
          let item = change == .fileReplaced ? file : directory
          try fm.moveItem(at: item, to: original)
          try fm.copyItem(at: original, to: item)
        case .unrelatedFile:
          try fm.moveItem(at: file, to: original)
          try Data("leave me".utf8).write(to: file)
        }
        changed.withLock { $0 = true }
      }
    }
    #expect(changed.withLock { $0 })
    #expect(!fm.fileExists(atPath: target.path))
    let entries = try fm.contentsOfDirectory(at: f.root, includingPropertiesForKeys: nil)
    let stages = entries.filter { $0.lastPathComponent.hasPrefix(".b4-restore-") }
    switch change {
    case .fileMode, .directoryMode, .stageMode:
      #expect(stages.isEmpty)
    case .fileReplaced, .unrelatedFile:
      let stage = try #require(stages.first)
      let preserved = try Data(contentsOf: stage.appending(path: "package.json"))
      let expected = change == .unrelatedFile ? Data("leave me".utf8) : try Data(contentsOf: original)
      #expect(preserved == expected)
      #expect(try fm.contentsOfDirectory(atPath: stage.path) == ["package.json"])
    case .directoryReplaced:
      let stage = try #require(stages.first)
      let preserved = try Data(contentsOf: stage.appending(path: "src/app/hello/index.ts"))
      #expect(try preserved == Data(contentsOf: f.agent))
      #expect(try fm.contentsOfDirectory(atPath: stage.path) == ["src"])
    }
  }
}
