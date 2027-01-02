## 2027-01-01: Sign-ins left open, and checks that overwrote them

Decision: [D-450](../decisions/D-450-a-sign-in-outlives-no-coordinator.md).

**Reproduced first**, in the coordinator with fake runtimes, before any change:

- A Codex sign-in started over the socket, and a Claude connection stored as signing in, were both still `authenticating` after the coordinator started again.
- With a sign-in that completed during a check, every later try, and the end of a check that failed, still said `authenticating`.
- A check that answered "required" replaced a sign-in completed while it ran, in the store, the answer and the event.

The failed check is a fixture's: neither Codex's nor Claude's adapter throws from a check today, and nothing cancels one. The other two can happen with them.

### Run on a Mac, with fixtures and fake runtimes

- Three groups of tests passed with D-450, D-451 and D-452 together: 1,258 (the app's models, the mirror, client, protocol and CLI), 485 (the coordinator's sessions, turns, background tasks, relay and usage) and 432 (managed servers, hub sync, accounts, environments and the store).
- A separate review of the first version found the overwritten sign-in, since fixed, and no fault brought in.

### Not shown

- No real Codex or Claude Code sign-in was interrupted, and the app was not used by hand.
- The iPhone layout tests were not run locally.
