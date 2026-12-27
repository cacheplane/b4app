## 2026-12-26: A refused answer is spoken, and sign-out forgets the rest

Checked on a Mac running macOS 26.5 with Swift 6.3.3, on this branch. The decisions are D-378 and D-379. The tests use the scripted transport. No Simulator, iPhone, live provider or hub was involved, and neither app was launched. The Mac was shared with other builds.

### Failing first

The new tests ran on main's sources (c0a19875) with `./Scripts/test-swift.sh --filter 'SidebarAnswerTests|PhoneCardAnswerTests|SidebarModelTests'`: 85 tests, 14 issues, all in these four.

| Test | On main |
| --- | --- |
| `SidebarAnswerTests.aRefusedAnswerIsSpokenOnce`, from the list and from the thread's card | nothing was spoken |
| `PhoneCardAnswerTests.aRefusedAnswerIsSpokenOnce` | nothing was spoken for a refusal or for an answer the link may have lost |
| `SidebarModelTests.signingOutForgetsQuestionDraftsAndSeenThreads` | the typed answer was still there, and the thread still counted as seen |
| `SidebarAnswerTests.notConnectedDropsAnEarlierFailure`, for an answer, a command and a server | the list's error line read "Stop failed.", the earlier failure, and not "Coordinator is not connected." |

`SidebarAnswerTests.aRefusalAfterSigningOutIsNotSpoken`, and the checks that a stale answer, an accepted one and a waiting one say nothing, passed there too, since nothing was ever spoken. They guard the change.

### With the change

| Command | Result |
| --- | --- |
| `./Scripts/test-swift.sh --filter` on the three suites above and `SendStateTests`, `AnnouncementTests`, `AnnouncementModelTests`, `RequestAnswerTests`, `TurnErrorRemedyTests`, `RecoveryModelTests`, `LocalSendDraftTests`, `AttentionModelTests`, `ThreadMarkTests` | 210 tests in 12 suites passed |
| The same on `AsyncQuestionModelTests`, `AsyncQuestionCardTests`, `AccountModelTests`, `AccountSettingsTests`, `SignInTests` (which also matches `AppleSignInTests`), `MarkGeometryTests` | 136 tests in 7 suites passed |
| `swift format lint --strict --recursive Sources Tests Apps Package.swift` | clean |

### After the review, and the covered list's minutes

An independent review of the first commits found that a refused answer to a Codex async question could be heard twice, and that the phone could speak "Not confirmed" for a request that had already ended. CI had also failed another pull request on `PhoneListViewsTests.aCoveredListDoesNotFollowTheSelection`. Both were tested on this branch after merging main at 99653c60 (D-366).

`./Scripts/test-swift.sh --filter 'PhoneListViewsTests|SidebarAnswerTests|PhoneCardAnswerTests'` on the code before the fixes: 102 tests, 8 issues.

| Test | Before |
| --- | --- |
| `SidebarAnswerTests.aRefusedAnswerAndItsFailedTurnAreSpokenOnce`, the turn's end first and the refusal first | both were spoken, in either order |
| `PhoneCardAnswerTests.anAnswerToARequestThatHasEndedIsNotSpoken` | "Not confirmed: your Mac may not have received this." was spoken |
| `PhoneListViewsTests.aCoveredListDoesNotFollowTheSelection`, a card and a row, now with a covered list's minute of 0.01 s | the covered card and row were drawn again |
| `PhoneListViewsTests.aCoveredListsTimesWaitForItsReturn`, a card and a row | 30 readings of the time in 0.3 s under the thread, one a minute |
| The same, a project's heading | timed out waiting for its first short minute: it kept a 60 s clock of its own, which nothing could stop |

`SidebarAnswerTests.aRefusalDoesNotSilenceAnotherTurnsEnd`, `PhoneListViewsTests.aReturningListReadsItsTimesAtOnce` and `.whatDrawsATimeStaysTheSameViewUnderAThread` passed before too. They guard the fixes.

With the fixes, the three suites above and `SidebarGridTests`, `SidebarViewsTests`, `SidebarCardTests`, `CalloutEdgeTests`, `SidebarModelTests`, `SendStateTests`, `AnnouncementTests`, `AnnouncementModelTests`, `RequestAnswerTests`, `AsyncQuestionModelTests`, `AsyncQuestionCardTests`, `SidebarMetricsTests` and `SidebarPopoverTests`: 361 tests in 16 suites passed. `swift format lint` was clean.

### Not checked

- VoiceOver by ear, on either platform. The tests replace `announce`, so they show what is posted and how often, not that it is heard over the focus moving.
- The full suites, which CI runs, and an Xcode build of either app.
- The covered list in the Simulator or on an iPhone. The phone's views were hosted on the Mac at the phone's sizes.
- The refused question against a real Codex or through the coordinator: the test gives the model the event and the error that `SessionService.send` makes.
- `ComposerMenusSmokeTests`, where a failure message and a comment changed: the file was parsed and linted, not built or run.
