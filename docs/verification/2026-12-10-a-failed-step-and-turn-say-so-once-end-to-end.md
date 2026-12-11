## 2026-12-10: A failed step and turn say so once, end to end

- Scope: a test only. D-261 drops the "Turn failed." note when the turn's line already reads "N failed". Its tests built the items by hand. `FailedStepNoteTests.aClaudeTurnThatFailsAfterAFailedStepSaysSoOnce` (`Tests/WorkspaceUITests/`) now takes them from a runtime: fake Claude's new `brokenstep` prompt runs a Bash step whose result is an error and then ends the turn with an API error, through a real in-process coordinator and the model's socket. The test checks the projection the transcript draws: the line reads "1 failed", and there is no note, closed or opened.
- Red: with the rule taken out of `DenseTranscript.entries`, the test failed on both note assertions; restored, it passed.
- Gates: `swift format lint --strict` clean; the tests outside `WorkspaceStorageTests` and `CoordinatorTests` passed (see the PR).
- Not checked on screen: no Local app build was made for a test-only change.
