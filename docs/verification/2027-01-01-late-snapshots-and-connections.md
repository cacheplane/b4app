## 2027-01-01: A late snapshot keeps a connection's status

A snapshot that lands late no longer puts back a connection's old status, name or sign-in state, and no longer drops a connection just added or a check in progress. Decision: [D-442](../decisions/D-442-a-late-snapshot-keeps-connections.md).

**Reproduced first.** `ScriptedTransport` holds the snapshot, emits `connection.changed` and then releases the old answer. Before the change three tests failed: a lost connection read as ready, a check in progress was gone, and a rename and a new connection were undone.

**A review of the change found a fault in it:** the exit of one thread's `claude` process says a status that its connection never had, and the first version kept it over the snapshot's. It is left out now, with a test.

### Run on a Mac, with fixtures and fake runtimes

- On the committed version, 932 tests in 106 suites of `WorkspaceUITests` passed: the model, its connections, sidebar, sign-in, requests, import and the phone's model.
- 558 tests of the phone's mirror, the protocol and the client passed before the review's correction, which touches none of them.
- The late-snapshot tests passed 10 runs out of 10.
- With a part of the fix taken out, the test for that part failed, for each part. One test is a guard on the other side (a snapshot taken after the event wins) and passed both times.

### Not shown

- Neither app was used by hand, and the fault was never seen in use.
- The iPhone layout tests were not run locally.

### After D-441 and D-444 landed

Main's event gaps and repairs (D-441) rewrote the same snapshot code. Merged into it, 799 tests in 58 suites passed, its `EventGapTests` among them. D-444 then rewrote how a thread's items are judged, beside this: 878 tests in 64 suites passed, its `LiveRowsTests` among them. `aConnectionHeardDuringTheRepairStands` no longer shows that the repair holds its events, since a snapshot now keeps them by itself; it stays as a guard.
