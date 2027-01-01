## 2027-01-01: Event gaps and their repairs, built and tested on CI only

Live events go on after a gap in the event stream, and one gap costs one repair. Decision: [D-441](../decisions/D-441-event-gaps-and-repairs.md).

**Nothing was built or run locally.** Other work held the Mac, so no Swift was compiled, no test was run and neither app was built there. The faults were traced in the code and not reproduced. **No test was seen to fail before its fix.** Which tests fail on the old code is known by reading only, and is listed below.

`swift format lint --strict`, `Scripts/docs-index.sh --check`, `Scripts/check_target_dependencies.py`, `Scripts/ci_scope.py` and `Scripts/tests/test_swift_batches.py`, which checks how `Scripts/test-swift.sh` splits its batches, were run. Neither `ci_scope.py` nor `test-swift.sh` needs a change. This change selects the package tests, the app builds and the iOS layout tests. `SocketServerHelloTests` runs in the batch with PostgreSQL and `EventGapTests` in the last one.

### CI

Run [53189067764](https://github.com/cacheplane/b4app/actions/runs/53189067764) on `8f37e594` was the first to build the whole change, the rule that a snapshot has the last word included. Its Swift package tests passed on the first attempt, with `EventGapTests`, `SocketServerHelloTests`, `SignInTests`, `InUseCountTests` and the client's tests among them, and both apps built. Its iOS layout tests had not reported when this was written. The three runs before it were each replaced by a later push before their Mac jobs ended.

CI ran the tests only with the change in place, so it does not show which of them fail without it.

### Which tests fail on the old code, by reading

"Old" is the code just before that part of the change, with the parts above it in place. D-439 was on main before the last part, and not before the others.

**Subscribing and the sequence in one step**

- `EventLogTests.aSubscriptionBeginsRightAfterItsSequence` does not compile: `subscribe()` gave a stream without a sequence.
- `SocketServerHelloTests.theFirstEventFollowsTheHello` does not prove the fault. It is a race, and may pass on the old code by luck. That `subscribe()` never suspends is the guarantee; the test holds the socket to using it.

**A gap moves the client on**

- `eventsAfterAGapAreDelivered` fails: only event 1 arrives, with three signals.
- `signalsNobodyHasTakenBecomeOne` fails: only event 1 arrives, with three signals.
- `RecordingLifecycleTests.aGapEndsTheRecording` is a guard and passes: a recording with a hole in it is refused, before and after.

**One repair, tried again** (`EventGapTests`)

- `aGapBeforeTheFirstSnapshotIsRepaired` times out on "the repair ran": nobody listened for the signal that early.
- `aRepairThatFailsIsTriedAgain` times out on "the first retry waits": nothing retried.
- `aNewConnectionEndsTheRetry` times out on "the retry waits", for the same reason. On the finished code it also holds that the wait ends with its connection.
- `aGapAsksForNoReconcile` fails: a `workspace.reconcile` is recorded.
- `gapsDuringARepairMakeOneMore` is a guard here. The client's change had already mended it: four snapshots before that, three after.
- `aWakeStillReconciles` is a guard.

**Events wait while the repair's snapshot is out** (`EventGapTests`, but for the sign-out)

- `aConnectionHeardDuringTheRepairStands` fails: the snapshot puts "ready" back.
- `anEventTheSnapshotOvertookIsStillApplied` is a guard of the cursor's rule. It should fail at "the event it overtook" on the old code, which moves the cursor to the snapshot's sequence and so drops that event, and with the hold but without the rule. CI runs only the finished code and cannot show either.
- `aCancelledWaitReturns` needs the new type, `EventHold`.
- `whatTheOldConnectionSaidIsNotPutOverTheNewSnapshot` fails: "heard", said on the old connection, is laid over the new one's snapshot.
- `aGapWhileEventsKeepComingIsRepairedOnce` and `aTurnsEndDuringTheRepairStands` are guards, as the next section says.
- `eventsGoOnBeforeTheRepairHasReadTheRest` is a guard: nothing was held before. It holds that the hold ends with the snapshot's lists, and not with the reads after them.
- `aNewConnectionDoesNotWaitForTheOldRepair` and `SignInTests.signingOutDuringAHeldRepairLeavesNoThreads` are guards.

### What changed against the plan

- **The plan was amended for D-439** before any code was written. D-439 puts the rows and turns heard since over a late snapshot, which was much of what the hold was for.
- **Two tests became guards** for that reason: `aGapWhileEventsKeepComingIsRepairedOnce` and `aTurnsEndDuringTheRepairStands` should pass without the hold. `aConnectionHeardDuringTheRepairStands` was added, since a snapshot still assigns the connections outright.
- **A new connection clears `heardForSnapshots`.** Its numbers carry no epoch, so what an old connection said could be laid over a new one's snapshot. Found by reading. `whatTheOldConnectionSaidIsNotPutOverTheNewSnapshot` was added for it, beyond the amended plan.
- **The check that the client is still the model's** also stands after the early read of the view settings, which only connecting does.
- `EventHold.isHeld` is worked out from the one stored value and not stored beside it. `TransportQueue`, a test helper, is now shared by two suites.
- **After review:** six comments were corrected, `theFirstEventFollowsTheHello` always closes its server, and `aRepairThatFailsIsTriedAgain` also holds that one signal counts as one repair. Two tests were added, `aNewConnectionEndsTheRetry` and `eventsGoOnBeforeTheRepairHasReadTheRest`, and `aNewConnectionDoesNotWaitForTheOldRepair` now looks for what was held before the new snapshot could hide it.
- **A snapshot has the last word on what it lists.** A review on pull request 555 found, by reading, that a held event older than the repair's snapshot could put back a turn whose end was lost, with nothing after it to signal again. It was traced in the code and not reproduced by a run. The plan applied every held event in full. Now one that the shown snapshot already counts leaves the rows, the connections and the running turns alone, except on the phone, and does everything else.
  - By reading, `aHeldEventDoesNotUndoTheSnapshot`, `anOvertakenEventDoesNotUndoTheSnapshot` and `aHeldEventChangesNoRowOrConnectionOfTheSnapshot` fail without that rule. `aHeldEventStillDoesWhatTheSnapshotCannot` and `aHeldTurnStillRunsOnThePhone` are guards against a wider one.
  - `anEventTheSnapshotOvertookIsStillApplied` changed what it waits for. It waited for an older event to start a turn that the snapshot, taken later, did not list, which was the fault itself. It now waits for text, which no snapshot holds, and still shows that the cursor does not move to the snapshot.
- The plan's run of the whole suite and its two app builds were left to CI.

### Not shown

- **No gap has been counted in real use.** No build with the counters of D-437 has been used yet, so how often gaps happen, and whether this changes it, is not known.
- Neither app was used by hand, and no gap was made on purpose in a running app.
- No test covers a retry's wait that is cut short by `disconnect()` or a sign-out; a new connection's is covered.
- No test covers `agent-workspace send` going on past a gap.
