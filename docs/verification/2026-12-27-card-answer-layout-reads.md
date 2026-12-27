## 2026-12-27: Read the iOS card answers together

The approval readiness check runs at 22 call sites. One successful look used three accessibility reads, one for the existence of Allow once and one per answer for its state. Now a single snapshot must show both enabled together, with the correct thread and exact labels. A missing snapshot causes another look with the existing backoff and deadline. The large-text check also reads its pair together. The asking picture and the pixel assertion share a screenshot.

Ran four CardAnswerLayoutTests on this checkout's iPhone 17 Pro Simulator (iOS 26.5) in original, changed, changed, original order. All 16 cases passed, none skipped. The tests were testACardSaysWhatIsAsked, testAChangeHoldsTheAnswers, testARefusalGivesTheButtonsBack and testStackedButtonsAtTheLargestText.

| Four cases | Original | Changed |
| --- | ---: | ---: |
| First comparison, top-level XCTest lookup activities | 86 | 46 |
| Second comparison, same activities | 103 | 53 |
| First comparison, sum of case durations | 46.69 s | 38.46 s |
| Second comparison, sum of case durations | 37.29 s | 37.16 s |

Count the top-level Find the, Checking existence and Get number of matches activities in each case with xcresulttool get test-results activities. Include application lookups for screenshots and snapshots. The first run used a cold Simulator. Exclude build and boot from test durations. The stronger result is fewer lookups. The warm comparison alone shows little elapsed difference. No suite-wide extrapolation.
