## 2026-12-28: Reuse settled iOS layout measurements and remove a duplicate launch

The ordinary-size thread list test now measures the failed card during its existing launch. The largest-text check uses the upper end of the ordinary measurement tolerance, so it remains independent. Reuse each screenshot for its pixel assertions and attachment, read a settled banner once per screen and rely on the existing full-card readiness check for growth. Keep the visual checks, named attachments and all seven cases.

| Warm iPhone 17 Pro Simulator, iOS 26.5 | Before | After |
| --- | ---: | ---: |
| Launches in the selected journeys | 10 | 9 |
| Extra fixed one-second waits | 2 | 0 |
| Test command wall time | 206.53 s | 168.29 s |
| Command CPU | 42.18 s | 35.13 s |
| Peak command RSS | 425.36 MiB | 384.12 MiB |
| Passed / skipped | 7 / 0 | 7 / 0 |

Built separately and ran without building on the same warm Simulator. Selected all three banner journeys and the thread list title, alignment, edge tap and largest text tests. Excluded the cold run. One paired sample improved by 18.5% elapsed. The command counters exclude external Simulator processes. This does not predict the improvement across the entire suite.

Risk is medium because timing and pixel checks depend on the Simulator. Strict Swift formatting and the docs check passed.
