import Foundation
import Testing

@testable import WorkspaceProtocol

private func parse(_ json: String) throws -> ParsedCommand { try parseCommand(Data(json.utf8)) }

@Suite struct ConversationCommandTests {
  @Test func turnSendIsAMutationAndThreadReadIsNot() throws {
    do {
      _ = try parse(
        #"{"protocolVersion":1,"kind":"command","requestId":"r","method":"turn.send","params":{"threadId":"t","text":"hi"}}"#
      )
      Issue.record("turn.send without operationId must be rejected")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
    }
    let read = try parse(
      #"{"protocolVersion":1,"kind":"command","requestId":"r","method":"thread.read","params":{"threadId":"t"}}"#
    )
    #expect(try read.params(for: ThreadRead.self).threadId == "t")
    let send = try parse(
      #"{"protocolVersion":1,"kind":"command","requestId":"r","operationId":"op","method":"turn.send","params":{"threadId":"t","text":"hi"}}"#
    )
    #expect(try send.params(for: TurnSend.self) == TurnSend.Params(threadId: "t", text: "hi"))
  }

  @Test func turnSendParamsWithoutAllowRestartStillDecode() throws {
    let old = try JSONCoding.decoder.decode(
      TurnSend.Params.self, from: Data(#"{"threadId":"t","text":"hi"}"#.utf8))
    #expect(old == TurnSend.Params(threadId: "t", text: "hi"))
    let encoded = try JSONValue(encoding: TurnSend.Params(threadId: "t", text: "hi"))
    #expect(encoded["allowRestart"] == nil)
    #expect(
      try JSONValue(encoding: TurnSend.Params(threadId: "t", text: "hi", allowRestart: true))["allowRestart"]
        == true)
  }

  @Test func aPeekIsOnTheWireOnlyWhenItIsTrue() throws {
    let plain = try JSONValue(encoding: ThreadRead.Params(threadId: "t"))
    #expect(plain == ["threadId": "t"])
    let peek = try JSONValue(encoding: ThreadRead.Params(threadId: "t", peek: true))
    #expect(peek == ["threadId": "t", "peek": true])
    #expect(try plain.decode(ThreadRead.Params.self).peek == false)
    #expect(try peek.decode(ThreadRead.Params.self) == ThreadRead.Params(threadId: "t", peek: true))
  }

  @Test func aReadCarriesItsPlaceOnlyWhenItHasOne() throws {
    let thread = ConversationThread(id: "th", connectionId: "c", nativeThreadId: "n")
    var read = ThreadRead.Result(thread: thread, turns: [], items: [], requests: [])
    #expect(try JSONValue(encoding: read)["position"] == nil)
    #expect(try JSONValue(encoding: read).decode(ThreadRead.Result.self).position == nil)
    read.position = EventPosition(epoch: "e", sequence: 7)
    #expect(try JSONValue(encoding: read)["position"] == ["epoch": "e", "sequence": 7])
    #expect(try JSONValue(encoding: read).decode(ThreadRead.Result.self) == read)
  }

  @Test func backgroundTaskStopIsAMutationNamedAsTheSheetSays() {
    #expect(WorkspaceProtocol.Method.backgroundTaskStop.rawValue == "backgroundTask.stop")
    #expect(WorkspaceProtocol.Method.backgroundTaskStop.isMutation)
    #expect(BackgroundTaskStop.method == .backgroundTaskStop)
  }

  @Test func backgroundTaskStopParamsDecodeEitherForm() throws {
    let one = try ({ () -> JSONValue in ["taskId": "x"] })().decode(BackgroundTaskStop.Params.self)
    #expect(one == BackgroundTaskStop.Params(taskId: "x"))
    let all = try ({ () -> JSONValue in ["threadId": "t", "all": true] })().decode(
      BackgroundTaskStop.Params.self)
    #expect(all == BackgroundTaskStop.Params(threadId: "t", all: true))
  }

  @Test func projectSourceReadsNeedNoOperationButRestorePinsAnExactSnapshot() throws {
    let id = UUID()
    let digest = String(repeating: "a", count: 64)
    let browse = try parse(
      #"{"protocolVersion":1,"kind":"command","requestId":"r","method":"projectSync.backups","params":{}}"#)
    #expect(browse.method == ProjectSyncBackups.method)
    #expect(try browse.params(for: ProjectSyncBackups.self) == .init())
    let history = try parse(
      #"{"protocolVersion":1,"kind":"command","requestId":"r","method":"projectSync.history","params":{"id":"\#(id.uuidString)","before":9}}"#
    )
    #expect(history.method == ProjectSyncHistory.method)
    #expect(try history.params(for: ProjectSyncHistory.self) == .init(id: id, before: 9))
    let copy =
      #"{"protocolVersion":1,"kind":"command","requestId":"r","method":"projectSync.restore","params":{"id":"\#(id.uuidString)","generation":7,"treeSha256":"\#(digest)","destination":"/work/copy"}}"#
    #expect(throws: WorkspaceError.self) { try parse(copy) }
    let restore = try parse(
      copy.replacingOccurrences(of: #""kind":"command""#, with: #""kind":"command","operationId":"op""#))
    #expect(restore.method == ProjectSyncRestore.method)
    #expect(
      try restore.params(for: ProjectSyncRestore.self)
        == .init(
          id: id, generation: 7, treeSha256: digest, destination: "/work/copy"))
  }

  @Test func everyNewMethodDeclaresItsMutationFlag() {
    let mutations: Set<WorkspaceProtocol.Method> = [
      .connectionAdd, .connectionInspect, .connectionLogin, .threadCreate, .threadImport, .threadUpdate,
      .threadReconcile,
      .turnSend,
      .turnInterrupt, .turnAbandon, .requestRespond, .draftSave, .credentialAdd, .serverAdd, .serverStart,
      .serverRestart,
      .serverStop, .serverInspect, .serverRemove, .workspaceStopLocalWork, .workspaceReconcile,
      .databaseBackup,
      .databaseRestore, .databaseImportSQLite, .hubJoin, .hubLeave, .environmentCreate, .environmentUpdate,
      .environmentRename, .environmentDelete, .threadMarkRead, .threadStart, .settingsUpdate,
      .connectionUpdate, .connectionRemove,
      .accountPasskeyFinish, .accountAppleFinish, .accountCompleteProfile, .accountLogout,
      .accountAddPasskeyFinish, .accountRemoveIdentity, .accountRevokeDevice, .accountDelete,
      .accountDismissNotice,
      .accountAppleLinkFinish, .credentialRemove, .threadDelete, .viewSettingsSet, .backgroundTaskStop,
      .deploymentConnect, .deploymentDisconnect,
      .deploymentPack, .deploymentConfigure, .deploymentPrepare, .deploymentSubmit, .deploymentReconcile,
      .deploymentCleanup, .projectSyncStart, .projectSyncStop, .projectSyncRestore, .projectSyncHandoff,
      .projectSyncDisablePreviews, .projectLibraryCreate,
    ]
    for method in WorkspaceProtocol.Method.allCases {
      #expect(method.isMutation == mutations.contains(method), "\(method)")
    }
  }

  /// The account commands' secrets (a WebAuthn response, an Apple handoff) never print, and a log-out
  /// without `stopWork` refuses to stop work.
  @Test func accountParamsRedactTheirSecretsAndDefaultToNotStoppingWork() throws {
    let finish = AccountPasskeyFinish.Params(ceremonyId: "c", assertion: ["signature": "sig-secret-1"])
    #expect(!"\(finish)".contains("sig-secret-1"))
    #expect(!String(reflecting: finish).contains("sig-secret-1"))
    let apple = AccountAppleFinish.Params(handoff: "handoff-secret-2")
    #expect(!"\(apple)".contains("handoff-secret-2"))
    let added = AccountAddPasskeyFinish.Params(ceremonyId: "c", attestation: ["object": "att-secret-3"])
    #expect(!"\(added)".contains("att-secret-3"))
    let logout = try parse(
      #"{"protocolVersion":1,"kind":"command","requestId":"r","operationId":"op","method":"account.logout","params":{}}"#
    )
    #expect(try logout.params(for: AccountLogout.self).stopWork == false)
    #expect(AccountStatus.method == .accountStatus)
  }

  @Test func environmentWireNamesAreTheNewOnes() throws {
    #expect(EnvironmentRename.method.rawValue == "environment.rename")
    #expect(EnvironmentList.method.rawValue == "environment.list")
    let thread = ConversationThread(
      id: "t1", connectionId: "c", nativeThreadId: "n1", createdAt: "2026-11-10T00:00:00Z",
      environmentId: "e1")
    let json = String(decoding: try JSONEncoder().encode(thread), as: UTF8.self)
    #expect(json.contains(#""environmentId":"e1""#) && !json.contains("projectId"))
  }

  @Test func environmentAndReadCommandsDecodeTheirParams() throws {
    func command(_ method: String, _ params: String) throws -> ParsedCommand {
      try parse(
        #"{"protocolVersion":1,"kind":"command","requestId":"r","operationId":"op","method":"\#(method)","params":\#(params)}"#
      )
    }
    let update = try command(
      "environment.update", #"{"environmentId":"p","name":"","addFolders":["/a"],"removeFolders":["/b"]}"#)
    #expect(
      try update.params(for: EnvironmentUpdate.self)
        == EnvironmentUpdate.Params(environmentId: "p", name: "", addFolders: ["/a"], removeFolders: ["/b"]))
    let bare = try command("environment.update", #"{"environmentId":"p"}"#)
    #expect(try bare.params(for: EnvironmentUpdate.self) == EnvironmentUpdate.Params(environmentId: "p"))
    #expect(
      try command("environment.create", #"{"name":"Site","folders":["/a"]}"#).params(
        for: EnvironmentCreate.self)
        == EnvironmentCreate.Params(name: "Site", folders: ["/a"]))
    #expect(
      try command("environment.rename", #"{"environmentId":"p","name":""}"#).params(
        for: EnvironmentRename.self)
        == EnvironmentRename.Params(environmentId: "p", name: ""))
    #expect(
      try command("environment.delete", #"{"environmentId":"p"}"#).params(for: EnvironmentDelete.self)
        == EnvironmentDelete.Params(environmentId: "p"))
    #expect(
      try command("thread.markRead", #"{"threadId":"t","turnId":"u"}"#).params(for: ThreadMarkRead.self)
        == ThreadMarkRead.Params(threadId: "t", turnId: "u"))
    #expect(
      try command("thread.markRead", #"{"threadId":"t"}"#).params(for: ThreadMarkRead.self)
        == ThreadMarkRead.Params(threadId: "t", turnId: nil))
    #expect(AdapterEvent.environmentChanged(environmentId: "p").payload["environmentId"]?.stringValue == "p")
    #expect(EventKind.environmentChanged.rawValue == "environment.changed")
  }

  @Test func requestRespondDecodesDecisionsAndAnswers() throws {
    let decision = try parse(
      #"{"protocolVersion":1,"kind":"command","requestId":"r","operationId":"op","method":"request.respond","params":{"requestId":"q","decision":"allow_once"}}"#
    )
    #expect(try decision.params(for: RequestRespond.self).decision == .allowOnce)
    let answers = try parse(
      #"{"protocolVersion":1,"kind":"command","requestId":"r","operationId":"op","method":"request.respond","params":{"requestId":"q","answers":{"color":["red"]}}}"#
    )
    #expect(try answers.params(for: RequestRespond.self).answers == ["color": ["red"]])
    let bad = try parse(
      #"{"protocolVersion":1,"kind":"command","requestId":"r","operationId":"op","method":"request.respond","params":{"requestId":"q","decision":"maybe"}}"#
    )
    #expect(throws: WorkspaceError.self) { try bad.params(for: RequestRespond.self) }
  }

  @Test func b4ConnectionParamsAndOptionalWorkingDirectoryRoundTrip() throws {
    let add = try parse(
      #"{"protocolVersion":1,"kind":"command","requestId":"r","operationId":"op","method":"connection.add","params":{"kind":"b4","url":"http://127.0.0.1:8000","route":"/chat#agent","authReference":"secret:abc"}}"#
    )
    let params = try add.params(for: ConnectionAdd.self)
    #expect(params.kind == .b4)
    #expect(params.url == "http://127.0.0.1:8000")
    #expect(params.route == "/chat#agent")
    #expect(params.authReference == "secret:abc")
    #expect(params.executablePath == nil)
    let create = try parse(
      #"{"protocolVersion":1,"kind":"command","requestId":"r","operationId":"op","method":"thread.create","params":{"connectionId":"c"}}"#
    )
    #expect(try create.params(for: ThreadCreate.self) == ThreadCreate.Params(connectionId: "c"))
    do {
      _ = try parse(
        #"{"protocolVersion":1,"kind":"command","requestId":"r","method":"credential.add","params":{"label":"x","value":"y"}}"#
      )
      Issue.record("credential.add without operationId must be rejected")
    } catch let error as WorkspaceError {
      #expect(error.code == .protocolInvalid)
    }
  }
}

@Suite struct ThreadBriefCommandTests {
  @Test func threadBriefIsAReadAndItsTypesRoundTrip() throws {
    let command = try parseCommand(
      Data(
        #"{"protocolVersion":1,"kind":"command","requestId":"r","method":"thread.brief","params":{"threadId":"t"}}"#
          .utf8))
    #expect(try command.params(for: ThreadBrief.self) == ThreadBrief.Params(threadId: "t"))
    #expect(!Method.threadBrief.isMutation)
    let params = ThreadBrief.Params(threadId: "t")
    #expect(
      try JSONCoding.decoder.decode(ThreadBrief.Params.self, from: JSONCoding.encoder.encode(params))
        == params)
    let result = ThreadBrief.Result(
      threadId: "t",
      requests: [
        RuntimeRequest(
          id: "r1", nativeRequestId: "n1", threadId: "t", adapterGeneration: 1, kind: .toolPermission,
          payload: ["request": ["toolName": "WebFetch"]], createdAt: "2026-12-21T09:00:00.000Z",
          updatedAt: "2026-12-21T09:00:00.000Z")
      ])
    #expect(
      try JSONCoding.decoder.decode(ThreadBrief.Result.self, from: JSONCoding.encoder.encode(result))
        == result)
  }

