## 2026-12-27: The step and the failure's cause are recorded

The gate for D-392, the third stage of the Mac thread's redesign. **Fixture-tested. No real provider's plan or failure has been recorded yet, and no screen shows either fact.**

| Check | Result |
|---|---|
| `PlanStepTests`, `PlanStepRecordingTests`, `ClaudeRecordingTests`, `CodexEventsTests`, `ToolEvidenceTests` | 40 tests pass (`ClaudeRecordingTests` first failed on a result frame that did not name its send; the fixture was corrected) |
| Every test of `CoordinatorTests`, `ClaudeAdapterTests`, `CodexAdapterTests`, `WorkspaceProtocolTests` and `WorkspaceStorageTests`, six at a time | 1,639 tests. One failed on an exact payload that D-391's `sentWith` had changed, corrected there. Two failed on clocks under that load (`aVersionThatDoesNotAnswerIsNotIncompatible`, `logoutStopsAServerStartInFlight`) and pass alone |

- `PlanStepRecordingTests` reads the step back after each of a runtime's later writes, before, between and after steps, for a sub-agent, and for a call moved to the step its message began, whose clients are told.
- It reads the cause through the fake Codex and the fake Claude Code as well as through injected events, and checks that a stopped turn has none and that the error's own words are not in the message.
- The names of the causes come from Codex 0.178.0's generated schema (`CodexErrorInfo`) and the Agent SDK's reference (`SDKAssistantMessageError`, `SDKRateLimitEvent`).
