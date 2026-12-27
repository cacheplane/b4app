## 2026-12-26: Report per-command resources and assigned minutes

Before, the CI file had zero per-command CPU and peak-memory records. Ten heavy commands now log a JSON row and write an Actions summary. A local wrapper run over the reporting test emitted 0.33 CPU seconds, 0.47 seconds wall and 20.2 MiB peak RSS. A synthetic command printed its own output and preserved exits 0, 7 and a termination signal (143). The summary omitted arguments.

Replaying the minute-report step on [the main run after #429](https://github.com/cacheplane/b4app/actions/runs/51950460542) gave 102.22 Mac minutes and 7.57 Linux minutes, 109.78 combined before rounding. Independent job timestamp sums were 102.2167 and 7.5667. The synthetic paginated case gave 2.5 minutes including an assigned failure and excluding a cancellation without a runner and a reused job. The reporter itself adds one small Linux job after each attempt.

The job summary shows each measured command. The separate CI runner minutes workflow links back to its source attempt. Use `gh run list --workflow ci-minutes.yml` to find it. The reporting workflow first becomes active on the default branch.