  private func fixture(_ name: String) throws -> ThreadBrief.Result {
    let url = URL(fileURLWithPath: "\(#filePath)")
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/sidebar/\(name)")
    return try JSONCoding.decoder.decode(ThreadBrief.Result.self, from: Data(contentsOf: url))
  }

  @Test func detailsAreAskedForAndAbsentOtherwise() throws {
    let plain = try JSONValue(encoding: ThreadBrief.Params(threadId: "t"))
    #expect(plain == ["threadId": "t"])
    let detailed = try JSONValue(encoding: ThreadBrief.Params(threadId: "t", details: true))
    #expect(detailed == ["threadId": "t", "details": true])
    #expect(try detailed.decode(ThreadBrief.Params.self).details == true)
  }

  @Test func theSharedDetailedBriefFixtureDecodes() throws {
    let brief = try fixture("brief-details.json")
    #expect(brief.requests.isEmpty)
    #expect(brief.turn?.id == "turn-2")
    #expect(brief.turn?.status == .running)
    let steps = try #require(brief.steps)
    #expect(steps.map(\.type) == ["commandExecution", "subAgent", "commandExecution"])
    #expect(steps.map(\.sequence) == steps.map(\.sequence).sorted())
    #expect(steps.allSatisfy { $0.turnId == brief.turn?.id && $0.threadId == brief.threadId })
    #expect(steps[1].payload["agent"]?.boolValue == true)
    #expect(steps[2].payload["parentNativeItemId"]?.stringValue == steps[1].nativeItemId)
    #expect(brief.excerpt == "The tests pass. I will check the build next.")
    #expect(
      try JSONCoding.decoder.decode(ThreadBrief.Result.self, from: JSONCoding.encoder.encode(brief)) == brief)
  }

  @Test func theSharedBriefFixtureDecodesInOrder() throws {
    let brief = try fixture("brief.json")
    #expect(brief.turn == nil)
    #expect(brief.steps == nil)
    #expect(brief.excerpt == nil)
    #expect(brief.requests.count == 7)
    #expect(
      brief.requests.map(\.kind) == [
        .commandApproval, .commandApproval, .fileChangeApproval, .fileChangeApproval, .toolPermission,
        .userQuestion, .userQuestion,
      ])
    #expect(brief.requests.allSatisfy { $0.state == .pending && $0.threadId == brief.threadId })
    #expect(brief.requests.map(\.createdAt) == brief.requests.map(\.createdAt).sorted())
    #expect(brief.requests[1].payload["request"]?["command"]?.stringValue?.count == 120)
    #expect(brief.requests[6].payload["request"]?["async"]?.boolValue == true)
  }
}
