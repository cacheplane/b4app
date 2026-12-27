#if os(macOS)
  import SwiftUI
  import WorkspaceProtocol

  struct ImportInspector: View {
    let browser: ImportBrowser
    let focus: FocusState<ImportField?>.Binding
    let reveal: Int
    private struct Viewport: Equatable {
      let size: CGSize
      let atEnd: Bool
    }
    @Binding var editing: Bool
    @State private var position = ScrollPosition()

    var body: some View {
      let reviewID = browser.review?.id
      Group {
        ScrollView {
          VStack(alignment: .leading, spacing: LLA.Space.m) {
            if let row = browser.selected {
              heading(row)
              HStack {
                RuntimeMark(kind: row.source.kind)
                Text(verbatim: row.source.providerName + " · " + browser.label(row.source))
              }
              Text(verbatim: row.folder.path ?? "Original folder unavailable").fixedSize(
                horizontal: false, vertical: true)
              if let time = row.updated {
                Text(time, format: .dateTime.year().month().day().hour().minute()).foregroundStyle(
                  LLA.Color.muted)
              } else {
                Text("Time unknown")
              }
              if !browser.projects {
                Button("Show in Projects") { browser.switchProjects(true) }.buttonStyle(.link)
              }
              Divider()
              details(row)
              if let review = browser.review {
                consequences(review)
              }
            } else {
              Text("Select a session to see its details.").foregroundStyle(LLA.Color.muted)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(LLA.Space.l)
            .id(browser.selection)
        }
        .scrollPosition($position)
        .onChange(of: reveal) { position.scrollTo(edge: .bottom) }
        .onScrollGeometryChange(for: Viewport.self) { geometry in
          Viewport(
            size: geometry.containerSize,
            atEnd: geometry.visibleRect.maxY >= geometry.contentSize.height - LLA.Space.l
              && geometry.contentSize.height > 0)
        } action: { _, viewport in
          if let reviewID {
            browser.viewportChanged(reviewID: reviewID, size: viewport.size, endVisible: viewport.atEnd)
          }
        }
        .id(reviewID)
      }
    }

    private func finishEditing() {
      editing = false
      focus.wrappedValue = .search
    }

    @ViewBuilder private func heading(_ row: ImportRow) -> some View {
      if editing, browser.review != nil {
        Text("Thread name").font(LLAFont.smallStrong)
        HStack {
          TextField(
            "Thread name",
            text: Binding(get: { browser.edits[row.id] ?? row.title }, set: { browser.edit($0) })
          )
          .focused(focus, equals: .name)
          .task {
            await Task.yield()
            if !Task.isCancelled && editing { focus.wrappedValue = .name }
          }
          .onSubmit { finishEditing() }
          .accessibilityLabel("Thread name")
          .accessibilityIdentifier("sessionImport.name")
          Button("Done") { finishEditing() }
            .accessibilityIdentifier("sessionImport.finishEditing")
        }
      } else {
        HStack(alignment: .firstTextBaseline) {
          Text(verbatim: browser.name).font(LLAFont.title)
          if browser.review != nil {
            Button {
              editing = true
            } label: {
              Image(systemName: Glyph.rename.symbol)
            }
            .help("Edit thread name (⌘R)")
            .accessibilityLabel("Edit thread name").accessibilityIdentifier("sessionImport.edit")
          }
        }
      }
      if browser.name != row.title {
        Text(verbatim: "Original name · " + row.title).font(LLAFont.small)
        Text("The new name applies only in b4app.").font(LLAFont.small)
      }
    }

    @ViewBuilder private func details(_ row: ImportRow) -> some View {
      switch row.state {
      case .candidate:
        if browser.guarded[row.source.id] == false {
          Text("Update the coordinator to import reviewed sessions.")
        }
        if browser.previews {
          switch browser.preview {
          case .available(let user, let assistant):
            excerpt("You", user)
            if let assistant { excerpt(row.source.providerName, assistant) }
            Text("Preview stays on this Mac").font(LLAFont.small).foregroundStyle(LLA.Color.muted)
          case nil where browser.review == nil: ProgressView("Loading preview…").controlSize(.small)
          default: Text("Preview unavailable. Check the folder and time before importing.")
          }
        }
      case .owned: Text("Already in b4app. Open the existing thread to continue.")
      case .archivedOwner: Text("This thread is archived. Opening it keeps it archived.")
      case .deletedOwner: Text("The previous thread was deleted. This session can’t be imported again.")
      case .busy: Text("Finish work in the original app, close the session and refresh.")
      case .ambiguous: Text("Conflicting records refer to this session. Repair the source and refresh.")
      case .missingFolder: Text("The original folder couldn’t be verified. Restore it and refresh.")
      }
    }

    private func excerpt(_ label: String, _ text: ThreadPreview.Excerpt) -> some View {
      VStack(alignment: .leading, spacing: LLA.Space.xs) {
        Text(verbatim: label).font(LLAFont.smallStrong).foregroundStyle(LLA.Color.muted)
        Text(verbatim: text.text + (text.truncated ? "…" : "")).fixedSize(horizontal: false, vertical: true)
      }
    }

    private func consequences(_ review: ImportBrowser.Review) -> some View {
      VStack(alignment: .leading, spacing: LLA.Space.s) {
        Divider()
        Text("Before you import").font(LLAFont.bodyStrong).accessibilityAddTraits(.isHeader)
        Text(
          "Close this session in \(review.row.source.providerName) first. You’ll continue the same conversation here."
        )
        if let environment = review.environment {
          Text(verbatim: "Current environment · " + environment.displayName)
          ForEach(environment.folders.filter { $0.path != review.row.folder.path }) { folder in
            Text(verbatim: "Future turns may also use " + folder.path)
          }
          Text("Folder access is checked again at import.")
        } else {
          Text("The original folder determines the environment. Future turns can use its other folders.")
        }
        Text("Messages sync to your signed-in b4app devices. Large histories can arrive in batches.")
        Text("Local history can include sessions from a previous login.")
      }.fixedSize(horizontal: false, vertical: true)
    }
  }
#endif
