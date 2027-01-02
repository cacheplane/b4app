## 2027-01-01: A moved connection is announced

Decision: [D-451](../decisions/D-451-a-moved-connection-is-announced.md).

**Reproduced first.** An environment created over a managed project's folder moved the stored connection, and no `connection.changed` came within the test's time limit (`aMovedConnectionIsAnnounced`). The test also asks that the row's `updatedAt` moved.

### Run on a Mac, with fixtures and fake runtimes

- Three groups of tests passed with D-450, D-451 and D-452 together: 1,258 (the app's models, the mirror, client, protocol and CLI), 485 (the coordinator's sessions, turns, background tasks, relay and usage) and 432 (managed servers, hub sync, accounts, environments and the store).
- A separate review found no fault in this part. It notes that the event can come just before `environment.changed`, so a window can name an environment for a moment before it has read it.

### Not shown

- The app was not used by hand on either platform. The phone's part follows from the row's new `updatedAt`; it was not reproduced there.
- The iPhone layout tests were not run locally.
