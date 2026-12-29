## 2026-12-28: The card that grows under a thread is judged by its layout, not its frames

`CardAnswerLayoutTests/testACardGrownUnderAThreadDoesNotEase` was skipped on the seven hosted iOS layout runs looked at, before and after the change in `2026-12-28-card-growth-in-a-slow-app.md`. A skip is neither a pass nor a failure, so nothing checked on CI that a card which changed under a thread has its height at once after Back.

- **Reproduced here** under a load of 200 to 400 on 10 cores: every round was thrown out, with and without the test's own queries after Back, so those are not the cause.
- **Cause: the test's bound.** The app eases nothing it draws within 0.5 s of Back. The test took the time of the first frame that showed the taller card. In ten rounds the app laid the card out 175 to 483 ms after Back and rightly did not ease it; the frame came up to 0.8 s after that. The test threw out all ten.
- **Now** the harness notes when the card's buttons are laid out lower (`fixture.card-lowered`), and a round counts when that is within 0.5 s of the list's return to the window, which is never later than the app's own time for Back. The app is unchanged.
- **It passes** 3 of 3 at a load above 300. **It fails** with `ListMotion.catchesUp` made to return false (15 heights from 184 to 224 in place of two).
- All 25 `CardAnswerLayoutTests` passed at full speed, none skipped. The whole iPhone layout suite was not run here.
- In an app stopped for 60 of every 100 ms it was still skipped once: the card was then laid out 652 to 1188 ms after Back.
- `Scripts/test-ios-layout.sh` now says why a test was skipped, so a hosted run's log gives these times. Whether the test now runs on a hosted Mac is not known until one has run it.
- One local run used an older copy of the test than the one built, on a loaded Mac, and was thrown away. The runs above were checked to have read the new mark.
