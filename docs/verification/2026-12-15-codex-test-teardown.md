## 2026-12-15: Archiving Codex threads during test teardown

`swift test --filter liveTeardownArchivesOnlyTheCreatedThread` passed both cases. With two threads in the same directory, the fake app-server received one `thread/archive` for the second ID and no `thread/delete`. The throwing case propagated the test error after cleanup.

`B4APP_LIVE_CODEX=1 swift test --filter CodexArchiveLiveTests` passed with codex-cli 0.166.0. The installed app-server persisted synthetic history in a temporary `CODEX_HOME`. After the writer exited, teardown archived the thread through a new server. A third server found its ID only in archived history. This check used no inference. The opt-in suites that call a model were not run for this change.
