#if os(macOS)
  import Foundation
  import Observation
  import WorkspaceClient
  import WorkspaceProtocol

  @MainActor @Observable final class ImportBrowser: Identifiable {
    enum Phase: Equatable {
      case choosing, browsing, submitting, unknown, checking, inconclusive, opening, committed, ended
    }
    struct Review: Equatable {
      let id = UUID()
      let row: ImportRow
      let generation: Int
      let environment: WorkEnvironment?
      let params: ThreadPreview.Params
    }
    enum Scan: Equatable {
      case loading, failed, complete(count: Int, limited: Bool, skipped: Int)
      var complete: Bool {
        if case .complete(_, false, 0) = self { return true }
        return false
      }
    }
    let id = UUID()
    weak var workspace: WorkspaceModel?
    let accountID: String
    let accountGeneration: Int
    let presenter: UUID?
    let initialNavigation: Int
    var phase = Phase.choosing {
      didSet {
        if phase == .browsing { scheduleReads() }
      }
    }
    var chosen: Set<String>
    private var labels: [String: String]
    func label(_ source: Connection) -> String { labels[source.id] ?? source.importLabel }
    private var viewport: CGSize?
    func viewportChanged(reviewID: UUID, size: CGSize, endVisible: Bool) {
      guard review?.id == reviewID else { return }
      if viewport != size {
        consequencesSeen = false
        viewport = size
      }
      if endVisible { consequencesSeen = true }
    }
    var sources: [Connection] = []
    var scans: [String: Scan] = [:]
    var guarded: [String: Bool] = [:]
    var didImport = false
    var generations: [String: Int] = [:]
    var catalog = ImportCatalog([])
    var rows: [ImportRow] = []
    var folders: [ImportFolder] = []
    var folderCounts: [ImportFolder: Int] = [:]
    var folder: ImportFolder?
    var projects = false
    var provider: ConnectionKind?
    var query = ""
    var resolvedQuery: String?
    var selection: ImportKey?
    var selected: ImportRow? { rows.first { $0.id == selection } }
    var interacted = false
    @ObservationIgnored var listOffset: CGFloat = 0
    @ObservationIgnored var restoreOffset: CGFloat?
    private var anchor: (ImportKey?, ImportFolder?, CGFloat)?
    private var restoring: ImportKey?
    var previews = true
    var preview: ThreadPreview.Result?
    var review: Review?
    var consequencesSeen = false
    var edits: [ImportKey: String] = [:]
    var message: String?
    var busy = false
    var intent: ImportIntent?
    var ownerID: String?
    var outcomeKey: ImportKey?
    @ObservationIgnored private var waiting: [Connection] = []
    @ObservationIgnored private var readers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var previewWorker: Task<Void, Never>?
    @ObservationIgnored private var previewGeneration = 0
    @ObservationIgnored private var settled = false
    @ObservationIgnored var action: Task<Void, Never>?
    /// What the limits of the sheet's own reads are measured on; a test gives its own.
    @ObservationIgnored var limitClock: any Clock<Duration> = ContinuousClock()

    init(workspace: WorkspaceModel, accountID: String) {
      self.workspace = workspace
      self.accountID = accountID
      self.accountGeneration = workspace.accountGeneration
      self.initialNavigation = workspace.navigationGeneration
      self.presenter = workspace.importPresenter
      self.labels = ImportCatalog.labels(workspace.connections)
      self.chosen = Set(workspace.connections.filter { $0.importRemedy == nil }.map(\.id))
    }
    var active: Bool {
      guard let workspace else { return false }
      return workspace.importBrowser === self && workspace.link == .ready
        && workspace.accountGeneration == accountGeneration
        && workspace.accountStatus?.account?.id == accountID && workspace.accountStatus?.state == .signedIn
    }
    var locked: Bool { [.submitting, .checking, .opening].contains(phase) }
    var partial: Bool { scans.values.contains { !$0.complete } }
    var searching: Bool { !query.isEmpty || resolvedQuery != nil }
    var environment: WorkEnvironment? {
      guard let path = selected?.folder.path else { return nil }
      return workspace?.environments.first { $0.folders.contains { $0.path.utf8.elementsEqual(path.utf8) } }
    }
    func show() {
      guard active, phase == .choosing, let workspace else { return }
      sources = workspace.connections.filter { chosen.contains($0.id) && $0.importRemedy == nil }
      guard !sources.isEmpty else { return }
      phase = .browsing
      for source in sources { refresh(source) }
    }

    func refresh(_ source: Connection) {
      guard active, phase == .browsing, sources.contains(where: { $0.id == source.id }) else { return }
      let eligible = source.matchesImportSource(workspace?.connection(id: source.id))
      removeSource(source.id, reloading: eligible)
      guard eligible else { return }
      waiting.append(source)
      scheduleReads()
    }

    private func removeSource(_ id: String, reloading: Bool = false) {
      generations[id, default: 0] += 1
      readers[id]?.cancel()
      waiting.removeAll { $0.id == id }
      scans[id] = reloading ? .loading : .failed
      guarded[id] = nil
      if selection?.connectionID == id {
        restoring = selection
        change(nil)
      }
      catalog = ImportCatalog(catalog.all.filter { $0.id.connectionID != id })
      project()
    }

    /// A cancelled client still occupies its slot until close completes.
    private func scheduleReads() {
      guard active, phase == .browsing else { return }
      while readers.count + (previewWorker == nil ? 0 : 1) < 2,
        let index = waiting.firstIndex(where: { readers[$0.id] == nil })
      {
        let source = waiting.remove(at: index)
        let id = source.id
        let generation = generations[id]
        readers[id] = Task {
          defer { readers[id] = nil; scheduleReads() }
          do {
            let (page, canImport) = try await withClient(source) { client, hello in
              (try await self.readPage(client, source: source), hello.guardedSessionImportVersion == 1)
            }
            guard active, generations[id] == generation else { return }
            let latest = ImportRow.rows(
              page.items, source: source, label: label(source), now: workspace?.now() ?? Date())
            guarded[id] = canImport
            scans[id] = .complete(count: latest.count, limited: page.limited, skipped: page.skipped)
            catalog = ImportCatalog(catalog.all + latest)
            reconcileOwners()
            project()
          } catch {
            guard active, generations[id] == generation else { return }
            scans[id] = .failed
            project()
          }
        }
      }
      if settled, previewWorker == nil, readers.count < 2, let selected, readers[selected.source.id] == nil {
        startPreview(selected)
      }
    }

    func sourceChanged() {
      guard active, let workspace else { return }
      if phase == .choosing {
        labels = ImportCatalog.labels(workspace.connections)
        return
      }
      if let intent {
        guard let source = workspace.connection(id: intent.params.connectionId), intent.accepts(source) else {
          action?.cancel()
          action = nil
          end(
            "The connection changed. Check its current account and reopen Import Session to verify ownership."
          )
          return
        }
      }
      // Results stay visible during submission and owner navigation. Invalidate
      // unrelated profiles immediately even if the pending action later fails.
      guard phase == .browsing || phase == .submitting || phase == .opening else { return }
      for source in sources where !source.matchesImportSource(workspace.connection(id: source.id)) {
        guard scans[source.id] != .failed else { continue }
        removeSource(source.id)
        message = "The connection changed. Reopen Import Session to choose it again."
      }
      guard phase == .browsing else { return }
      if let review, review.environment != environment {
        back()
        message = "The environment changed. Review its folders again."
      }
      reconcileOwners()
    }

    func hasOwner(_ key: ImportKey) -> Bool {
      workspace?.threads.contains { $0.connectionId == key.connectionID && $0.nativeThreadId == key.nativeID }
        == true
    }

    /// A workspace event can arrive between discovery and selection. Keep the
    /// binding once observed, so deletion can never turn it back into a candidate.
    private func reconcileOwners() {
      guard let workspace, !catalog.all.isEmpty else { return }
      let owners = Dictionary(
        workspace.threads.map { (ImportKey(connectionID: $0.connectionId, nativeID: $0.nativeThreadId), $0) },
        uniquingKeysWith: { first, _ in first })
      var changed = false
      var selectedChanged = false
      let latest = catalog.all.map { row in
        var next = row
        if let owner = row.owner, workspace.deletedThreadIds.contains(owner) {
          next.state = .deletedOwner
          next.owner = nil
        } else if let owner = owners[row.id], row.state != .deletedOwner && row.state != .ambiguous {
          next.state = owner.archived ? .archivedOwner : .owned
          next.owner = owner.id
        }
        if next.state != row.state || next.owner != row.owner {
          changed = true
          if row.id == selection { selectedChanged = true }
        }
        return next
      }
      guard changed else { return }
      if selectedChanged {
        stopPreview()
        review = nil
        consequencesSeen = false
        busy = false
      }
      catalog = ImportCatalog(latest)
      project()
    }

    func filter(_ kind: ConnectionKind?) {
      guard phase == .browsing else { return }
      interacted = true
      restoring = nil
      let priorSelection = selection
      provider = kind
      project()
      if selection == priorSelection, review == nil, previews, preview == .unavailable {
        requestPreview()
      }
    }

    func search(_ text: String) {
      // Submission can replay the current field value. Never move an arrow
      // selection or erase a resolved resume command on that write-back.
      guard text != query else { return }
      applySearch(text)
    }

    func clearSearch() { applySearch("") }

    private func applySearch(_ text: String) {
      guard phase == .browsing else { return }
      interacted = true
      restoring = nil
      if !searching && !text.isEmpty { anchor = (selection, folder, listOffset) }
      let capped = text.utf8.count <= 512 ? text : String(decoding: text.utf8.prefix(513), as: UTF8.self)
      resolvedQuery = ImportCatalog.resume(capped) == nil ? nil : capped
      query = resolvedQuery == nil ? capped : ""
      if !searching, let anchor {
        folder = anchor.1
        self.anchor = nil
        project(prefer: anchor.0)
        restoreOffset = selection == anchor.0 ? anchor.2 : nil
      } else {
        project(prefer: nil, keep: false)
      }
    }

    func switchProjects(_ value: Bool) {
      guard phase == .browsing else { return }
      interacted = true
      if value { folder = selected?.folder ?? folder }
      projects = value
      project()
    }

    func chooseFolder(_ value: ImportFolder) {
      guard phase == .browsing else { return }
      interacted = true
      restoring = nil
      folder = value
      project(keep: false)
    }

    private func project(prefer: ImportKey? = nil, keep: Bool = true) {
      let hits = catalog.matches(resolvedQuery ?? query).filter {
        provider == nil || $0.source.kind == provider
      }
      let grouped = Dictionary(grouping: hits, by: \.folder)
      folderCounts = grouped.mapValues(\.count)
      let dates = grouped.mapValues { $0.compactMap(\.updated).max() ?? Date.distantPast }
      folders = grouped.keys.sorted { l, r in
        if dates[l] != dates[r] { return (dates[l] ?? .distantPast) > (dates[r] ?? .distantPast) }
        return (l.path ?? "").utf8.lexicographicallyPrecedes((r.path ?? "").utf8)
      }
      if let folder, !folders.contains(folder) { folders.insert(folder, at: 0) }
      if projects && folder == nil { folder = folders.first }
      if projects {
        rows = hits.filter { $0.folder == folder }
        if searching { rows += hits.filter { $0.folder != folder } }
      } else {
        rows = hits
      }
      // An explicit refresh temporarily removes its rows. Do not move to a
      // different source or start a preview there while restoring the selection.
      if let restoring, scans[restoring.connectionID] == .loading { return }
      let desired = prefer ?? restoring ?? (interacted && keep ? selection : nil)
      if let desired, rows.contains(where: { $0.id == desired }) {
        restoring = nil
        change(desired)
      } else {
        restoring = nil
        change(rows.first?.id)
      }
    }

    func select(_ key: ImportKey) {
      guard phase == .browsing, rows.contains(where: { $0.id == key }) else { return }
      reconcileOwners()
      if key != selection { message = nil }
      interacted = true
      restoring = nil
      change(key)
    }
    private func change(_ key: ImportKey?) {
      guard key != selection else { return }
      selection = key
      review = nil
      consequencesSeen = false
      busy = false
      requestPreview()
    }

    func setPreviews(_ value: Bool) {
      guard phase == .choosing || phase == .browsing else { return }
      previews = value
      if !value || review == nil { requestPreview() }
      if value && review != nil { preview = .unavailable }
    }

    private func parameters(_ row: ImportRow) -> ThreadPreview.Params? {
      guard row.state == .candidate, let directory = row.folder.path, let scope = row.source.nativeScope
      else { return nil }
      return .init(
        connectionId: row.source.id, nativeSessionId: row.id.nativeID, workingDirectory: directory,
        expectedAccountId: accountID, expectedProfileRevision: row.source.profileRevision,
        expectedNativeScope: scope)
    }

    private func stopPreview(clear: Bool = true) {
      previewGeneration += 1
      debounce?.cancel()
      debounce = nil
      previewWorker?.cancel()
      settled = false
      if clear { preview = nil }
    }

    private func requestPreview() {
      stopPreview()
      guard previews, review == nil, let selected, parameters(selected) != nil, let clock = workspace?.clock
      else { return }
      let version = previewGeneration
      debounce = Task {
        do { try await clock.sleep(for: .milliseconds(250)) } catch { return }
        guard version == previewGeneration else { return }
        settled = true
        scheduleReads()
      }
    }

    private func startPreview(_ row: ImportRow) {
      settled = false
      guard let params = parameters(row) else { return }
      let version = previewGeneration
      previewWorker = Task {
        defer { previewWorker = nil; scheduleReads() }
        @MainActor func current() -> Bool {
          active && version == previewGeneration && selection == row.id && review == nil && previews
        }
        do {
          let result: ThreadPreview.Result = try await withClient(row.source, preview: true) {
            client, hello in
            guard hello.sessionPreviewVersion == 1 else { return .unavailable }
            var options = RequestOptions(timeout: SessionPreviewBudget.clientTimeout(for: row.source.kind))
            options.clock = self.limitClock
            let excerpt = try await self.retryCapacity(
              for: SessionPreviewBudget.clientTimeout(for: row.source.kind)
            ) {
              try await client.request(ThreadPreview.self, params, options: options)
            }
            try await self.verifyAccount(client)
            return excerpt
          }
          if current() { preview = result }
        } catch {
          guard current() else { return }
          let code = (error as? WorkspaceError)?.code
          if [
            .identityChanged, .signedOut, .authRequired, .protocolInvalid, .nativeSessionMissing, .notFound,
          ].contains(code) {
            removeSource(row.source.id)
            message = "The session changed or is in use. Close it and retry this source."
          } else {
            preview = .unavailable
          }
        }
      }
    }

    var name: String {
      guard let selected else { return "" }
      let edited = edits[selected.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return edited.isEmpty ? selected.title : edited
    }
    func edit(_ value: String) {
      guard phase == .browsing, let review else { return }
      edits[review.row.id] = String(value.filter { !$0.isNewline }.prefix(120))
    }
    func beginReview() {
      guard active, phase == .browsing, review == nil else { return }
      reconcileOwners()
      guard let row = selected, !hasOwner(row.id),
        guarded[row.source.id] == true, let params = parameters(row),
        let generation = generations[row.source.id],
        row.source.matchesImportSource(workspace?.connection(id: row.source.id))
      else { return }
      interacted = true
      stopPreview(clear: false)
      viewport = nil
      review = Review(row: row, generation: generation, environment: environment, params: params)
      consequencesSeen = false
      message = nil
    }

    func back() {
      guard phase == .browsing else { return }
      review = nil
      consequencesSeen = false
      busy = false
      message = nil
      requestPreview()
    }

    func discardRows() {
      waiting.removeAll()
      readers.values.forEach { $0.cancel() }
      generations.removeAll()
      stopPreview()
      catalog = ImportCatalog([])
      rows = []
      folderCounts = [:]
      folders = []
      sources = []
      chosen = []
      labels = [:]
      viewport = nil
      selection = nil
      folder = nil
      anchor = nil
      restoreOffset = nil
      listOffset = 0
      restoring = nil
      query = ""
      resolvedQuery = nil
      edits = [:]
      scans = [:]
      guarded = [:]
      review = nil
      message = nil
      busy = false
      consequencesSeen = false
    }

    func disconnect() {
      action?.cancel()
      action = nil
      discardRows()
      if intent != nil { phase = .unknown } else if ownerID != nil { phase = .committed } else { close() }
    }

    func close() {
      action?.cancel()
      action = nil
      discardRows()
      intent = nil
      outcomeKey = nil
      ownerID = nil
      if workspace?.importBrowser === self { workspace?.importBrowser = nil }
    }
  }
#endif
