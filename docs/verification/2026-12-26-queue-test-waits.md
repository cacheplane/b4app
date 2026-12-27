## 2026-12-26: Two Mac tests that timed out in the merge queue

`AttentionModelTests.singleRemoteDraftChangeDuringIdleWindowIsNotLost` failed twice
in a day, and `SidebarActionsTests.newThreadDimsUnderAPressAsATileDoes` once, on
changes that touched neither.

**The draft test** gave the model six real seconds, two of which are the idle time.
On CI the tests share one main actor, and tests beside it with no wait of their own
took four to eight seconds. A copy of the old test, run beside a temporary suite
that held the main actor in 50 ms turns, failed in 3 of 15 runs, 2 of them with the
press test in the process too. It gave up after 6.6, 6.8 and 7.6 seconds and the
draft came after 8.8, 9.0 and 10.1, so in that order nothing was lost. Six CPU loads
alone never failed the old test, nor the new one (30 runs each). The new one holds
and advances the model's clock and has no real wait.

Forcing other orders with the scripted transport did find losses in the app. Four
new tests failed on the old model, three with "local" and one with "older" where
"remote" was due: `aSaveAnsweredAfterTheIdleTimeStillBringsTheRemoteDraft`,
`leavingForAnotherPaneAndBackKeepsTheRemoteDraftComing`,
`theEnvironmentFormKeepsTheRemoteDraftComing` and
`aRemoteDraftThatLandsWhileTheThreadOpensIsShown`. They pass with the fix.
`aReadFromBeforeAnotherThreadOpenedNeverReplacesItsDraft` passed before and after.

A review found that a snapshot could lose the draft too. Seven more tests failed
first, each for its own order: a snapshot on the new-thread page, one while the first
thread opens and one while another does, a second load ending after text was typed
and saved, a draft read that fails while the thread opens, text typed after such a
failure, and a thread reopened over an unanswered save. The one with text typed after a
failure failed because no second read was made; typed text was not replaced before
the change either. For the last, which the fix
already covered, the line it checks was taken out for that run.

Twenty-one waits of 3 to 10 real seconds for something an event brings now have
`waitUntil`'s own limit of 60, which only ends a test that would hang. One of them,
in `snapshotRecoversAMissedDraftChangeWithoutEchoingIt`, was of 5 seconds in a test
that had taken 6.0 on CI.

**The press test** kept the press from the button with a local event monitor of its
own, added last. AppKit calls the monitors in no stated order, and when the test's
came first the app's never saw the press. In a logged run the two cases took 2 and
5 passes before the app's monitor was called. Beside six CPU loads the old test
failed 1 run in 10 with CI's message. The window now keeps the press, after every
monitor has had it, and the wait does not give up the main actor. Beside the same
load it passed 30 of 30. Timed in 10 more runs, the press was drawn within 3 passes
every time and 3.9 seconds at the most, of the 30 allowed.

Not run here: the full suite, an iOS build, the real app, and two real devices. CI
runs the first two.
