#if os(macOS)
  import Foundation
  import WorkspaceClient
  import WorkspaceProtocol

  struct ImportIntent {
    let operation = UUID().uuidString.lowercased()
    let params: ThreadImport.Params
    let target: String
    let kind: ConnectionKind
    var key: ImportKey { .init(connectionID: params.connectionId, nativeID: params.nativeSessionId) }

    func accepts(_ source: Connection) -> Bool {
      source.id == params.connectionId && source.importRemedy == nil && source.target == target
        && source.kind == kind && source.profileRevision == params.expectedProfileRevision
        && source.nativeScope == params.expectedNativeScope
    }
  }

  extension ImportBrowser {
    var canConfirm: Bool {
      guard phase == .browsing, active, consequencesSeen, let review,
        review.row == selected, review.environment == environment, !hasOwner(review.row.id),
        review.row.source.matchesImportSource(workspace?.connection(id: review.row.source.id)),
        generations[review.row.source.id] == review.generation
      else { return false }
      return true
    }

    func confirm() {
      guard canConfirm, let review else { return }
      let p = review.params
      let params = ThreadImport.Params(
        connectionId: p.connectionId, nativeSessionId: p.nativeSessionId,
        workingDirectory: p.workingDirectory, title: name, expectedAccountId: p.expectedAccountId,
        expectedProfileRevision: p.expectedProfileRevision, expectedNativeScope: p.expectedNativeScope)
      submit(
        ImportIntent(params: params, target: review.row.source.target, kind: review.row.source.kind),
        replaying: false)
    }

    func replay() {
      guard active, phase == .inconclusive, let intent else { return }
      submit(intent, replaying: true)
    }

    private func submit(_ request: ImportIntent, replaying: Bool) {
      guard let workspace, let source = workspace.connection(id: request.params.connectionId),
        request.accepts(source)
      else {
        end("The connection changed. Reopen Import Session to check ownership.")
        return
      }
      let navigation = workspace.navigationGeneration
      intent = request
      phase = .submitting
      message = nil
      action = Task {
        var sent = false
        do {
          let result = try await withClient(source) { client, hello in
            guard hello.guardedSessionImportVersion == 1 else {
              throw WorkspaceError(.incompatibleVersion, "Update the coordinator.")
            }
            guard
              replaying
                || (self.review?.environment == self.environment && self.review?.row == self.selected
                  && !workspace.threads.contains(where: {
                    $0.connectionId == request.key.connectionID && $0.nativeThreadId == request.key.nativeID
                  }))
            else {
              throw SessionPreviewBudget.changed
            }
            sent = true
            return try await client.request(
              ThreadImport.self, request.params,
              options: .init(operationId: request.operation, timeout: .seconds(120)))
          }
          guard active, !Task.isCancelled, intent?.operation == request.operation else { return }
          // An inconsistent success can still represent a committed import.
          // Keep its operation for Check Status and never navigate on that reply.
          guard !result.thread.id.isEmpty, result.thread.userDeletedAt == nil,
            result.thread.connectionId == request.params.connectionId,
            result.thread.nativeThreadId == request.params.nativeSessionId,
            result.thread.nativeScope == request.params.expectedNativeScope,
            ImportFolder(path: result.thread.context) == ImportFolder(path: request.params.workingDirectory)
          else { unknown(); return }
          intent = nil
          didImport = true
          ownerID = result.thread.id
          outcomeKey = request.key
          phase = .committed
          discardRows()
          if navigation == workspace.navigationGeneration && navigation == initialNavigation {
            await navigate(to: result.thread)
          }
        } catch {
          guard !Task.isCancelled, active, intent?.operation == request.operation else { return }
          let failure = error as? WorkspaceError
          let reason = failure?.details?["reason"]?.stringValue
          if sent
            && (failure == nil
              || [.endpointUnavailable, .submissionUnknown, .internalError].contains(failure?.code)
              || failure?.code == .protocolInvalid && reason == nil && failure?.details == nil)
          {
            unknown(); return
          }
          if replaying && !sent && failure?.code != .identityChanged { unknown(); return }
          intent = nil
          phase = .browsing
          if reason == "previously_deleted" { end(Self.deleted); return }
          if replaying {
            end("Check the connection and reopen Import Session to see its current owner."); return
          }
          if reason == "native_session_busy", review?.environment == environment, !hasOwner(request.key),
            request.accepts(source), source.matchesImportSource(workspace.connection(id: source.id))
          {
            busy = true
            message =
              "Nothing was imported. Finish work and close the session in \(source.providerName), then try again."
          } else if failure?.code == .incompatibleVersion {
            back()
            guarded[source.id] = false
          } else {
            refresh(source)
            switch reason {
            case "incomplete_history", "empty_history", "native_session_archived":
              message =
                "The full history is unavailable. Restore the session in \(source.providerName) and refresh."
            case "already_imported":
              message = "This session already belongs to a thread. Check the refreshed list."
            default: message = "Check the connection, original session and folder, then review again."
            }
          }
        }
      }
    }

    private static let deleted = "The previous thread was deleted. This session can’t be imported again."
    func end(_ text: String) {
      discardRows()
      intent = nil
      ownerID = nil
      phase = .ended
      message = text
    }
    private func unknown() {
      discardRows()
      phase = .unknown
    }

    /// Missing from a page never establishes that the mutation failed. Only an
    /// explicit replay can send the same operation again.
    func checkStatus() {
      guard active, phase == .unknown || phase == .inconclusive, let request = intent else { return }
      guard let source = workspace?.connection(id: request.params.connectionId), request.accepts(source)
      else {
        end("The connection changed. Reopen Import Session to check ownership.")
        return
      }
      phase = .checking
      action = Task {
        do {
          let (state, owner) = try await withClient(source) { client, hello in
            guard hello.guardedSessionImportVersion == 1 else { throw SessionPreviewBudget.changed }
            // A committed local owner is authoritative even when the provider
            // is unavailable or the session has fallen out of its recent list.
            let owner = try await self.findOwner(client, request.key)
            if owner != nil { return (Optional<SessionCandidate.State>.none, owner) }
            let page = try await self.readPage(client, source: source)
            let matching = page.items.filter { $0.nativeSessionId == request.key.nativeID }
            let row = ImportRow.rows(matching, source: source).first
            if let row, row.state == .candidate,
              row.folder != ImportFolder(path: request.params.workingDirectory)
            {
              throw SessionPreviewBudget.changed
            }
            return (row?.state, owner)
          }
          guard active, !Task.isCancelled else { return }
          if state == .deletedOwner {
            end(Self.deleted)
          } else if let owner {
            ownerID = owner.id
            outcomeKey = request.key
            intent = nil
            phase = .committed
          } else if [.owned, .archivedOwner, .ambiguous, .missingFolder, .busy].contains(state) {
            phase = .unknown
            message = "Ownership is unclear. Close the original session and check again."
          } else {
            phase = .inconclusive
          }
        } catch {
          guard active, !Task.isCancelled else { return }
          if (error as? WorkspaceError)?.code == .identityChanged {
            end("The connection changed. Reopen Import Session to check ownership.")
          } else {
            phase = .unknown
            message = "Couldn’t verify ownership. Check the connection and try again."
          }
        }
      }
    }

    private func findOwner(_ client: WorkspaceClient, _ key: ImportKey) async throws -> ConversationThread? {
      let all = try await client.request(
        ThreadList.self, .init(connectionId: key.connectionID, includeArchived: true))
      try await verifyAccount(client)
      return all.threads.first {
        $0.connectionId == key.connectionID && $0.nativeThreadId == key.nativeID && $0.userDeletedAt == nil
      }
    }

    func openOwner() {
      guard active, [.browsing, .committed].contains(phase),
        let key = outcomeKey ?? selected?.id, let id = ownerID ?? selected?.owner,
        let source = workspace?.connection(id: key.connectionID)
      else { return }
      let navigation = workspace?.navigationGeneration
      let previous = phase
      phase = .opening
      action = Task {
        do {
          let owner = try await withClient(source) { client, _ in try await self.findOwner(client, key) }
          guard active, !Task.isCancelled else { return }
          guard let owner, owner.id == id else {
            end("This thread is no longer available. Reopen Import Session to check ownership.")
            return
          }
          guard navigation == workspace?.navigationGeneration else { phase = previous; return }
          ownerID = id
          outcomeKey = key
          await navigate(to: owner)
        } catch {
          guard active, !Task.isCancelled else { return }
          phase = previous
          message = "Couldn’t open this thread. Check the connection and try again."
        }
      }
    }

    private func navigate(to thread: ConversationThread) async {
      guard let workspace, !workspace.deletedThreadIds.contains(thread.id), thread.userDeletedAt == nil else {
        end(Self.deleted); return
      }
      phase = .opening
      if workspace.thread(id: thread.id) == nil { workspace.store(thread) }
      let opened = await workspace.openThread(
        id: thread.id, from: .explicit, whilePresented: { self.active && self.phase == .opening })
      guard active, !Task.isCancelled else { return }
      guard opened, workspace.detail?.thread.id == thread.id else {
        phase = .committed
        message = "Couldn’t load this thread. Try Open Thread again."
        return
      }
      let focus = workspace.detail?.thread.archived == false
      close()
      if focus { workspace.composerFocusRequest += 1 }
    }
  }
#endif
