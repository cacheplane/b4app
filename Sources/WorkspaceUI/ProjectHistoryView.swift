#if os(macOS)
  import SwiftUI
  import UniformTypeIdentifiers
  import WorkspaceProtocol

  struct ProjectBackupsView: View {
    let session: ProjectSyncSession
    let page: ProjectBackupPage

    var body: some View {
      LazyVStack(alignment: .leading, spacing: LLA.Space.m) {
        if page.backups.isEmpty {
          Text("No source backups found for this Hub account.").llaSmallMuted()
        } else {
          Text("Backups from all your Macs. Folder names stay on the original Mac.")
            .llaSmallMuted()
        }
        ForEach(page.backups) { backup in
          LLACard(fill: .surface) {
            VStack(alignment: .leading, spacing: LLA.Space.s) {
              HStack {
                Text("Project \(backup.id.uuidString.prefix(8))…").font(LLAFont.codeSmall)
                  .help(backup.id.uuidString)
                Spacer()
                Button("History…") { Task { await session.showHistory(backup.id) } }
                  .buttonStyle(.llaOutline)
                  .accessibilityLabel("Show history for project \(backup.id.uuidString)")
              }
              Text("Latest snapshot · Generation \(backup.latest.generation)").font(LLAFont.bodyStrong)
              SnapshotDetails(revision: backup.latest)
            }
          }
        }
        if page.nextAfter != nil {
          Button("Load more backups") { Task { await session.browse(more: true) } }
            .buttonStyle(.llaOutline)
        }
      }
    }
  }

  private struct SnapshotDetails: View {
    let revision: ProjectRevisionSummary

    var body: some View {
      let date = try? Date.ISO8601FormatStyle().parse(revision.createdAt)
      let timestamp = date?.formatted(date: .abbreviated, time: .standard) ?? revision.createdAt
      let size = ByteCountFormatter.string(fromByteCount: Int64(revision.byteCount), countStyle: .file)
      Text("Saved \(timestamp) · \(revision.fileCount) files · \(size)").font(LLAFont.smallStrong)
      Text("Private preview · \(revision.previewState)").llaSmallMuted()
    }
  }

  struct ProjectHistoryView: View {
    @Bindable var session: ProjectSyncSession
    let history: ProjectSyncSession.History
    @State private var choosingParent = false
    @State private var choosingCopy = false
    @State private var expectedWriter: ProjectWriter?

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.m) {
        Text("Project \(history.id.uuidString)").font(LLAFont.codeSmall).textSelection(.enabled)
        if let selection = session.selection {
          snapshot(selection)
          if let receipt = session.restored {
            Text("Restored \(receipt.fileCount) files to").font(LLAFont.bodyStrong)
            Text(verbatim: receipt.destination).font(LLAFont.codeSmall).textSelection(.enabled)
            RevealProject(path: receipt.destination)
            Text("The copy is unsynced. No preview or deployment was requested.").llaSmallMuted()
          } else {
            restoreForm
          }
        } else {
          if history.revisions.isEmpty {
            Text("No saved snapshots yet.").llaSmallMuted()
          } else {
            writerControls
          }
          LazyVStack(alignment: .leading, spacing: LLA.Space.m) {
            ForEach(history.revisions, id: \.generation) { revision in
              snapshot(revision)
            }
            if history.nextBefore != nil {
              Button("Load older snapshots") {
                Task { await session.showHistory(history.id, older: true) }
              }.buttonStyle(.llaOutline)
            }
          }
        }
      }
    }

    private var writerControls: some View {
      LLACard(fill: .surface) {
        VStack(alignment: .leading, spacing: LLA.Space.s) {
          HStack {
            Text("Which Mac can save?").font(LLAFont.bodyStrong)
            Spacer()
            Button(session.writer == nil ? "Check writer" : "Check again") {
              Task { await session.checkWriter() }
            }.buttonStyle(.llaOutline)
          }
          if let writer = session.writer {
            if let note = session.writerNote { Text(note).llaSmallMuted() }
            switch writer.state {
            case .active:
              Text("Another Mac can save. Stop sync there and release the project from History.")
                .llaSmallMuted()
            case .current:
              Text("This Mac can save. Stop sync before moving to another Mac.").llaSmallMuted()
              Button("Release this Mac…") {
                Task { await session.handoff(.release, expected: writer) }
              }.buttonStyle(.llaOutline)
            case .released, .revoked:
              Text(
                "Restore generation \(writer.savedGeneration) below. Choose that folder to give this Mac permission to save."
              ).llaSmallMuted()
            }
            if writer.state == .released || writer.state == .revoked
              || (writer.state == .current && writer.writerGeneration == writer.generation)
            {
              Button(writer.state == .current ? "Relink restored folder…" : "Claim on this Mac…") {
                expectedWriter = writer
                choosingCopy = true
              }.buttonStyle(.llaOutline)
                .fileImporter(isPresented: $choosingCopy, allowedContentTypes: [.folder]) { result in
                  guard let expected = expectedWriter, case .success(let folder) = result else { return }
                  Task { await session.handoff(.claim, expected: expected, folder: folder) }
                }
            }
          } else {
            Text("Check before moving this project to a different Mac.").llaSmallMuted()
          }
        }
      }
    }

    private func snapshot(_ revision: ProjectRevisionSummary) -> some View {
      LLACard(fill: .surface) {
        VStack(alignment: .leading, spacing: LLA.Space.s) {
          HStack {
            Text("Generation \(revision.generation)").font(LLAFont.bodyStrong)
            Spacer()
            if session.selection == nil {
              Button("Restore…") { session.review(revision) }.buttonStyle(.llaOutline)
                .accessibilityLabel("Restore generation \(revision.generation)")
            }
          }
          SnapshotDetails(revision: revision)
          Text(verbatim: revision.treeSha256).font(LLAFont.codeSmall).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }

    @ViewBuilder private var restoreForm: some View {
      Text(
        "Choose a new folder outside synced projects. After Mac approval, only the saved source files are copied. Existing files stay untouched. Sync and deployment stay off."
      ).llaSmallMuted()
      LLAFormGroup {
        LLAFormRow(label: "Save in") {
          HStack(spacing: LLA.Space.s) {
            Text(verbatim: session.restoreParent?.path ?? "Not selected")
              .llaSmallMuted().fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: LLA.Space.s)
            Button(session.restoreParent == nil ? "Choose…" : "Change…") { choosingParent = true }
              .buttonStyle(.llaOutline)
              .accessibilityLabel("Choose parent folder for the copy")
              .fileImporter(isPresented: $choosingParent, allowedContentTypes: [.folder]) {
                if case .success(let url) = $0 { session.restoreParent = url }
              }
          }
        }
        LLAFormRow(label: "New folder") {
          LLAFormField(placeholder: "Folder name", text: $session.restoreName)
            .accessibilityLabel("New folder for the restored copy")
        }
      }
      if let issue = session.restoreIssue {
        Text(issue).font(LLAFont.small).foregroundStyle(LLA.Color.danger)
      }
    }
  }
#endif
