## 2026-12-10: Codex message phase

- **What.** D-276: an ended Codex turn folds its commentary and keeps its partial answers above its answer, by the message's `phase`.
- **Live.** `B4APP_LIVE_CODEX=1 swift test --filter "CodexLiveTests/handshakeAccountThreadTurnInterruptAndReopen"` on Codex 0.166.0 (the owner's ChatGPT login): passed in 12.5 s; `live reply phase: final_answer`, `live reopen phases: ["final_answer"]`.
- **Fixtures.** `swift test --filter WorkspaceUITests`: 888 tests in 90 suites passed (eleven new in `DenseTranscriptTests`; six failed against a stub `phase(of:)` returning nil before the rule was written, and five guards held under the old rule as intended). `swift test --filter "aCodexMessageKeepsItsPhase"`: failed before the fake sent `phase` (one message, no phase), then passed. `swift test --filter "CodexAdapterTests|CoordinatorTests"`: 469 tests in 61 suites passed.
- **Lint.** `swift format lint --strict --recursive Sources Tests Apps Package.swift` clean.
- **Not checked.** A real `partial_answer` (none seen in the owner's data); the running app on screen; the phone in the hand.
