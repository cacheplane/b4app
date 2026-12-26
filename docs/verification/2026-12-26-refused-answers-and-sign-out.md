## 2026-12-26: A refused answer is spoken, and sign-out forgets the rest

Checked on a Mac running macOS 26.5 with Swift 6.3.3, on this branch. The decision is D-NNN. The tests use the scripted transport. No Simulator, iPhone, live provider or hub was involved, and neither app was launched. The Mac was shared with other builds.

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

### Not checked

- VoiceOver by ear, on either platform. The tests replace `announce`, so they show what is posted and how often, not that it is heard over the focus moving.
- The full suites, which CI runs, and an Xcode build of either app.
- `ComposerMenusSmokeTests`, where a failure message and a comment changed: the file was parsed and linted, not built or run.
