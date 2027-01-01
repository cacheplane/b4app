## 2027-01-01: Reads judged by when their items were heard, built and tested on CI only

A late `thread.read` or page of history no longer puts an older item over one heard on the same connection since the thread was opened (D-444 lists the limits), and a read counts as stale when something newer stood over it. Decision: [D-444](../decisions/D-444-reads-judged-by-when-they-were-heard.md).

**Nothing was built or run locally.** Other sessions held the Mac, and the owner said this step's test runs lean on CI. No Swift was compiled, no test was run and neither app was built, so CI's first run is the first build of this change. The faults were traced in the code and not reproduced. **No test was seen to fail before its change.** Which tests fail on the old code is known by reading only, and is listed below.

`swift format lint --strict`, `Scripts/docs-index.sh --check`, `Scripts/check_target_dependencies.py` and `Scripts/ci_scope.py` were run. This change selects the package tests, the app builds and the iOS layout tests. Neither `ci_scope.py` nor `test-swift.sh` needs a change, by reading: `LiveRowsTests` names no window, network or deadline, and runs in CI's last ordinary batch with `RequestAnswerTests`, `LinkReconnectTests` and `EventGapTests`. `MirrorModelTests` runs in the discovery batch and `SessionServiceTests` in the one with PostgreSQL.

`git diff --stat` shows no change in `Hub`, `Tests/Fixtures`, `Sources/WorkspaceProtocol`, `Sources/Coordinator` or `Sources/WorkspaceMirror` against `867cd6bc`, the commit this was built on.

### CI

Run 53209002055, on `ed7aa5f7` (before main was merged in again): the Swift package tests passed, 3836 tests in 356 suites in the largest process, with `LiveRowsTests`, `RequestAnswerTests`, `LinkReconnectTests` and `EventGapTests` among them, and both app builds passed. The iOS layout tests had not finished when this was written. Nothing was built or run on a Mac by hand, and no test was seen to fail before its change.

### Which tests fail on the old code, by reading

"Old" is the code just before that part of the change, with the parts above it in place.

**Items against reads and pages**

- `RequestAnswerTests.aReadFromBeforeAnEventDoesNotUndoIt` fails in its three cases without a position (an open, a reconcile and a refresh): the tool goes back to running. Its three cases with one are guards, since D-439 mended them.
- `RequestAnswerTests.anEventDuringTheOpenIsShown` fails without a position. With one it is a guard.
- `RequestAnswerTests.aReadThatCoversAnEventIsNotUndoneByIt` fails: the older event writes its row over the read's.
- `RequestAnswerTests.aReadFromAnotherEpochIsPlacedByItsAsking` fails where the read lands after the event: its number, 500, hid the event. Where it lands before, it is a guard against refusing the event for the same reason. Both cases also check the count, which was absent before.
- `MirrorModelTests.anItemHeardDuringAPageReadStands` fails: the page's older copy wins.
- `LinkReconnectTests.aReconcileOfAReplacedConnectionIsDropped` fails: the old connection's title is shown.
- `LiveRowsTests` does not compile: it tests the new type. One of its tests takes 200 seeds.
- Guards: `RequestAnswerTests.aRowTheReadNoLongerHasGoes`, `RequestAnswerTests.aCoveredEndStillCompletesItsStream` and `EventGapTests.aHeldEndStillEndsTheReplysText`.

The first two faults on the Mac need a read without a position, which neither transport sends today. The event that a read already covers and the page's fault need nothing unusual.

**A new stream, and the count**

- `LinkReconnectTests.aReconnectStartsTheNumbersAgain` times out in both cases: the new stream's event 1 is taken for one that the read at 5 covers. `LiveRows` brought that hazard in, so this guards the change against itself.
- `LinkReconnectTests.aPageAskedForBeforeTheHelloDoesNotHideWhatComesAfterIt` fails with the numbers started again only at the hello: the page is at 5 and the event at 1.
- `LinkReconnectTests.aPageFromAReplacedConnectionDoesNotHideWhatTheNewOneSays` was written after the rule it holds, and is a guard.
- `RequestAnswerTests.aStaleReadIsCountedOnce` and `aReadOvertakenByOneThingIsCounted` fail: nothing was counted.

**A refused read**

- `RequestAnswerTests.aReadRefusedDuringTheOpenShowsTheNewerItems` fails: the thread opens with the refused read's own items.
- `LiveRowsTests.whatIsKnownOutlivesARefusedRead` fails where the history is local: the last read's items were not kept.

**Two tests of D-439's contract**, which change no source and should pass at once

- `ConversationCommandTests.aReadCarriesItsPlaceOnlyWhenItHasOne`.
- `SessionServiceTests.aReadHoldsWhatItsPositionCovers` reads over and over while tools run. **It may pass whichever order the position and the rows are taken in.** The plan asked for one run with that line moved, and it was not made. D-439's own test was found to pass both ways. That order rests on the code.

### What changed against the plan

- **The plan was amended first,** for D-439, which was by then on main, and for D-441. Its Task 4 was done by D-439 and has no commit here. Its Task 3 shrank to the two tests above. Turns left `LiveRows`.
- **It was built on the branch of D-441** (`867cd6bc`, pull request 555) before that had merged, since both change how events are applied.
- **The half of `WorkspaceModel+ThreadReads.swift` on snapshots was left alone,** as another open pull request (558, D-442) changes it.
- **The numbers start again with the new client and not at its hello,** and **a refused read shows what `LiveRows` holds and not what is on screen.** The plan's decisions 2 and 8 say otherwise. A review found both by reading: a page asked for before the hello kept an old number, and a read refused while its thread opened had nothing on screen to give way to. `LiveRows` keeps the last whole read's items for the second.
- **`LiveRows` also keeps where each row itself is from.** Without it, the end of an item that a read covers and lacks would have marked the older, running row as ended.
- **After review,** tests were added for rules that had none: each cause of a stale read by itself, a page from a replaced connection, a reply's end held by a repair, and three lines of the rule in `LiveRowsTests`. These fixes were made together before this record, as CI would be the only run.
- The failing runs, the run of the whole suite and the two app builds were left out or to CI.

### Not shown

- **How often this happens in use is not known.** No build that counts `staleReadsRefused` has been used.
- Nothing was timed, and no speed is claimed.
- Neither app was used by hand. Not tried: a tool that ends while its thread is being opened, the iPhone's link dropping while an older thread's pages are shown, and the "Stale reads refused" line in Diagnostics.
- No test covers the known limits that D-444 lists.
- No test holds the rule for a connect that is replaced while it waits for its hello, nor for a hello whose number is not 0.
