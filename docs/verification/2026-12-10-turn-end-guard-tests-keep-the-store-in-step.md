## 2026-12-10: The turn-end guard tests keep the store in step

- **Found.** CI run 48645244577 (PR #248): `TurnEndGuardTests.aTurnEndingDoesNotClearAnotherTurnThatIsRunning` timed out after 83 s "waiting for C seen". It passed 5 of 5 locally in about 13 ms.
- **Cause.** Every turn event also refetches the open thread after `refetchDelay` (200 ms), and a refetch replaces the thread's turns with what the store reads. The scripted store held only turn A, so a refetch that landed after turn C's event removed C before the wait looked for it; on a slow runner the check ran after the refetch. A test flaw: the coordinator's `thread.read` holds every turn it has published.
- **Reproduced.** With `refetchDelay` set to zero, the old test failed 5 of 10 runs. The suite's `aTurnEndingKeepsTheLiveTextOfAnotherRunningTurn` had the same flaw ("waiting for B seen") and then failed in most runs.
- **Fixed.** The suite's tests store each turn where a refetch reads it before sending its event (`send(_:_:on:stored:)`), and keep `refetchDelay` at zero so no check can pass only by running before a refetch. The suite passed 15 of 15 runs.
- **Gates.** `swift test` without `WorkspaceStorageTests` and `CoordinatorTests` (only a WorkspaceUI test file changed): 1911 tests in 201 suites passed. `swift format lint --strict` clean.
- **Not done.** The two other tests seen failing under load (`TranscriptScrollTests.openingATurnLeavesItsLineWhereItWas`, `UsageTests.codexCheckStoresUsage`).

- The same PR's first CI run failed in `RecordingLifecycleTests.finishAuditsTheThreadBeforeReturningARecording`, which waited only 100 ms for the client's fifth request (`sent.count → 4`). It now waits with the helper's default timeout, which returns as soon as the request arrives; the suite passed locally.
