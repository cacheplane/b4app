import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// What the Mac's sidebar toggle says of the threads that wait behind a hidden sidebar.
@MainActor @Suite struct WaitingThreadsTests {
  private func waiting(
    _ threads: [ConversationThread], open: String? = nil, dismissed: Set<String> = [],
    kinds: [String: RuntimeRequestKind] = [:]
  ) -> WaitingThreads? {
    WaitingThreads.of(threads, open: open, dismissed: dismissed, heldCard: nil) { kinds[$0.id] }
  }

  private let threads = ListFixture.threads + [ListFixture.approving]

  @Test func theMostPressingThreadIsNamed() {
    #expect(
      waiting(threads, kinds: ["approving": .commandApproval])
        == WaitingThreads(
          count: 3, state: .approve, words: "Approve the deploy wants to run a command, and 2 more"))
    #expect(
      waiting(threads, open: "approving")
        == WaitingThreads(
          count: 2, state: .reply, words: "Approve the migration run needs your reply, and 1 more"))
    #expect(
      waiting(threads, open: "asks", dismissed: ["approving"])
        == WaitingThreads(count: 1, state: .failed, words: "Flaky test triage failed"))
  }

  @Test func onlyThreadsWithACardCount() throws {
    #expect(waiting(threads, open: "asks", dismissed: ["approving", "failed"]) == nil)
    var archived = ListFixture.approving
    archived.archived = true
    #expect(waiting([archived]) == nil)
    var read = try #require(threads.first { $0.id == "failed" })
    read.readTurnId = "t4"
    #expect(waiting([read]) == nil)
    #expect(waiting([]) == nil)
  }

  @Test func eachKindOfRequestHasItsWords() {
    #expect(WaitingThreads.wants(.approve, kind: .commandApproval) == "wants to run a command")
    #expect(WaitingThreads.wants(.approve, kind: .fileChangeApproval) == "wants to change files")
    #expect(WaitingThreads.wants(.approve, kind: .toolPermission) == "wants to use a tool")
    #expect(WaitingThreads.wants(.reply, kind: .userQuestion) == "has a question for you")
    #expect(WaitingThreads.wants(.approve, kind: nil) == "needs your approval")
    #expect(WaitingThreads.wants(.reply, kind: .unknown) == "needs your reply")
    // A request left over from a turn that failed is not what the thread waits for.
    #expect(WaitingThreads.wants(.failed, kind: .commandApproval) == "failed")
  }

  /// The list's own filter: what the click shows is what was counted.
  @Test func theChosenConnectionNarrowsTheCount() async throws {
    let model = try await ListFixture.model()
    #expect(model.waitingThreads?.count == 2)
    model.connectionFilter = "c2"
    #expect(model.waitingThreads == nil)
    await model.disconnect()
  }
}
