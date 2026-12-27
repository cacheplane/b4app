#if os(macOS)
  import SwiftUI
  import WorkspaceProtocol

  struct ImportSourcesView: View {
    let browser: ImportBrowser
    var body: some View {
      let connections = browser.workspace?.connections ?? []
      VStack(alignment: .leading, spacing: LLA.Space.l) {
        Text("Choose local connections").font(LLAFont.title)
        Text(
          "The selected conversation can show local messages, including work from a previous login. Only the connections you choose will be read."
        )
        .fixedSize(horizontal: false, vertical: true)
        Toggle(
          "Show message previews on this Mac",
          isOn: Binding(get: { browser.previews }, set: { browser.setPreviews($0) })
        )
        .accessibilityIdentifier("sessionImport.previews")
        ScrollView {
          VStack(alignment: .leading, spacing: LLA.Space.m) {
            ForEach(connections) { source in
              Toggle(
                isOn: Binding(
                  get: { browser.chosen.contains(source.id) },
                  set: {
                    if $0 { browser.chosen.insert(source.id) } else { browser.chosen.remove(source.id) }
                  })
              ) {
                HStack {
                  RuntimeMark(kind: source.kind)
                  Text(source.providerName).font(LLAFont.bodyStrong)
                  Text(verbatim: browser.label(source))
                  if let remedy = source.importRemedy { Text(verbatim: remedy).font(LLAFont.small) }
                }
              }.disabled(source.importRemedy != nil)
            }
            if !connections.contains(where: { $0.importRemedy == nil }) {
              Text("Check a local Codex or Claude Code connection in Settings to list sessions.")
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
        HStack {
          Button("Connection Settings…") {
            browser.close(); browser.workspace?.openSettings(.connections)
          }
          Spacer()
          Button("Cancel") { browser.close() }
          Button("Show Sessions") {
            guard NSApp.currentEvent?.isRepeatedKey != true else { return }
            browser.show()
          }
          .keyboardShortcut(.defaultAction)
          .buttonStyle(.borderedProminent)
          .disabled(!connections.contains { browser.chosen.contains($0.id) && $0.importRemedy == nil })
          .accessibilityIdentifier("sessionImport.show")
        }
      }.padding(LLA.Space.xl)
    }
  }

  struct ImportProgress: View {
    let browser: ImportBrowser
    var body: some View {
      VStack(alignment: .leading, spacing: LLA.Space.xs) {
        ScrollView(.horizontal) {
          HStack(spacing: LLA.Space.l) {
            ForEach(browser.sources) { source in
              HStack(spacing: LLA.Space.xs) {
                RuntimeMark(kind: source.kind, height: 12)
                Text(verbatim: browser.label(source))
                switch browser.scans[source.id] {
                case .loading, .none: ProgressView().controlSize(.mini); Text("Loading…")
                case .failed: Text("Check connection")
                case .complete(let count, let limited, let skipped):
                  Text(count == 0 ? "No sessions" : count == 1 ? "1 session" : "\(count) sessions")
                  if limited { Text("Recent only") }
                  if skipped > 0 { Text("\(skipped) skipped") }
                }
                if let status = browser.scans[source.id], status != .loading, !status.complete {
                  Button("Retry") { browser.refresh(source) }.buttonStyle(.link)
                }
              }
            }
          }
        }
        if browser.scans.values.contains(where: { $0 != .loading && !$0.complete }) {
          Text("Showing recent sessions. Some results may be missing.")
        }
      }.font(LLAFont.small).foregroundStyle(LLA.Color.muted).padding(.horizontal, LLA.Space.l).padding(
        .bottom, LLA.Space.s)
    }
  }

  struct ImportFolders: View {
    let browser: ImportBrowser
    let horizontal: Bool
    var body: some View {
      ScrollViewReader { proxy in
        ScrollView(horizontal ? .horizontal : .vertical) {
          let layout = horizontal ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout())
          layout {
            ForEach(browser.folders, id: \.self) { folder in
              let selected = folder == browser.folder
              Button {
                browser.chooseFolder(folder)
              } label: {
                HStack {
                  GlyphImage(selected ? .folderChosen : .folder, role: .inline)
                    .foregroundStyle(LLA.Color.muted)
                  Text(verbatim: browser.catalog.folderNames[folder] ?? folder.leaf).lineLimit(2)
                    .truncationMode(.middle)
                  Spacer()
                  Text("\(browser.folderCounts[folder,default:0])").monospacedDigit()
                }.padding(LLA.Space.s)
                  .background(
                    selected ? LLA.Color.selection : Color.clear,
                    in: RoundedRectangle(cornerRadius: LLA.Radius.input)
                  )
                  .contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).id(folder)
            }
          }.padding(LLA.Space.s)
        }.onChange(of: browser.folder, initial: true) {
          if let folder = browser.folder { proxy.scrollTo(folder) }
        }
      }.background(LLA.Color.surface)
    }
  }

  struct ImportResults: View {
    @State private var position = ScrollPosition(edge: .top)
    private struct Selection: Equatable {
      let key: ImportKey?
      let searching: Bool
    }
    let browser: ImportBrowser
    private func section(_ row: ImportRow) -> String {
      if browser.searching {
        if browser.projects { return row.folder == browser.folder ? "In this folder" : "Other projects" }
        return "Search results"
      }
      if browser.projects { return browser.catalog.folderNames[row.folder] ?? row.folder.leaf }
      return row.day()
    }

    var body: some View {
      let rows = browser.rows
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: LLA.Space.xs) {
            if browser.projects, let folder = browser.folder, browser.folderCounts[folder] == nil {
              Text("No matches in this folder").font(LLAFont.smallStrong)
              clearFilters
            } else if rows.isEmpty {
              if browser.scans.values.contains(.loading) {
                ProgressView("Looking for sessions…")
              } else if browser.searching || browser.provider != nil {
                Text("No matching sessions").font(LLAFont.bodyStrong)
                clearFilters
              } else if !browser.partial {
                Text("No local sessions found.")
              } else {
                Text("Check the source status above and retry.")
              }
            }
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
              let heading = section(row)
              if index == 0 || heading != section(rows[index - 1]) {
                Text(verbatim: heading).font(LLAFont.smallStrong).foregroundStyle(LLA.Color.muted)
                  .padding(.leading, LLA.Space.s).padding(.top, LLA.Space.s)
              }
              let selected = browser.selection == row.id
              Button {
                browser.select(row.id)
              } label: {
                VStack(alignment: .leading, spacing: LLA.Space.xs) {
                  HStack {
                    Text(verbatim: row.title).font(LLAFont.bodyStrong).lineLimit(1)
                    Spacer()
                    if !row.status.isEmpty { Text(row.status).font(LLAFont.caption) }
                  }
                  HStack {
                    RuntimeMark(kind: row.source.kind, height: 12)
                    Text(
                      verbatim: row.source.providerName + " · " + browser.label(row.source) + " · "
                        + (browser.catalog.folderNames[row.folder] ?? row.folder.leaf)
                    )
                    .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let time = row.updated { Text(time, style: .relative).lineLimit(1).fixedSize() }
                  }.font(LLAFont.small).foregroundStyle(LLA.Color.muted)
                }.padding(LLA.Space.s)
                  .background(
                    selected ? LLA.Color.selection : Color.clear,
                    in: RoundedRectangle(cornerRadius: LLA.Radius.input)
                  )
                  .contentShape(Rectangle())
              }.buttonStyle(.plain).id(row.id)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityValue("\(index+1) of \(rows.count)")
                .accessibilityIdentifier("sessionImport.result")
            }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(LLA.Space.s)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) {
          $0.contentOffset.y
        } action: { _, offset in
          browser.listOffset = offset
        }
        .onChange(of: Selection(key: browser.selection, searching: browser.searching), initial: true) {
          _, next in
          if !next.searching, let offset = browser.restoreOffset {
            browser.restoreOffset = nil
            position.scrollTo(y: offset)
          } else if let key = next.key {
            proxy.scrollTo(key)
          }
        }
      }
    }
    private var clearFilters: some View {
      HStack {
        if browser.searching { Button("Clear Search") { browser.clearSearch() } }
        if browser.provider != nil { Button("Show All Providers") { browser.filter(nil) } }
      }
    }
  }
#endif
