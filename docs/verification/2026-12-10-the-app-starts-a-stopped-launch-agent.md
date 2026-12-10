## 2026-12-10: The app starts a stopped launch agent (D-271)

- **Found.** Two installs of the Local app in a row (main 3148207f, then a branch build) ended with `launch agent: loaded, not running, last exit 0` and the coordinator's pid the app's own. Reproduced from a clean stop: app quit, `coordinator stop`, app opened; the job stayed `not running`, its run count unchanged at 2, and the app hosted the coordinator.
- **Red.** `LauncherTests.aLoadedJobThatIsNotRunningMustBeStarted` failed against a stub returning false (1 issue); it passes with the rule.
- **On the Local app (a build of this branch).** From the same state (job `not running`, runs 2): opening the app gave `launch agent: loaded, running` within 2 s, and the coordinator's pid was the agent's `B4AppCoordinator.app` process. Then `coordinator stop` (runs 3, last exit 0), app quit and opened again: `loaded, running` within 1 s, again the agent's process.
- **Gates.** `swift test` in CI's two processes: 617 tests in 88 suites (`WorkspaceStorageTests`, `CoordinatorTests`) and 1911 tests in 201 suites, all passed. `swift format lint --strict` and `Scripts/docs-index.sh --check` clean; `./Scripts/package.sh` built and signed the app.
- **Not checked.** A Mac signing in with the agent unloaded (that path installs, unchanged); the prod and beta flavours.
