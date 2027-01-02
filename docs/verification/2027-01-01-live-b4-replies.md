## 2027-01-01: Live B4 replies, built and tested on CI only

A B4 reply no longer says "Partial reply." while it is still being written, and says it again once nothing on this Mac watches its run. Decision: [D-446](../decisions/D-446-live-b4-replies.md), which lists the limits.

**Nothing was built or run locally.** Other sessions held the Mac, and the owner said this step's test runs lean on CI. No Swift was compiled, no Swift or hub test was run and neither app was built, so CI's run is the first build of this change. The fault was traced in the code and not reproduced. **No test was seen to fail before its change.** Which tests fail on the old code is known by reading only, and is listed below.

**No real B4 server was seen to write an `open` record for a growing reply.** The flag rests on that, and here only fixture peers say it. The check against a published B4 server with a simulated provider (`node Tests/B4Runtime/check-coordinator.mjs`) now asks for the flag on a growing reply and for none on a settled one. It was not run. CI compiles it and does not run it: CI's B4 runtime job runs `npm test` only.

`swift format lint --strict`, `Scripts/docs-index.sh --check`, `Scripts/check_target_dependencies.py`, `git diff --check` and `Scripts/ci_scope.py` were run. The shared fixture makes this change select every CI job, the hub's among them. Neither `ci_scope.py` nor `test-swift.sh` needs a change, by reading: `LiveReplyTests` is a pure test that runs in CI's last ordinary batch with `ConnectionsModelTests` and `MirrorStoreTests`, and the coordinator's tests run in the batch with PostgreSQL.

`git diff --stat` shows no change in `Hub` against `1793ce04`, the commit this was built on.

### CI

Run 53225946133, on `0a76f747` (the whole change, before main was merged in again): the Swift package tests passed, 3838 tests in 357 suites in the largest process and 1098 in 142 in the coordinator's, with `LiveReplyTests`, `AccountManagerTests`, `ProtocolPermissionTests`, `ProtocolOperationTests` and `ConnectionsModelTests` among them. The lint, the B4 runtime job (`npm test`) and both hub jobs passed. The app builds and the iOS layout tests had not finished when this was written. Nothing was built or run on a Mac by hand, no test was seen to fail before its change, and the opt-in check against a published B4 server was not run.

### Which tests fail on the old code, by reading

"Old" is the code just before that part of the change, with the parts above it in place. A test that names a new function does not compile there; what is listed is what would fail without the rule.

**The flag**

- `LiveReplyTests.onlyAProtocolItemThatSaysSoIsLive`: its one live case. The others are guards.
- `ProtocolPermissionTests.anOpenRecordIsLiveOnlyWhileItsOwnTurnGoesOn`: an open record in a running turn and in a waiting one. The ended turns, the other record states, another turn and no turn are guards.
- `AccountManagerTests.protocolApprovalResumesWithOneStreamingReply`: the growing reply has no `live`. That an interrupted record, a record left open by an ended turn and a finished reply have none are guards.
- `AccountManagerTests.stagedProtocolPermissionTestsRecoverAfterRestart`: the reply differs from the shared fixture, which now holds the flag. That the thread has no local turn is a guard.
- Guards: `MirrorStoreTests.protocolMirrorReceivesOnlyPublicPresentation` and the hub's `public_protocol_payloads_round_trip_through_feed_and_snapshot`. The fixture and what they expect changed together.

**The note**

- `ConnectionsModelTests.aGrowingProtocolReplyHasNoPartialNote`: its two live cases. The two that are not live are guards, and so is `DenseTranscriptTests.interruptedProtocolReplyStaysVisibleBeforeTheLastMessage`, which holds the fold.

**Taking the flag back**

- `AccountManagerTests.aProtocolReplyIsNotLiveOnceItsObserverEnds`, by the Run's stream as the app observes and by the thread's: the flag stays after a refusal, after a close, and after a conversation that was closed before it began, and the one `thread.updated` is missing. Guards: an observer that was replaced clears nothing, the text and `partial` stay, the ended conversation is gone, a reread refused at once publishes nothing, and the next read brings the flag back.
- `AccountManagerTests.aProtocolReplyIsNotLiveAfterARestart`: the flag stays after `start()`. That a closing session writes nothing, and that the flag comes back with the next observer, are guards.
- `AccountManagerTests.stagedProtocolPermissionTestsRecoverAfterRestart`: the flag is still there after the restart.
- `AccountManagerTests.aProtocolAnswerLeavesNoReplyLiveAfterItsObserverEnds`: the answer's late image leaves the flag set.

### What changed against the plan

- **The plan was amended first,** for D-430, which was not in the code it was written from. The app's observer now follows Run streams, so the tests cover that path as well as the older one.
- **Its Task 4 was dropped** at the owner's word. It was the design's third case, the reread of a quiet run with no local turn. D-446 says what that costs.
- **After review,** an answer that outlives its observer takes the flag back, and the ended conversation is let go before the event goes out. `endLiveReplies` therefore takes only the thread, where the plan's text also names a conversation. Tests were added for a conversation closed before it began, a record left open by an ended turn and a reread refused at once.
- **The check against a published server looks again for up to 10 seconds** for the settled reply. A receipt can end the turn before the last image is read.
- The failing runs, the run of the whole suite, the hub's tests and the app builds were left out or to CI.

### Not shown

- No live B4 reply was watched, on a real or a simulated provider, and no inference was run.
- Neither app was used by hand. Not tried: a B4 reply as it grows on the Mac and on the iPhone, an approval in the middle of one, a server stopped in the middle of one, the Mac app quit and opened again during one, and a run started by another client.
- The statement that takes the flag back was not run against PostgreSQL before CI.
- The loop of rereads under a refused Run stream was read in the code and not reproduced.
- Nothing was timed. The 30 seconds are the observer's interval in the code.
- No test covers the known limits that D-446 lists.
