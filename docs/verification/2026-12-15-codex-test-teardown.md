## 2026-12-15: Archiving Codex threads during test teardown

`swift test --filter liveTeardownArchivesOnlyTheCreatedThread` passed both cases. With two threads in the same directory, the fake app-server received one `thread/archive` for the second ID and no `thread/delete`. The throwing case propagated the test error after cleanup.

`B4APP_LIVE_CODEX=1 swift test --filter CodexArchiveLiveTests` passed with codex-cli 0.166.0. The installed app-server persisted synthetic history in a temporary `CODEX_HOME`. After the writer exited, teardown archived the thread through a new server. A third server found its ID only in archived history. This check used no inference. The opt-in suites that call a model were not run for this change.

### 2026-12-16 follow-up for #334

The file approval, question and no-folder tests ran serially against a temporary copy of the fake app-server configured to answer their prompts. Before the change they used three threads and sent no archive requests. After the change the fixture recorded exactly one archive for each of the three native IDs used by `turn/start`, including one for the two approval turns together. No delete request was sent. The isolated installed-CLI check also passed. The three scenarios used no live inference.
