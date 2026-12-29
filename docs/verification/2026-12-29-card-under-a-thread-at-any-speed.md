## 2026-12-29: The card that grows under a thread is checked at any speed

Corrects `2026-12-28-card-under-a-thread-on-ci.md`, whose change did not make `CardAnswerLayoutTests/testACardGrownUnderAThreadDoesNotEase` run on a hosted Mac. In pull request 487's own run it was skipped again: the longer ask was laid out 961 to 1096 ms after Back in all five rounds. There the app itself is that late, not only the frames, and the list catches up without easing for half a second only.

- **Also:** `2026-12-29-card-readiness.md` replaced a pause with a mark that said when the fake Mac had sent the longer ask, which is before the phone's row has it. Here, at a load of about 150 to 580, the test was skipped in 2 of 4 runs with it and in none of 4 with the pause put back. The mark now counts once the row has moved. That alone was not enough: 2 of 7 runs were still skipped.
- **Now** the harness can say how long the list catches up (`LAYOUT_CATCH_UP`, the environment value `listCatchUp`), and this test makes it 120 s. It has no retry and no skip. The app's own time is still half a second, which `CalloutEdgeTests` holds `ListMotion.catchesUp` to. What only this test checks is that the phone's list goes by it.
- **It fails** with `catchesUp` made to return false: 15 heights from 184 to 224 in place of two.
- **It passes** 3 of 3 at full speed and 2 of 2 in an app stopped for 60 of every 100 ms, where it was skipped before. All 25 `CardAnswerLayoutTests` passed, none skipped.
- The whole iPhone layout suite was not run here, and no hosted Mac has run this version yet.
