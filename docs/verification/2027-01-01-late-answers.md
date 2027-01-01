## 2027-01-01: Late reads and snapshots keep what was heard since

A late `thread.read` no longer drops a message that completed while it was out, and a late `events.snapshot` no longer shows a thread as running again. Decision: [D-439](../decisions/D-439-an-answer-says-where-the-stream-was.md).

**Reproduced first.** Both faults were known only from reading the code. `ScriptedTransport` holds an answer, emits events and then releases the old answer. Before the change the message was gone, and the thread's turn and its row went back to running. An older snapshot and an older read also won over newer ones.

**A review of the change found two more**, each now with a test: a deleted thread came back with a late snapshot, and on the phone a late start could empty a finished message.

### Run on a Mac, with fixtures and fake runtimes

- 1,729 tests in 181 suites passed: the phone's mirror, protocol and client tests, the coordinator's sessions, relay, import and hub pull, and the model, sidebar, sign-in and request suites of `WorkspaceUITests`.
- The new model and mirror tests passed 10 runs out of 10.
- With the fixes taken out again, each of the new model and mirror tests that judges one failed. Two are guards on the other side (an answer taken after the event wins) and passed both times.

### Not shown

- `SessionTests.aReadHoldsWhatTheEventsUpToItsPositionSaid` reads over and over while a turn runs, but it also passed with the position read after the rows. The gap is too short for it to catch. That order rests on the code.
- Neither app was used by hand, and neither fault was ever seen in use.
- The iPhone layout tests were not run locally.
