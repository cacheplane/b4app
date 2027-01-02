## 2027-01-01: Test audit and CI wall time

### What changed

The audit found 6,662 declarations on `ea64f132`. Each parameterized function counts once. The inventory includes Swift Testing, XCTest, Rust, JavaScript, Python, shell, Bats, Helm and Terraform. It counts declarations in source, including opt-ins. Runtime case counts can differ.

| Decision | Declarations | Disposition |
| --- | ---: | --- |
| Keep | 6,066 | Retain a distinct failure mode, input boundary or integration path. |
| Trim or combine | 235 | Cut redundant work or take on a check from another test. |
| Merge into another test | 203 | Move the useful part into 181 surviving tests, often as another input or an assertion on an existing fixture. |
| Delete | 158 | Remove the entire case. |

One new test exercises both workers and the steps the layout gate depends on. **6,302 declarations remain**, down 360 (5.4%). Parameterized tests can still run each input separately. The number of declarations retired overstates the reduction in work.

The first pass removed 24 declarations, trimmed 28 and repaired ten flaky scenarios. In a second pass, small agents reviewed all 6,638 surviving originals in 40 groups. Each review identified what could break, compared similar tests and named a destination for each proposed merge. We checked the proposed cuts against the source and the failure records. Where two tests have the same outcome but cover different failure paths, both paths still need an assertion. All 88 tests with evidence of catching a regression or a deliberately introduced fault survived.

- The Hub's migration test starts with the settings migration present and the relay and accounts migrations missing. The public runner must fill the gaps and safely rerun. This replaces three scratch migrations that tested the library in isolation.
- A separate stress test projected an intermediate document after each chunk but only checked for crashes. The seeded scalar test now reads intermediate documents and compares the final document with the single-pass parse. The separate random sweep is gone.
- The sidebar margin test now checks the notice and row geometry in the same rendered sidebar across three widths. Single-width renders and assertions that copied the spacing constants went away.
- Tests that only interrogated fake runtimes or replayed raw recordings went away where adapter tests already exercised the translation. Closing a session still needs an observable effect in the fake.
- Negative clock skew is now a row in the elapsed-time table. A nudge while a failure is being reported and a nudge during retry sleep still run as separate inputs because they wake the sync loop differently.
- The removed Display settings page had an absence test left over from the change itself. Older clients can still send fields for obsolete settings, so the wire compatibility tests stay.
- The character split sweep repeated a subset of the Unicode scalar splits. The scalar sweep still includes cuts inside CRLF. The attention fixture's raw column and ordering checks repeated what the SQL imports and deliberate faulty variants exercise.
- Several tests encoded and decoded a value with the same synthesized codec. Independent payload examples and old wire shapes stay. The nonoptional values the compiler identified no longer go through `#require`.
- The tab strip's single-tab assertions moved to the first step of the longer journey. The dedicated launch and a check of static pixel arrays went away. The Background page layout counter stays because it reproduced a real freeze.
- Removed assertions that copied workflow text, including checks for long-deleted shard variables. The tests exercise the wrapper with a recording executable, the actual readiness shell with both outcomes, and the gate with absent or failed workers. The retry classifier still checks the workflow's dependency graph.

### Full-suite execution follow-up

