## 2026-12-11: A running Codex command shows its output as it prints (D-278)

- Red first: with the translator case and the coordinator's write turned off, `commandOutputIsAToolOutputDelta` and `outputPrintedSoFarIsOnTheRunningStep` failed; both pass with them. `theCompletionsOutputStandsOverLateOutput` is a guard and passed both ways.
- Live (codex-cli 0.166.0, `codex app-server` driven by a probe script, an ephemeral thread): a command printing `tick 1..3` two seconds apart sent `item/commandExecution/outputDelta` with `threadId`, `turnId`, `itemId` and a text `delta` for `tick 2` and `tick 3`, two seconds apart, and none for `tick 1`; the `item/completed` `aggregatedOutput` held all three lines. Seen in two runs.
