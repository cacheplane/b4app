## 2027-01-01: A late snapshot keeps a connection's status

A snapshot that lands late no longer puts back a connection's old status, name or sign-in state, and no longer drops a connection just added or a check in progress. Decision: [D-441](../decisions/D-441-a-late-snapshot-keeps-connections.md).

**Reproduced first.** `ScriptedTransport` holds the snapshot, emits `connection.changed` and then releases the old answer. Before the change three tests failed: a lost connection read as ready, a check in progress was gone, and a rename and a new connection were undone.

**A review of the change found a fault in it:** the exit of one thread's `claude` process says a status that its connection never had, and the first version kept it over the snapshot's. It is left out now, with a test.

### Run on a Mac, with fixtures and fake runtimes

RESULTS

### Not shown

- Neither app was used by hand, and the fault was never seen in use.
- The iPhone layout tests were not run locally.
