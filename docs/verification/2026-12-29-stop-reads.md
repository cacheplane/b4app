## 2026-12-29: Count only Stop's own reads in the protocol coordinator test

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

**Found on the way, and not changed here.** One HTTP 503 to that background read ends it until something else happens on the thread. With the subscription still open, 13 seconds held four reads without the 503 and one with it. A turn whose end was not announced would then stay as running. `refreshQuietTurns` tries again only after `AgentProtocolTransportError.unavailable`.
