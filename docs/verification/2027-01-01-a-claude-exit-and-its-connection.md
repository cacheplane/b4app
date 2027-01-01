## 2027-01-01: A Claude thread's exit leaves its connection alone

The exit of one Claude thread's process no longer changes its connection's status, sign-in or check in progress in the Mac's window. Decision: [D-445](../decisions/D-445-a-claude-exit-says-nothing-of-its-connection.md).

**Reproduced first.** The fault was known only from reading the code. Before the change both new tests failed: a signed-in and a signed-out connection both became `unknown`, a `connecting` one became `ready`, and its "2 of 3" was gone.

### Run on a Mac, with fixtures and fake runtimes

- 837 tests in 83 suites passed: Claude's adapter, the protocol and client, the connection, attention, sidebar and card models of `WorkspaceUITests`, and the coordinator's sessions (with fake Claude processes that crash), runtime turns, background tasks, usage and relay.
- Each half of the change taken out by itself made a test fail: the adapter's, the sign-in and status; the model's, the check.
- A separate review found no fault in the code, and two wrong statements in D-445, since corrected.

### Not shown

- The app was not used by hand, and the fault was never seen in use.
- The iPhone layout tests were not run locally.