The second review left 6,318 declarations at `3e7f86ce`. Its 16 families passed in 63m39s. The iOS layout suite took 39m15s, including 154 app launches for 134 tests. The next pass combined 16 of those tests into other journeys and two history checks into one. It kept all 88 flagged declarations. The [pull request](https://github.com/cacheplane/b4app/pull/556) records the subsequent full-suite and hosted runs.

- Read a card's message and button geometry before narrowing the window. Check a closed menu's read count after checking its preview. Check the refusal and re-enabled buttons on the renamed row before changing its question.
- Check the Background page's grid before stopping a tile. Check swipes, Back, the cleared failure marker and a tab with no tasks in the same launches. The swipe from the middle starts below the tiles, matching the fix that landed separately on main.
- The tab strip still opens three threads through the list. The swipe tests start with those threads already open through the fixture's normal model. They still exercise horizontal paging, Back, a nested scroll view, the keyboard and Reduce Motion.
- Three journeys repeated the same geometry or hit tests in both appearances. Keep the new-thread status check in dark appearance and the composer and scrolling checks in light appearance. This drops the other three screenshot sets. Tests that measure colours in both appearances still do so.
- Each read of a different history resumes its own thread. Use one server for 15 invalid histories and then four valid page boundaries. Read all 153 horizon pixels from one frame for each of the eight combinations of daylight and appearance. Card tests also share a bitmap where they read several positions on the same view.

Three isolated warm runs per version on the same checkout, with the Swift Testing parallelism limit set to four. Times are medians reported by the test runner, excluding build and process startup. The old measurements used the test binary from `3e7f86ce`.

| Work | Before | After | Speedup |
| --- | ---: | ---: | ---: |
| 19 history inputs | 7.612 s | 0.302 s | 25.2× |
| Horizon position and colour | 55.166 s | 2.811 s | 19.6× |
| Minimum detail size, six variants | 1.056 s | 0.607 s | 1.7× |

These improvements apply to the selected tests. A tenfold improvement across all 16 families would require about 6m35s, less than the baseline time for the Swift package alone.

During the hosted run, D-453 changed the pacing tests on main. The short-backlog test now stays independent. It checks the exact text after each of three ticks, the ticker stopping when empty and the first character after it restarts. The longer test checks the fractional step. This restores one declaration from the earlier review.

At [061cabed](https://github.com/cacheplane/b4app/actions/runs/53253955200), the two hosted workers ran exactly the same 118 iOS tests as the local bundle, with no skips, retries or overlap. The 35 affected journeys became 19 and took 5m51s instead of 9m57s in the local full runs. The number of iOS app launches dropped from 154 to 135. The first local layout run took 39m48s and failed in an unchanged case, `testAListHiddenBeforeTheWindowNarrowsReadsNothing`. After a tap in a wide window, the main thread stayed in SwiftUI in 87 consecutive samples. XCTest could not get a snapshot. The cause is open. The same case passed three focused repetitions and the whole bundle passed in 34m03s on a fresh Simulator. Xcode also had trouble entering desktop automation before running any tests. The pull request reports those starts separately.

### Local measurements

Ten repetitions on a shared Mac, run serially by family before changing the tested code. Each total adds the nth run of each family. Build-only preparation and measured database maintenance are excluded. The Swift driver ran the CI batches plus parser and colouring timing tests. The other commands covered Hub and Preview Rust, Preview and runtime JavaScript, script and hosted Python, hosted Mac and tag scripts, Bats, Helm, both mock Terraform suites, desktop recovery, iOS layout, and the standalone status phone harness. Paid live sessions, signing, deployments and cluster provisioning were outside this exercise.

| Family | Median before | Failed before | First run after | Second run after |
| --- | ---: | ---: | ---: | ---: |
| Swift package including timings | 14m55s | 5/10 | 18m17s | 28m05s |
| Hub | 4m02s | 0/10 | 2m30s | 4m40s |
| Desktop recovery | 4m45s | 7/10 | 6m07s | 7m26s |
| iOS layout | 35m44s | 3/10 | 50m33s | 46m46s |
| Standalone status phone | 1m47s | 0/10 | 5m42s | 1m47s |
| Other eleven families | 3m48s | 0/10 | 3m22s | 5m35s |
| First fifteen without the standalone phone | 63m54s | 9/10 | 80m49s | 92m33s |
| All sixteen | 65m54s | 9/10 | 86m30s | 94m20s |

Both measured post-change passes were slower. The shared machine's one-minute load average rose above 400 during the layout run. This comparison cannot isolate a speed difference caused by the patch. The desktop and phone alert regressions each passed ten targeted repetitions, then both passed again in their full suites. In the first pass all Swift batches passed. The layout run passed 134 of 135 tests. Its recording showed two identical drags at large text that never scrolled. The subsequent test change varies the second drag when the first leaves the list stationary. The two-drag limit and every command's visibility check remain. Retesting time is outside the table. Both slash list journeys then passed in five consecutive runs each.

In the second pass Xcode recorded 135 layout tests passed with no skips. Editing the wrapper while its shell was waiting for Xcode caused a nonzero exit after the summary. This run counts as failed. The one Swift failure was a hover tint in the sidebar grid test. Injecting the hover reproduced the same two darker samples at 220, 240 and 400 pt. Moving directly into the gap left them dark. Entering each sampled control and then moving to the gap cleared all three cases. Sampling a point just outside the fill instead of the edge still failed at all three widths. Both sidebar suites passed all 39 tests. The grid and hover tests also passed five times each in fresh processes. On the next run all seven Swift batches passed. The phone filter test failed after navigating back and passed five subsequent focused runs.

In the second review, the first Swift run caught two incorrect test expectations introduced during consolidation. The released sidebar failure must rank ahead of a more recent finished row. The greeter avoids repeating the same words, so the test checks each request twice, including its return to a clock greeting, changing only the time or the turn between requests. A third failure was a programmatically opened popover redirected to the pinned row. The layout test now ignores pointer entries while tracking the original row. Pointer behavior has separate hosted tests. The device test tapped Account as the Settings sheet was sliding in and never left Settings. It now waits for two matching frames before tapping once. The PR gives the final results including these failures.

- Seven additional desktop starts failed to enter UI automation and produced no useful test run. The ten desktop runs in the table all reached the suite.
- On repetition ten the relay size test exceeded its one-minute limit under heavy host contention. Its child was waiting for a manual clock when the test exited. After 30 minutes without progress the stuck process was stopped. The timing batch ran and the entire interrupted batch was rechecked unchanged. The total includes time lost to the stall and excludes the separate recheck. The stall counts as a failure.
- The desktop test clicked a row while the brief above it changed height. The iPhone test looked for a hittable card immediately after an alert left the accessibility tree. Both retain the original end-state assertions. The other fixes wait for closed work, signal the start of a transcript fetch, measure height before scrolling, check observed animation reversals, exclude a lone edge pixel from bar detection, and keep a manual-clock relay call from blocking test teardown.
- While the measurements ran, main independently fixed the scroll ordering and the relay child lifetime in #539 and #548. The local comparison includes the matching changes. The PR's hosted run also includes intervening changes on main.

### Pull requests over 30 days

The window covers runs created between 2026-12-02 03:08:55 and 2027-01-01 03:08:55 UTC. It includes 579 PR workflow runs, of which 564 were CI, nine Infra and six Hub chart. The review covered 713 CI attempts and 724 failed job records across all three workflows, including dependent gates. All nine Infra runs passed. Three chart runs failed. The rate below uses the primary CI workflow and counts one first attempt per run.

| Measure | Count | Rate |
| --- | ---: | ---: |
| First attempt passed | 258 / 385 | 67.0% |
| First attempt failed | 127 / 385 | 33.0% |
| Only confirmed runner acquisition failures and their gates | 24 / 385 | 6.2% |
| Failed, then passed on the same commit | 63 / 385 | 16.4% |
| Either signal, counting 18 overlapping runs once | 69 / 385 | 17.9% |

The other 179 first attempts were cancelled. Two pending runs in the original extract were subsequently confirmed cancelled. The final observed outcomes were 328 passed, 54 failed and 182 cancelled. The two signals account for 54.3% of first failures. A same-commit recovery can include an intermittent product defect. The confirmed runner-only rate is the firmer measure. No cause is assumed for the remaining 58 first failures. One new PR cannot establish a new long-term rate.

For a comparable recent wall time, use every successful first attempt since December 31 in the window that ran all three Mac workers. In all 13 the iOS layout Mac finished last. Median creation-to-last-job time was **83m48s**, including queueing. The layout job took 66m57s at the median, its test step 58m46s, and its wait for a runner 13m42s. The package and app Macs ran for 27m41s and 9m54s respectively. Component medians need not sum to the median wall time.

The 13 run IDs were 53070456003, 53068731764, 53059212531, 53041554874, 53036191017, 53022331184, 53014926306, 53003156555, 52903000577, 52899944286, 52891873342, 52885996387 and 52879023206.

The result bundles for [53022331184](https://github.com/cacheplane/b4app/actions/runs/53022331184), [53041554874](https://github.com/cacheplane/b4app/actions/runs/53041554874) and [53070456003](https://github.com/cacheplane/b4app/actions/runs/53070456003) gave median class times of 659 s for Background, 481 s for the glass composer and 111 s for tab swipes. The first split moved these classes to the existing app Mac. Both Macs now build the harness.

### Measuring and adjusting the split

[The first full PR run](https://github.com/cacheplane/b4app/actions/runs/53184548101) passed in **108m08s**. The longest Mac execution fell by 17m43s, but assignment delays put the package job last. Its gate finished five seconds after the worker. The two Xcode result bundles contained exactly the same 135 test IDs as the unsplit local run. All passed with no duplicate IDs, skipped tests or retries.

| Worker | Waiting for a runner | Execution | Layout tests |
| --- | ---: | ---: | ---: |
| App builds | 12m21s | 31m49s | 46 |
| iOS layout | 44m13s | 49m14s | 89 |
| Swift package | 75m09s | 32m20s | — |

Moving the banner and device classes to the app Mac takes another 195 s off the layout Mac in that sample. Across the three earlier bundles and this run, the median of the longer predicted job fell from 46m22s to 44m25s. This estimate transfers each class's observed time unchanged and charges both jobs the full layout overhead on the earlier runs. [The rebalanced run](https://github.com/cacheplane/b4app/actions/runs/53201519452) passed in **71m53s**. Its longest Mac execution was 47m43s. The three Macs together ran for 112m28s, up from 104m37s at the baseline median. The app and layout bundles contained 51 and 84 distinct tests respectively, with one retry of the task tile menu gesture. The second review then removed a layout test that fed fixed samples into the fixture’s own motion detector. The app journeys that exercise real card movement remain. [PR #556](https://github.com/cacheplane/b4app/pull/556) records the measurements after the second review.

To avoid unnecessary assignments, the Swift driver now selects the package Mac alone. Lint always exercises the recording harness and the tools that analyze CI timings. The scope rules use exact filenames and take the union for mixed changes. Replaying the 279 first-parent changes on main during the same 30 days as individual PR diffs would have avoided six layout jobs, five app jobs and two package jobs across seven changes. Assignment times for the remaining jobs depend on GitHub capacity. Main still runs every suite.

### Good tests

The local review matched repository working directories in 211 agent sessions, including nested logs, and checked runner failures against fixes and verification records. Direct GitHub fetches were excluded from the local evidence. The 88 flagged declarations include both suites with a test named `aRefusedAnswerIsSpokenOnce`. The table distinguishes PR catches, reproduced defects, regressions covered after review and injected faults. A failure line alone did not qualify a test. No transcripts, user messages, credentials or local session identifiers are included.

The two direct PR product catches came from [51991023697](https://github.com/cacheplane/b4app/actions/runs/51991023697) and [52221170793, attempt 2](https://github.com/cacheplane/b4app/actions/runs/52221170793/attempts/2). In the first, the exact incoming window event was inferred from the reproduction.

| Evidence | Good tests | Failure detected or guarded against |
| --- | --- | --- |
| [PR catch](2026-12-27-covered-list-window-news.md) | `aCoveredListDoesNotFollowTheSelection` | A covered list redrew when window state changed. |
| [Regression](2026-12-27-covered-list-window-news.md) | `aCoveredListIgnoresNewsThatChangesNothing` | Reproduces redraws from environment changes while the list is covered. |
| [PR catch](2026-12-28-card-growth-in-a-slow-app.md) | `testANewCardGrowsOnceTheRowsHaveMoved` | An expanding card overlapped rows that were still moving. |
| [Regression](2026-12-28-card-growth-in-a-slow-app.md) | `testANewCardDrawnLateGrowsOnceTheRowsHaveMoved` | Delaying layout reproduced the overlap twice without the fix. |
| [Regression](2026-12-26-background-page-freeze.md) | `testPushingThePageSettles` | The Background page entered a layout loop in four of four pre-fix runs. |
| [Regression](2026-12-26-iphone-press-and-hold.md) | `testASecondHoldSaysAndAnswersWhatIsAskedNow` | A second long press showed stale preview content. |
| [Regression](2026-12-23-iphone-list-shape.md) | `testRenameOutlivesTheRow`, `testDeleteOutlivesTheRow` | A row changing state discarded a rename in progress or a delete confirmation. |
| [Regression](2026-12-20-status-marks-and-step-glyphs.md) | `theAgentsDotsJoinTheirLinesWithoutANotch` | Transparent notches appeared where the agent glyph dots met their lines. |
| [Regression](2026-12-15-stable-session-import.md) | `initialReadsReleaseTheirWriterOnFailureAndSuccess`, `rejectedSecondRowRollsBackTheWholeImportAndCanBeRetried`, `overlappingClientsLearnTheSameOwner` | Failed imports left partial state, leaked a writer or lost the existing owner under contention. |
| [Regression](2026-12-15-stable-session-import.md) | `aRetryCannotClearAnUnresolvedRuntimeIdentityChange`, `aShortenedTranscriptCannotReopenAFinishedToolOrResyncUnchangedRows`, `recoveryBeforeFirstSendSurvivesRestartAndPreservesLastGoodHistory` | A refresh could lose history, reopen finished work or clear a runtime identity conflict. |
| [Regression](2026-12-17-session-import-release-audit.md) | `differentFolderBytesAreAmbiguous`, `replayRequiresTheSameFolderBytes` | Two visually identical paths with different bytes were treated as the same folder. |
| [Regression](2026-12-29-approval-read-by-what-it-asks.md) | `aHeadingThatFillsTheViewIsNotWhatItAsks`, `aLongCommandIsReadByTheViewful`, `whatItAskedStaysSeen`, `lessRoomMovesNothing`, `aQuestionsFieldIsNotWhatItAsks`, `noButtonsComeWithoutTheirWordsOrUnderAFingerOnAnothers` | An approval could count as read while its request was offscreen. |
| [Fault injection](2026-12-29-card-under-a-thread-at-any-speed.md) | `testACardGrownUnderAThreadDoesNotEase` | Disabling the catch-up rule caused a covered card to animate on Back. |
| [Fault injection](2026-12-11-voiceover-hears-requests-and-turn-ends.md) | `theOpenThreadIsHeardOnceAndOthersNotAtAll` | Negative controls exposed missing or duplicate VoiceOver announcements. |
| [Regression](2026-12-28-soft-glow.md) | `aLitCardLightsNoNeighbour` | The light around a card bled into a neighbouring card. |
| [Review regression](2026-12-28-protocol-tool-rows.md) | `protocolToolRecoveryMirrorsOnlyNameAndOutcome` | Recovered tool results showed the wrong information on the phone. |
| [Review regression](2026-12-26-phone-error-notice-room.md) | `testAnErrorOnAShortPhoneLeavesTheFieldOverTheKeyboard` | The keyboard covered part of the field on a short phone. |
| [Review regression](2026-12-28-mac-thread-card-problems.md) | `aTurnThatFailedWhileItsAgentsWorkSaysWhy`, `anErrorBesideAStandingProblemIsInTheList`, `checkingAMissingSessionSaysWhatCameOfIt`, `aSignedOutTurnIsNotHeldUnderAnotherProblem`, `anErrorTheCardLeavesOutIsSaidElsewhere`, `openingConnectionsSaysNothingOfAnOlderError`, `aGoneFolderIsShown`, `tryingAgainIsTheCommandsRow` | Review found silent or misleading errors, including a failed turn with running agents and an older error attributed to a new action. |
| [Fault injection](2026-12-10-the-app-starts-a-stopped-launch-agent.md) | `aLoadedJobThatIsNotRunningMustBeStarted` | A stub reporting the loaded launch agent as not running made the test fail before the start rule was added. |
| [Regression](2026-12-10-a-never-sent-message-is-hidden-once-a-later-turn-exists.md) | `aNeverSentTurnIsHiddenOnceALaterTurnExists` | Before the change, the transcript drew the obsolete unsent message and note before the later turn. |
| [Regression](2026-12-10-send-during-turn.md) | `aSteerThatTimesOutAfterItsEchoIsTaken` | A steer that threw after its runtime echo was linked failed before the fix and could leave the item marked unsent. |
| [Regression](2026-12-10-send-during-turn.md) | `aSteerThatTimesOutAfterItsTurnStartedNamesThatTurn` | A steer that threw after a runtime turn took its item failed before the fix instead of returning it as taken. |
| [Regression](2026-12-15-background-tasks-mac-panel.md) | `aSeenStampKeepsTheStoredEndStringItself` | Date parsing and reformatting changed a stored task end by one millisecond, leaving the failure unseen. |
| [Regression](2026-12-19-clean-shutdown-disconnect.md) | `shutdownOwnsDisconnectReturnedAfterCancellation` | With a gated disconnect returned after reader cancellation, the pre-fix shutdown let it win and recorded a runtime-exit loss instead of a clean stop. |
| [Regression](2026-12-26-queue-test-waits.md) | `aSaveAnsweredAfterTheIdleTimeStillBringsTheRemoteDraft`, `leavingForAnotherPaneAndBackKeepsTheRemoteDraftComing`, `theEnvironmentFormKeepsTheRemoteDraftComing`, `aRemoteDraftThatLandsWhileTheThreadOpensIsShown`, `aSnapshotTakenOnTheNewThreadPageBringsTheRemoteDraft`, `aSnapshotTakenWhileTheFirstThreadOpensBringsTheRemoteDraft`, `aSnapshotTakenWhileAnotherThreadOpensBringsItsRemoteDraft`, `aSecondLoadOfTheThreadNeverReplacesTextSavedSince`, `aDraftReadThatFailsWhileTheThreadOpensIsMadeAgain`, `textTypedAfterAFailedDraftReadIsNeverReplaced`, `aThreadReopenedOverAnUnansweredSaveStillGetsTheRemoteDraft` | Different orders of saves, snapshots and thread opening lost remote drafts. All eleven failed against the earlier model. |
| [Regression](2026-12-26-refused-answers-and-sign-out.md) | `PhoneCardAnswerTests.aRefusedAnswerIsSpokenOnce`, `SidebarAnswerTests.aRefusedAnswerIsSpokenOnce`, `signingOutForgetsQuestionDraftsAndSeenThreads`, `notConnectedDropsAnEarlierFailure` | Two suites caught silent refusals. Sign-out left an answer in memory and disconnection showed an earlier error. |
| [Regression](2026-12-26-refused-answers-and-sign-out.md) | `aRefusedAnswerAndItsFailedTurnAreSpokenOnce`, `anAnswerToARequestThatHasEndedIsNotSpoken` | A refusal sounded twice or a finished request still announced an unconfirmed answer. |
| [Regression](2026-12-26-thread-in-front-after-launch.md) | `testTheThreadIsInFrontAfterALaunchIntoItsPage`, `testTheThreadIsInFrontAfterASwipeBackFromThePageItLaunchedInto` | After a notification opened the Background page, Back and swipe-back both left the visible thread counted as hidden. |
| [CI tooling](2026-12-30-layout-log-copy.md) | `test_every_layout_test_launches_without_xcodes_copy_of_the_log` | Caught 18 direct launches that copied 597 MB of fixture logging to stderr in one run. |
| [CI tooling](2026-12-26-queue-boots-simulator-early.md) | `test_queue_reuses_the_full_parallel_step_set_in_order` | Caught the old boot order and six deliberately misplaced queue steps. |
| [12-10](2026-12-10-a-connections-sign-in-status-follows-its-turns.md) | `aCompletedTurnClearsSignInNeeded`, `aReconcileChecksSignInNeededAgain` | A signed-in account still required sign-in after a successful turn or reconciliation. |
| [12-10](2026-12-10-a-never-sent-message-is-hidden-once-a-later-turn-exists.md) | `aTurnTheRuntimeFinishedIsNotLeftUnsent` | The completed turn was still stored as prepared and could be marked unsent. |
| [12-10](2026-12-10-a-send-that-never-ran-says-not-sent.md) | `aTurnThatWasNeverSentSaysNotSent` | A refused send incorrectly appeared as a failed turn. |
| [12-11](https://github.com/cacheplane/b4app/commit/84368f629a20de2c31d4771a3e5b51714da098e3) | `commandOutputIsAToolOutputDelta`, `outputPrintedSoFarIsOnTheRunningStep` | Before the fix the running step showed no output until the command ended. Disabling translation or storage breaks the corresponding assertion. |
| [12-10](2026-12-10-send-during-turn.md) | `aStoredItemAheadOfALostReplySettlesIt` | A lost reply left a send unsettled even after the transcript contained its item. |
| [12-26](2026-12-26-protocol-reply-recovery.md) | `protocolApprovalResumesWithOneStreamingReply` | Approval recovery on main duplicated a partial reply and could restore a stale waiting state. |
| [12-22](2026-12-22-sidebar-popover.md) | `aTitleGrowingToTwoLinesHoldsThePopoversAnswers` | Excluding a growing title from the hold let a click answer a button that had just moved. |
| [12-23](2026-12-23-iphone-list-shape.md) | `aSetLeftOutByAnEndedAccountDoesNotHoldTheNextRead` | Removing the ended-account guard broke the next read. The original test passed without this guard. |
| [12-24](2026-12-24-composer-small-menus.md) | `testALongSlashListScrollsInTheRoomOverTheField` | Four commands could not be scrolled fully into view on the old menu. Retain the reachability assertions. |
| [12-26](2026-12-26-hardware-return-picks-once.md) | `testOneHardwareReturnPicksOnce` | Hardware Return both picked and submitted a command on the old key handling. |
| [12-28](2026-12-28-mac-thread-card-motion.md) | `aReaderElsewhereIsNotMoved`, `aReaderJustOverTheCardKeepsWhatTheyRead` | When a card closed, a reader just above the end was treated as at the end and the text being read folded. Both checks fail without the fix. |
| [12-29](2026-12-29-approval-read-by-what-it-asks.md) | `theKeyboardLeavesTheListWhereItIs` | Dismissing the keyboard rewound the scrolled list for one and two questions. |
| [12-29](2026-12-29-cards-that-move-late.md) | `testRowsThatMoveLateHoldTheAnswers` | A delayed layout let answers become live before the rows stopped moving. With the hold removed the test failed three times. |
| [12-29](2026-12-29-deleted-thread-to-the-list.md) | `testAThreadDeletedInFrontGoesToTheList`, `testAThreadDeletedUnderItsPageGoesToTheList` | Deleting the thread left a new-thread screen or a blank page instead of returning to the list. |
| [12-29](2026-12-29-deleted-thread-to-the-list.md) | `testAThreadOpenedAsTheListSlidesInStaysOpen` | With the obsolete list request still pending, it closed the thread just opened during the slide. |
| [12-29](2026-12-29-import-preview-switch.md) | `movingOnStopsThePreviewBeingRead`, `aSessionChosenWhileAnotherIsReadHasItsPreview` | The abandoned preview read ran on and the newly selected session remained unavailable. |
| [12-29](2026-12-29-import-preview-switch.md) | `aBusyCoordinatorIsAskedUntilItAnswers` | Limiting retries to one lost the list while the coordinator was busy. |
| [12-31](2026-12-31-tab-menu-on-uikit.md) | `testATabsMenuKeepsATouchAsTheStripWouldRest`, `testSlidingToATabsMenuItemTakesIt` | The old tab menu dropped the touch on replacement. The held press failed 15/15 and the slide failed 3/3. |
| [12-31](2026-12-31-task-tile-menu-on-uikit.md) | `testSlidingToATilesMenuItemTakesIt` | The previous task tile menu lost the slide to Stop 3/3. The rebalanced hosted run needed one retry. Keep the assertion and investigate future failures. |
