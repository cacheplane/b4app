## 2027-01-01: Late answers about managed servers

Decision: [D-452](../decisions/D-452-servers-judged-by-when-they-were-heard.md).

**Reproduced first**, before any change, in `ServerListModelTests` and `LocalServerTests.aStopIsAnnounced`:

- a late list stopped a started server, dropped an added project, and brought back a removed one, also one that had not been shown yet;
- a list that failed emptied the projects;
- a late answer to Start hid a later stop;
- a stop asked for by another client was never announced.

### Run on a Mac, with fixtures and fake runtimes

- Three groups of tests passed with D-450, D-451 and D-452 together: 1,258 (the app's models, the mirror, client, protocol and CLI), 485 (the coordinator's sessions, turns, background tasks, relay and usage) and 432 (managed servers, hub sync, accounts, environments and the store).
- A separate review of the first version found the project not shown yet and the unannounced stop, both since fixed, and no fault brought in.

### Not shown

- The app was not used by hand, and none of this was seen in use.
- The iPhone layout tests were not run locally. The phone lists no managed servers.
