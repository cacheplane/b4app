## 2026-12-29: Count only Stop's own reads, and keep reading a quiet turn through an outage

`protocolCoordinatorRequiresObservationAndReconcilesWithoutResending` failed once in CI, in the case `finishFirst: false`: `Expectation failed: await peer.threadReads == reads`. It says that Stop does not read the thread, and it counted every read.

**Cause.** While a turn runs, the coordinator reads a quiet thread by itself every four seconds (`refreshQuietTurns`), to notice an end it was not told of. On a busy Mac the test took longer than that to get from its first count to its second, so one of those reads was taken for Stop's. The app did nothing wrong.

**Fix, in the test alone.** The peer counts the reads made from inside the Stop call (a task-local value, which the observer's own task does not have). The thread is also readable again only after the check that nothing was rewritten; before, the same read could have come between the two.

| Check | Result |
|---|---|
| The old test with five seconds added before Stop | failed at the same expectation as CI, with one background read |
| The new test with five seconds added before and after Stop | passed, with two background reads and none of Stop's own |
| The new test with a thread read added to Stop | failed: `await peer.stopReads == 0` |
| `WorkspaceStorageTests` and `CoordinatorTests` as CI runs them, on a Mac at a load of about 106 | 1,024 tests pass; this one took 28.6 s, against 20.9 s in the CI run that failed |
| The test by itself, five times after that | 5 of 5 pass |

The case `finishFirst: true` counts reads too and is not open to this: its conversation has had nothing to start the four seconds. The read counts in `ProtocolPermissionTests` and in `verify` are made with no live conversation.

### A quiet turn and an outage (D-402)

Found on the way: one HTTP 503 to that background read ended it. With the subscription still open, 13 seconds held four reads without the 503 and one with it, so a turn whose end was not announced stayed as running.

`aQuietProtocolTurnIsReadAgainAfterAnOutage` ends a turn with no event while the next reads are refused, at an interval of 20 ms:

| What the reads are answered with | Before | Now |
|---|---|---|
| 503, plain, with a storage diagnostic, or with a `Retry-After` of 0.3 s or 6 s | still running after 20 s | completed, and never sooner than the server asked |
| a dropped connection | completed | completed |
| 403 | the reads stop | the reads stop |
| the thread is read, the lookup of the run's result gets three 503s and the thread ten between them | still running after 20 s, with the lookup's three alone | completed |
| the lookup of the result fails for ever | not run | seven lookups, then none |

An independent reading of the change found that failed reads of the thread used up the lookups, that an outage of the agent's read still hid a permission prompt, and that the 403 case could pass with no read made. All three are put right, and `stagedProtocolObservationSaysAnAgentOutageIsOne` holds the second. That case with a live server was not run.
