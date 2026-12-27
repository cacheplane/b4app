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
    @State private var navigation: ImportKey?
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
        .background { ImportKeyCommands(handle: command) }
        .onChange(of: browser.review?.id) {
          editingName = false
          navigation = nil
          if browser.phase == .browsing { focus = .search }
        }
        .task(id: browser.review?.id) {
          guard browser.review != nil else { return }
          // Let AppKit finish announcing the field and sheet before the warning.
          // Back, a new selection, and dismissal cancel the old review's task.
          try? await Task.sleep(for: .milliseconds(650))
          guard !Task.isCancelled, browser.phase == .browsing, !editingName else { return }
          var warning = AttributedString(
            "Review session. Messages sync to your devices. Deleting the thread can delete the original session. Escape goes back."
          )
          warning.accessibilitySpeechAnnouncementPriority = .high
          AccessibilityNotification.Announcement(warning).post()
        }
        .onChange(of: browser.message) {
          if let text = browser.message { AccessibilityNotification.Announcement(text).post() }
        }
        .onChange(of: browser.scans) {
          if browser.phase == .browsing, browser.review == nil, !browser.scans.values.contains(.loading) {
            Announcement.post(
              browser.rows.count == 1 ? "1 session shown" : "\(browser.rows.count) sessions shown")
          }
        }
        .task(id: navigation) {
          // Coalesce held arrows and keep titles, paths and messages out of speech.
          guard let navigation else { return }
          try? await Task.sleep(for: .milliseconds(450))
          guard !Task.isCancelled, browser.phase == .browsing, browser.review == nil,
            browser.selection == navigation,
            let index = browser.rows.firstIndex(where: { $0.id == navigation })
          else { return }
          Announcement.post(
            "\(browser.rows[index].source.providerName), \(index + 1) of \(browser.rows.count)")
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
          guard browser.phase == .browsing, focus != .name, !composing, !browser.rows.isEmpty else {
            return .ignored
          }
          let index = browser.rows.firstIndex { $0.id == browser.selection } ?? 0
          let next = ThreadSearch.step(index, by: key.key == .upArrow ? -1 : 1, count: browser.rows.count)
          let row = browser.rows[next]
          browser.select(row.id)
          navigation = row.id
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

    private func command(_ key: String) -> Bool {
      guard browser.phase == .browsing, !editingName else { return false }
      switch key {
      case "1", "2": switchView(key == "2")
      case "f": focus = .search
      case "r" where browser.review != nil: editingName = true
      case "d" where browser.review != nil && !browser.consequencesSeen: reveal += 1
      case "\r", "\u{3}":
        // Consume even when details have not been shown. Never fall through
        // to the search field's submit action or bypass the review gate.
        if browser.canConfirm { browser.confirm() }
      default: return false
      }
      return true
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
        browser.clearSearch(); focus = .search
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
          Image(systemName: Glyph.checkAgain.symbol)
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

    private func switchView(_ projects: Bool) {
      guard !composing else { return }
      browser.switchProjects(projects)
      if !editingName { focus = .search }
    }

    private var tools: some View {
      HStack {
        segment("Recents", selected: !browser.projects, id: "recents") { switchView(false) }
          .help("Recents (⌘1)")
        segment("Projects", selected: browser.projects, id: "projects") { switchView(true) }
          .help("Projects (⌘2)")
        HStack {
          GlyphImage(.search, role: .inline).foregroundStyle(LLA.Color.muted)
          TextField(
            browser.resolvedQuery == nil ? "Search sessions and projects" : "Resume command",
            text: Binding(get: { browser.query }, set: { browser.search($0) })
          )
          .textFieldStyle(.plain)
          .focused($focus, equals: .search)
          .task {
            // The chooser is replaced in place. Wait for AppKit to install the field.
            await Task.yield()
            if !Task.isCancelled && !editingName { focus = .search }
          }
          .accessibilityLabel("Search sessions and projects")
          .accessibilityHint("Use the arrow keys to select a session and Return to review it.")
          .onSubmit { activate() }
          .onKeyPress(.escape) {
            guard !composing else { return .ignored }; escape(); return .handled
          }
          .accessibilityIdentifier("sessionImport.search")
          if browser.searching {
            Button {
              browser.clearSearch(); focus = .search
            } label: {
              GlyphImage(.clearField, role: .inline).foregroundStyle(LLA.Color.muted)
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
          Label {
            Text(
              "Deleting this thread on any device can delete the original session and its subagent files. Archive it to keep the original."
            )
          } icon: {
            GlyphImage(.warning, role: .inline)
          }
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
                Button("Show details") { if !composing { reveal += 1 } }
                  .help("Show details (⌘D)")
                  .accessibilityHint("Press Command D to show the import details before confirming.")
                  .accessibilityIdentifier("sessionImport.consequences")
              }
              Button("Back") {
                browser.back(); focus = .search
              }.accessibilityIdentifier("sessionImport.back")
              Button(browser.busy ? "Try Again" : "Import Session") {
                guard !composing, NSApp.currentEvent?.isRepeatActivation != true else { return }
                browser.confirm()
              }
              .buttonStyle(.borderedProminent).disabled(!browser.canConfirm || editingName)
              .help("Import Session (⌘Return)")
              .accessibilityHint("Press Command Return to import this session.")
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

  /// SwiftUI button shortcuts in a sheet can be missed while a field editor
  /// owns first responder. Handle only this sheet's Command keys, before submit.
  private struct ImportKeyCommands: NSViewRepresentable {
    let handle: (String) -> Bool

    func makeNSView(context: Context) -> CommandsView { CommandsView() }
    func updateNSView(_ view: CommandsView, context: Context) { view.handle = handle }
    static func dismantleNSView(_ view: CommandsView, coordinator: ()) { view.stop() }

    final class CommandsView: NSView {
      var handle: ((String) -> Bool)?
      private var monitor: Any?
      private var pendingDeadKey = false

      func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pendingDeadKey = false
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
          guard let self, let window = self.window, event.window === window else { return event }
          let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
          // A layout can hold an accent before the field editor has a marked
          // range. Command keys do not resolve it. The next input key does.
          if modifiers.isDisjoint(with: [.command, .control]) {
            self.pendingDeadKey = event.characters?.isEmpty != false
            return event
          }
          guard modifiers == .command, let key = event.charactersIgnoringModifiers?.lowercased()
          else { return event }
          let marked = (window.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
          if self.pendingDeadKey || marked || event.isARepeat {
            return key == "\r" || key == "\u{3}" ? nil : event
          }
          return self.handle?(key) == true ? nil : event
        }
      }
    }
  }

  extension NSEvent {
    var isRepeatedKey: Bool { type == .keyDown && isARepeat }
    fileprivate var isRepeatActivation: Bool {
      isRepeatedKey || ((type == .leftMouseUp || type == .leftMouseDown) && clickCount > 1)
    }
  }
#endif
