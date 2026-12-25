import Foundation
import Testing
import WorkspaceClient
import WorkspaceProtocol

@testable import WorkspaceUI

/// The words a composer's choices share. Environments and connections are `Phone`'s: Atlas has two folders,
/// Borealis one.
@Suite @MainActor struct ComposerSummaryTests {
  private static func draft(
    in environmentId: String? = "p2", model chosen: String? = nil
  ) async throws -> (NewThreadDraft, WorkspaceModel) {
    let model = try await Phone.macModel(ScriptedTransport())
    let draft = NewThreadDraft(model: model, environmentId: environmentId)
    draft.selectRuntime(connectionId: "claude-1", model: chosen)
    return (draft, model)
  }

  private static func thread(_ connectionId: String, environmentId: String?) -> ConversationThread {
    var thread = PhoneFixture.thread("t1", owner: nil)
    thread.connectionId = connectionId
    thread.environmentId = environmentId
    return thread
  }

  @Test func anEnvironmentWithSeveralFoldersNamesTheFolder() async throws {
    let (draft, model) = try await Self.draft(in: "p1")
    #expect(draft.folder != nil)
    #expect(ComposerSummary.placeText(draft) == "Atlas · atlas")
    await model.disconnect()
  }

  @Test func aChosenFolderIsNamedByItsLastComponent() async throws {
    let (draft, model) = try await Self.draft()
    draft.chooseFolder("/Users/x/scratch")
    #expect(ComposerSummary.placeText(draft) == "scratch")
    await model.disconnect()
  }

  @Test func noFolderIsSaid() async throws {
    let (draft, model) = try await Self.draft()
    draft.selectNoFolder()
    #expect(ComposerSummary.placeText(draft) == "No folder")
    await model.disconnect()
  }

  @Test func anEnvironmentWithOneFolderIsNamedAlone() async throws {
    let (draft, model) = try await Self.draft()
    #expect(ComposerSummary.placeText(draft) == "Borealis")
    await model.disconnect()
  }

  @Test func aRemoteAgentsThreadHasNoFolder() async throws {
    let thread = Self.thread("b4-remote", environmentId: nil)
    let model = try await Phone.macModel(ScriptedTransport(), threads: [thread])
    #expect(ComposerSummary.placeText(thread, in: model) == "No folder")
    await model.disconnect()
  }

  @Test func aThreadWithNoEnvironmentHasNoFolder() async throws {
    let thread = Self.thread("claude-1", environmentId: nil)
    let model = try await Phone.macModel(ScriptedTransport(), threads: [thread])
    #expect(ComposerSummary.placeText(thread, in: model) == "No folder")
    await model.disconnect()
  }

  @Test func anEnvironmentThatIsNotLoadedIsNamedByTheThreadsFolder() async throws {
    var thread = Self.thread("claude-1", environmentId: "gone")
    thread.context = "/x/scratch"
    let model = try await Phone.macModel(ScriptedTransport(), threads: [thread])
    #expect(ComposerSummary.placeText(thread, in: model) == "scratch")
    thread.context = ""
    #expect(ComposerSummary.placeText(thread, in: model) == "No folder")
    await model.disconnect()
  }

  @Test func aB4ThreadInASeveralFolderEnvironmentIsTheEnvironmentAlone() async throws {
    var thread = Self.thread("b4-p1", environmentId: "p1")
    thread.context = "/work/atlas-docs"
    let model = try await Phone.macModel(ScriptedTransport(), threads: [thread])
    #expect(ComposerSummary.placeText(thread, in: model) == "Atlas")
    await model.disconnect()
  }

  @Test func aThreadInASeveralFolderEnvironmentNamesItsFolder() async throws {
    var thread = Self.thread("claude-1", environmentId: "p1")
    thread.context = "/work/atlas-docs"
    let model = try await Phone.macModel(ScriptedTransport(), threads: [thread])
    #expect(ComposerSummary.placeText(thread, in: model) == "Atlas · atlas-docs")
    await model.disconnect()
  }

  @Test func aHistoricalSelectionKeepsTheCurrentDraftsEnvironmentAndFolder() async throws {
    let (draft, model) = try await Self.draft(in: "p1", model: "opus")
    let before = HistoricalActionFixture.draft(draft)
    draft.selectRuntime(connectionId: "b4-p1", model: nil)
    let draftRetained = HistoricalActionFixture.draft(draft) == before
    #expect(draftRetained)
    #expect(draft.connection?.kind == .claude)
    #expect(ComposerSummary.placeText(draft) == "Atlas · atlas")
    await model.disconnect()
  }

  /// The iPad's and the iPhone's runtime: a harness with its model, an agent by its route's name.
  @Test func aRuntimeIsNamedWithItsModel() async throws {
    let model = try await Phone.macModel(ScriptedTransport())
    let claude = try #require(model.connection(id: "claude-1"))
    let agent = try #require(model.connection(id: "b4-p1"))
    #expect(ComposerSummary.runtimeText(claude, model: "opus", in: model) == "Claude Code · Opus")
    #expect(ComposerSummary.runtimeText(claude, model: nil, in: model) == "Claude Code · Default")
    #expect(ComposerSummary.runtimeText(agent, model: "opus", in: model) == model.startLabel(for: agent))
    #expect(ComposerSummary.runtimeText(nil, model: nil, in: model) == "No runtime")
    await model.disconnect()
  }

  @Test func thePickerRowTakesTheSameWords() async throws {
    let (draft, model) = try await Self.draft(in: "p1")
    #expect(
      ComposerPickerRow(model: model, .draft(draft)).placeText(draft) == ComposerSummary.placeText(draft))
    var thread = Self.thread("claude-1", environmentId: "p1")
    thread.context = "/work/atlas-docs"
    #expect(
      ComposerPickerRow(model: model, .thread(thread)).placeText(thread)
        == ComposerSummary.placeText(thread, in: model))
    await model.disconnect()
  }
}
