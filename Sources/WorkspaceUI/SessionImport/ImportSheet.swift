#if os(macOS)
  import AppKit
  import SwiftUI
  import WorkspaceProtocol

  /// The workspace model is shared across windows. Bind just the last active
  /// workspace window to this browser, even when the palette owns key focus.
  struct ImportPresenter: ViewModifier {
    let model: WorkspaceModel
    @Environment(\.appearsActive) var active
    @State private var windowID = UUID()
    @State private var size = CGSize(width: 1080, height: 700)

    func body(content: Content) -> some View {
      content
        .onAppear { if model.importPresenter == nil { model.importPresenter = windowID } }
        .onChange(of: active, initial: true) { if active { model.importPresenter = windowID } }
        .onGeometryChange(for: CGSize.self) {
          $0.size
        } action: {
          size = $0
        }
        .onDisappear { model.unregisterImportPresenter(windowID) }
        .sheet(
          item: Binding(
            get: {
              guard let browser = model.importBrowser, browser.presenter == windowID else { return nil }
              return browser
            },
            set: { (value: ImportBrowser?) in
              if value == nil, model.importBrowser?.presenter == windowID { model.importBrowser?.close() }
            })
        ) { browser in
          ImportSheet(browser: browser)
            .frame(width: min(1080, max(470, size.width - 32)), height: min(700, max(460, size.height - 28)))
            .interactiveDismissDisabled(browser.locked || browser.review != nil)
        }
    }
  }

  enum ImportField { case search, name }

  struct ImportSheet: View {
    let browser: ImportBrowser
    @FocusState private var focus: ImportField?
    @State private var reveal = 0
    // The editor belongs to a review. AppKit can move focus through nil or
    // restore search while mounting the text field after a mouse click.
    @State private var editingName = false

    private var browsing: Bool {
      browser.phase == .browsing || browser.phase == .submitting
        || (browser.phase == .opening && browser.selected != nil)
    }
    var body: some View {
      GeometryReader { proxy in
        VStack(alignment: .leading, spacing: 0) {
          HStack {
            Text("Import Session").font(LLAFont.title)
            Spacer()
            if browsing { filters.disabled(browser.locked) }
          }.padding(LLA.Space.l)
          Divider()
          if browser.phase == .choosing {
            ImportSourcesView(browser: browser)
          } else if browsing {
            VStack(spacing: 0) {
              tools
              ImportProgress(browser: browser)
              Divider()
              panes(size: proxy.size)
            }.disabled(browser.locked)
            if let message = browser.message {
              Text(verbatim: message).fixedSize(horizontal: false, vertical: true).padding(.horizontal)
            }
            Divider()
            footer
          } else {
            recovery
          }
        }
        .font(LLAFont.body)
        .foregroundStyle(LLA.Color.ink)
        .tint(LLA.Color.accent)
        .background(LLA.Color.bg)
        .onChange(of: browser.phase) { _, phase in
          if phase == .browsing { focus = .search }
        }
        .onChange(of: browser.review?.id) {
          editingName = false
          if focus == .name { focus = .search }
        }
        .onChange(of: browser.message) {
          if let text = browser.message { AccessibilityNotification.Announcement(text).post() }
        }
        .onChange(of: browser.scans) {
          AccessibilityNotification.Announcement("\(browser.rows.count) sessions shown").post()
        }
        .onExitCommand { escape() }
        .onKeyPress(keys: [.return], phases: .down) { key in
          guard focus == nil, key.modifiers.isEmpty, browser.phase == .browsing, browser.review == nil,
            !composing
          else { return .ignored }
          activate()
          return .handled
        }
        .onKeyPress(keys: [.upArrow, .downArrow]) { key in
          guard browsing, focus != .name, !composing, !browser.rows.isEmpty else { return .ignored }
          let index = browser.rows.firstIndex { $0.id == browser.selection } ?? 0
          let next = ThreadSearch.step(index, by: key.key == .upArrow ? -1 : 1, count: browser.rows.count)
          browser.select(browser.rows[next].id)
          return .handled
        }
        .onKeyPress(keys: ["f"], phases: .down) { key in
          guard key.modifiers == .command, focus != .name, browsing else { return .ignored }
          focus = .search
          return .handled
        }
        .onKeyPress(phases: [.down, .repeat]) { press in
          guard browsing, !browser.locked, focus == nil, !composing,
            press.modifiers.isSubset(of: [.shift, .capsLock]),
            press.characters.first?.isLetter == true || press.characters.first?.isNumber == true
          else { return .ignored }
          focus = .search
          browser.search(browser.query + press.characters)
          return .handled
        }
      }
    }

    private var composing: Bool {
      (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    private func escape() {
      guard !browser.locked, !composing else { return }
      if editingName {
        editingName = false
        focus = .search
      } else if browser.review != nil {
        browser.back(); focus = .search
      } else if browser.searching {
        browser.search(""); focus = .search
      } else {
        browser.close()
      }
    }

    private func activate() {
      guard !composing, browser.review == nil, NSApp.currentEvent?.isRepeatedKey != true else { return }
      if browser.selected?.owner != nil { browser.openOwner() } else { browser.beginReview() }
    }

    private var filters: some View {
      HStack {
        let providers = Set(browser.sources.map(\.kind))
        if providers.count > 1 {
          filterButton(nil, "All", "all")
          filterButton(.codex, "Codex", "codex")
          filterButton(.claude, "Claude Code", "claude")
        } else if let source = browser.sources.first {
          RuntimeMark(kind: source.kind)
          Text(source.providerName)
        }
        Button {
          for source in browser.sources { browser.refresh(source) }
        } label: {
          Image(systemName: "arrow.clockwise")
        }.accessibilityLabel("Refresh sessions").accessibilityIdentifier("sessionImport.refresh")
      }
    }

    private func filterButton(_ kind: ConnectionKind?, _ label: String, _ identifier: String) -> some View {
      let count = browser.catalog.all.filter { kind == nil || $0.source.kind == kind }.count
      let suffix = browser.partial ? (count > 0 ? "\(count)+" : "…") : "\(count)"
      return segment("\(label) \(suffix)", selected: browser.provider == kind, id: identifier) {
        browser.filter(kind)
      }
    }

    private func segment(
      _ title: String, selected: Bool, id: String, action: @escaping () -> Void
    ) -> some View {
      Button(title, action: action)
        .buttonStyle(.bordered)
        .tint(selected ? LLA.Color.accent : LLA.Color.muted)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("sessionImport." + id)
    }

    private var tools: some View {
      HStack {
        segment("Recents", selected: !browser.projects, id: "recents") { browser.switchProjects(false) }
        segment("Projects", selected: browser.projects, id: "projects") { browser.switchProjects(true) }
        HStack {
          Image(systemName: "magnifyingglass")
          TextField(
            browser.resolvedQuery == nil ? "Search sessions and projects" : "Resume command",
            text: Binding(get: { browser.query }, set: { browser.search($0) })
          )
          .textFieldStyle(.plain)
          .focused($focus, equals: .search)
          .onSubmit { activate() }
          .onKeyPress(.escape) {
            guard !composing else { return .ignored }; escape(); return .handled
          }
          .accessibilityIdentifier("sessionImport.search")
          if browser.searching {
            Button {
              browser.search(""); focus = .search
            } label: {
              Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain).accessibilityLabel("Clear Search")
          }
        }.padding(LLA.Space.s).background(
          LLA.Color.surface, in: RoundedRectangle(cornerRadius: LLA.Radius.input))
      }.padding(.horizontal, LLA.Space.l).padding(.vertical, LLA.Space.s)
    }

    private func panes(size: CGSize) -> some View {
      VStack(spacing: 0) {
        if browser.projects && size.width < 1000 {
          ImportFolders(browser: browser, horizontal: true); Divider()
        }
        let results = ImportResults(browser: browser)
        let inspector = ImportInspector(
          browser: browser, focus: $focus, reveal: reveal, editing: $editingName)
        if size.width < 620 {
          results.frame(height: min(135, size.height * 0.22))
          Divider()
          inspector
        } else {
          HStack(spacing: 0) {
            if browser.projects && size.width >= 1000 {
              ImportFolders(browser: browser, horizontal: false).frame(width: size.width * 0.19)
              Divider()
            }
            results
            Divider()
            inspector.frame(width: size.width * (size.width < 800 ? 0.57 : 0.46))
          }
        }
      }
    }

    private var footer: some View {
      VStack(alignment: .leading, spacing: LLA.Space.s) {
        if browser.review != nil {
          Label(
            "Deleting this thread on any device can delete the original session and its subagent files. Archive it to keep the original.",
            systemImage: "exclamationmark.triangle"
          )
          .font(LLAFont.smallStrong).foregroundStyle(LLA.Color.danger).fixedSize(
            horizontal: false, vertical: true)
        }
        HStack {
          if browser.phase == .submitting {
            ProgressView().controlSize(.small)
            Text("Importing… Closing this window cannot undo a committed import.").fixedSize(
              horizontal: false, vertical: true)
          } else if browser.phase == .opening {
            ProgressView("Opening thread…")
          } else {
            Toggle(
              "Hide previews", isOn: Binding(get: { !browser.previews }, set: { browser.setPreviews(!$0) })
            )
            .accessibilityIdentifier("sessionImport.hide")
            Spacer()
            if browser.review != nil {
              if !browser.consequencesSeen {
                Button("Show details") { reveal += 1 }.accessibilityIdentifier("sessionImport.consequences")
              }
              Button("Back") {
                browser.back(); focus = .search
              }.accessibilityIdentifier("sessionImport.back")
              Button(browser.busy ? "Try Again" : "Import Session") {
                guard !composing, NSApp.currentEvent?.isRepeatActivation != true else { return }
                browser.confirm()
              }.keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent).disabled(!browser.canConfirm)
                .accessibilityIdentifier("sessionImport.confirm")
            } else {
              Button("Cancel") { browser.close() }.accessibilityIdentifier("sessionImport.cancel")
              if let row = browser.selected, [.owned, .archivedOwner].contains(row.state) {
                Button("Open Thread") { browser.openOwner() }.disabled(row.owner == nil)
                  .buttonStyle(.borderedProminent).accessibilityIdentifier("sessionImport.open")
              } else {
                Button("Review") { browser.beginReview() }.buttonStyle(.borderedProminent)
                  .disabled(
                    browser.selected?.state != .candidate
                      || browser.selected.flatMap { browser.guarded[$0.source.id] } != true
                  )
                  .accessibilityIdentifier("sessionImport.review")
              }
            }
          }
        }
      }.padding(LLA.Space.l)
    }

    private var recovery: some View {
      VStack(spacing: LLA.Space.l) {
        Spacer()
        switch browser.phase {
        case .committed: Text(browser.didImport ? "Imported." : "Session in b4app").font(LLAFont.title)
        case .checking: ProgressView("Checking ownership…")
        case .opening: ProgressView("Opening thread…")
        case .unknown, .inconclusive:
          Text(
            browser.phase == .unknown
              ? "Import outcome unknown" : "No owner found yet. The recent list may be incomplete.")
          if !browser.active { Text("Reconnect to the same workspace to check status.") }
        default: EmptyView()
        }
        if let message = browser.message { Text(verbatim: message) }
        Spacer()
        HStack {
          Button("Close") { browser.close() }.disabled(browser.locked)
          if browser.phase == .committed {
            Button("Open Thread") { browser.openOwner() }.disabled(!browser.active).accessibilityIdentifier(
              "sessionImport.open")
          } else if browser.intent != nil {
            Button("Check Status") { browser.checkStatus() }.disabled(!browser.active || browser.locked)
            if browser.phase == .inconclusive {
              Button("Retry Same Import") { browser.replay() }.disabled(!browser.active)
            }
          }
        }
      }.frame(maxWidth: .infinity).padding()
    }
  }

  private extension NSEvent {
    var isRepeatedKey: Bool { type == .keyDown && isARepeat }
    var isRepeatActivation: Bool {
      isRepeatedKey || ((type == .leftMouseUp || type == .leftMouseDown) && clickCount > 1)
    }
  }
#endif
