## 2026-12-27: Approvals and questions in the card, behind the switch

The gate for D-394, the fifth stage of the Mac thread's redesign. **Fixture-tested and looked at in pictures. Not yet used by hand with a real runtime.**

| Check | Result |
|---|---|
| `CardRequestTests`: commands, plans, files of three shapes, tools, prompts, questions, the field's part, drafts | pass |
| `WorkCardTests`: where a request opens, several at once, a question aside, with and without a plan | pass |
| `CardRequestViewTests`: pressed and typed in a hosted thread, a refusal, a request that had gone, a 60-line command in the least window | pass |
| 13 states in light and dark at 480 and 720 pt (`ThreadCardViewTests/capturesOfRequests`) | drawn; 12 of them looked at |
| Every test of `WorkspaceUITests` and `ClaudeAdapterTests` | 2,333 tests in 194 suites pass (the CI-only environment switches off) |
| After review (2026-12-28): each fault below has a test that fails without its fix | pass |

**After review.** Two faults from the pull request's reviewer and twelve from a review of this and the later stages, each traced twice in the code. The worst: a question longer than two lines was cut in its row, with no way to read the rest. The others: typed text left out by Send answers; an answer begun before leaving for a new thread; one of several questions ended by a message; an approval arriving while one is typed; text moved to the field by a command; a typed answer that did not wait; an answer kept as a draft after leaving; five approvals that did not say all they do; a question under a long plan's edge; and a card that stopped following the work after Show in Transcript.

Codex's `writeStdin` approval and Claude's request to leave its sandbox were read from the runtimes' schema and text. Neither was seen live.
