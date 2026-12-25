## 2026-12-25 — Socket writer registration at startup

The [main run](https://github.com/cacheplane/b4app/actions/runs/51821594254/job/160218661044)
and [release queue](https://github.com/cacheplane/b4app/actions/runs/51828711571/job/160232345499)
missed the one-second registration window in
`aFinishedReaderReleasesTheWriterWaiter`. The test took 96 and 90 seconds respectively.
Both checks of the returned writer succeeded.

A local 1.2-second delay before the first observation reproduced the failure even
with a pending waiter. Starting the task immediately on the box's executor passed
with the same delay. After removing the delay, ten isolated repetitions passed.
The test still checks that the waiter suspended, that finishing released it with
no writer and that a subsequent wait returned no writer.
