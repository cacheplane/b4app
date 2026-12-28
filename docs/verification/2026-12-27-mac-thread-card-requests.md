## 2026-12-27: Approvals and questions in the card, behind the switch

The gate for D-394, the fifth stage of the Mac thread's redesign. **Fixture-tested and looked at in pictures. Not yet used by hand with a real runtime.**

| Check | Result |
|---|---|
| `CardRequestTests`: commands, plans, files of three shapes, tools, prompts, questions, the field's part, drafts | pass |
| `WorkCardTests`: where a request opens, several at once, a question aside, with and without a plan | pass |
| `CardRequestViewTests`: pressed and typed in a hosted thread, a refusal, a request that had gone, a 60-line command in the least window | pass |
| 13 states in light and dark at 480 and 720 pt (`ThreadCardViewTests/capturesOfRequests`) | drawn; 12 of them looked at |
| Every test of `WorkspaceUITests` and `ClaudeAdapterTests` | 2,333 tests in 194 suites pass (the CI-only environment switches off) |
