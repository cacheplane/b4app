#if os(macOS)
  import SwiftUI
  import WorkspaceProtocol

  /// Only reveal absolute, local directory paths. Finder owns the navigation.
  enum ProjectFolder {
    static func url(_ path: String) -> URL? {
      guard path.hasPrefix("/"), !path.contains("//"), path != "/", !path.hasSuffix("/"),
        !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
        path.rangeOfCharacter(from: .controlCharacters) == nil
      else { return nil }
      return URL(filePath: path, directoryHint: .isDirectory)
    }
  }

  struct RevealProject: View {
    let path: String

    var body: some View {
      if let url = ProjectFolder.url(path) {
        Button("Show in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        .buttonStyle(.llaLink)
        .accessibilityLabel("Show \(B4ProjectSummary.folder(path)) in Finder")
      }
    }
  }

  struct ProjectLibraryView: View {
    let session: ProjectSyncSession

    var body: some View {
      if let issue = session.libraryIssue {
        Text(issue).llaSmallMuted()
      } else if let library = session.library {
        LLACard(fill: .surface) {
          VStack(alignment: .leading, spacing: LLA.Space.s) {
            HStack {
              GlyphImage(.folder, role: .control)
              Text("B4 Projects").font(LLAFont.bodyStrong).accessibilityAddTraits(.isHeader)
              Spacer()
              if library.exists {
                RevealProject(path: library.folder)
              } else {
                Button("Create B4 Projects") { Task { await session.discover(create: true) } }
                  .buttonStyle(.llaOutline)
                  .accessibilityIdentifier("project-library-create")
              }
            }
            Text(verbatim: B4ProjectSummary.folder(library.folder))
              .font(LLAFont.codeSmall).textSelection(.enabled)
            Text(
              "Drop a trusted folder here to review it in place. Or add it to B4 Projects in Finder. Nothing uploads until you approve a backup."
            ).llaSmallMuted()
            ForEach(session.candidates) { candidate in
              Divider()
              HStack(spacing: LLA.Space.s) {
                Text(verbatim: (candidate.project as NSString).lastPathComponent)
                  .font(LLAFont.bodyStrong).lineLimit(2).truncationMode(.middle)
                Spacer()
                RevealProject(path: candidate.project)
                Button("Review…") {
                  session.choose(ProjectFolder.url(candidate.project))
                }
                .buttonStyle(.llaOutline)
                .accessibilityLabel("Review \(candidate.project) for backup")
                .accessibilityIdentifier("project-library-review")
              }
            }
            if library.truncated {
              Text("Only some folders are listed. Choose a folder directly to review it.").llaSmallMuted()
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }

  struct ProjectInspectionView: View {
    let report: ProjectInspection

    var body: some View {
      LLACard(fill: .surface) {
        VStack(alignment: .leading, spacing: LLA.Space.s) {
          Text(report.canSync ? "Ready for backup" : "Check this folder")
            .font(LLAFont.bodyStrong).accessibilityAddTraits(.isHeader)
          if report.canSync {
            let size = ByteCountFormatter.string(fromByteCount: Int64(report.byteCount), countStyle: .file)
            Text(
              "\(report.fileCount) files · \(size) · \(report.agents.count) agents · \(report.tools.count) tools"
            )
            .llaSmall()
            if let digest = report.treeSha256 {
              Text("Source \(digest)").font(LLAFont.codeSmall)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !report.agents.isEmpty || !report.tools.isEmpty || !report.dependencies.isEmpty {
              DisclosureGroup("Agents, tools and packages") {
                VStack(alignment: .leading, spacing: LLA.Space.xs) {
                  names("Agents", report.agents)
                  names("Tools", report.tools)
                  names("Packages", report.dependencies)
                  names("Candidate edits", report.edits)
                }.frame(maxWidth: .infinity, alignment: .leading)
              }.font(LLAFont.smallStrong)
            }
            Text(
              report.canPreview
                ? "Eligible for a preview review. Deployment requires separate approval and an operator grant."
                : "Backups are available. Automatic previews are unavailable for this project."
            )
            .llaSmallMuted()
          }
          ForEach(report.issues.indices, id: \.self) { index in
            Text(verbatim: report.issues[index]).font(LLAFont.small).foregroundStyle(LLA.Color.danger)
          }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .accessibilityIdentifier("project-sync-inspection")
    }

    @ViewBuilder private func names(_ heading: String, _ values: [String]) -> some View {
      if !values.isEmpty {
        Text(heading).font(LLAFont.smallStrong)
        Text(verbatim: values.joined(separator: ", ")).font(LLAFont.codeSmall)
      }
    }
  }

  struct ProjectUsageView: View {
    let session: ProjectSyncSession

    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.xs) {
        Button(session.usage == nil ? "Storage & activity" : "Refresh storage & activity") {
          Task { await session.checkUsage() }
        }
        .buttonStyle(.llaLink)
        .accessibilityIdentifier("project-storage-activity")
        if let issue = session.usageIssue {
          Text(issue).llaSmallMuted()
        } else if let usage = session.usage {
          Text(verbatim: Self.stored(usage)).llaSmall()
          Text(
            "Last check · \(usage.queuedJobs) queued · \(usage.inFlightJobs) in progress · \(usage.cleanupPending) pending cleanup"
          )
          .llaSmallMuted()
        }
      }
    }

    /// What the account stores, against each limit it has.
    static func stored(_ usage: ProjectUsageSummary) -> String {
      let count = usage.projectCount.formatted()
      let projects =
        usage.projectLimit.map { "\(count) of \($0.formatted()) projects" }
        ?? (usage.projectCount == 1 ? "1 project" : "\(count) projects")
      let used = bytes(usage.storedBytes)
      let storage = usage.storageLimitBytes.map { "\(used) of \(bytes($0))" } ?? used
      return "\(projects) · \(storage) stored"
    }

    private static func bytes(_ value: Int) -> String {
      ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
    }
  }
#endif
