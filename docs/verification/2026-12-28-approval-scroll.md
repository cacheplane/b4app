## 2026-12-28: Wait for the approval heading before recording the button

Wait for the requested 46, 52 or 58 points of the second approval card to come into view before measuring where the first button was. Retain the error, one-second hold, return to the top and non-overlap checks from #464. This is independent of the covered-list redraw work in #465.

| Local measurement | Before | After |
| --- | ---: | ---: |
| Passing positions with a diagnostic 600 ms scroll delay | 0/3 | 3/3 |
| Passing positions without injection | 3/3 | 3/3 |
| Focused Swift Testing time, excluding compilation | 7.96 s | 6.69 s |

The injected delay exposed a race with the fixed 300 ms pause. It was removed before the final run. These are individual local samples, not a CI failure-rate estimate. The three related suites passed all 74 tests. Strict formatting and the docs check passed.

Risk is low. This changes only the hosted test fixture and keeps the existing timeout.
