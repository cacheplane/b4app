## 2026-12-31: The transcript's first counts and growth ratios

D-432. Taken on the branch that adds the counters and their tests, on an Apple M1 Max (10 cores, 32 GB, macOS 26.5, Swift 6.3.3), debug build, on threads made by `TranscriptWorkload`. The counts were read at commit ec6d7b0b, the times at a117407e with a load average of about 4; no product source changed between the two. Both were taken before the branch was rebased onto #537, which changed only `B4Adapter` and `Coordinator` sources, nothing the transcript draws. These are the numbers later steps are compared with. They say nothing about how fast the app is.

### Counts

What one event added to the counts of a thread on screen, in the Mac's column with its card (`TranscriptWorkTests`). Five runs gave the same numbers.

| Event | 4 turns, 20 items | 80 turns, 400 items |
| --- | --- | --- |
| 22 tokens of a reply, until all is shown | 0 projections, 0 cards, 0 parses; 50 block bodies over 51 reveals | 0, 0, 0; 49 block bodies over 51 reveals |
| A tool starts | 1 projection, 1 card, 4 turns laid out, 11 rows | 1, 1, 80 turns, 152 rows |
| Live output is flushed | 1 projection, 1 card, 4 turns laid out, 11 rows | 1, 1, 80 turns, 152 rows |
| A reply in the middle changes | 1 projection, 1 card, 1 parse, 1 block body, 11 rows | 1, 1, 1, 1, 152 rows |
| The second key while a file change waits for approval | 0 projections, 3 diff splits | not run |
| A plan comes up for approval | 1 projection, 1 card, 1 parse, 2 block bodies | not run |

A tool's start and a flush of live output lay out every turn of the thread, and a key splits the waiting change's diff three times. The tests hold both where they are; they do not say either is right.

### Growth

`TranscriptGrowthTimingTests` with `B4APP_TIMING=1`: the thread's CPU time at n and at 16n, the fastest of five rounds. Linear work gives about 16, and the test fails at 64. The times are totals over the repeats.

| Rule | n | Repeats | At n | At 16n | Ratio |
| --- | --- | --- | --- | --- | --- |
| Items, the line's projection | 30 turns | 1 | 1.52 ms | 23.16 ms | 15.2 |
| Items, the card's projection | 30 turns | 1 | 1.45 ms | 22.74 ms | 15.7 |
| Items, the card | 30 turns | 4 | 2.22 ms | 32.18 ms | 14.5 |
| Text, the line's projection | 2,000 characters | 4 | 2.18 ms | 3.76 ms | 1.7 |
| Text, the card's projection | 2,000 characters | 4 | 2.09 ms | 3.68 ms | 1.8 |
| Text, the card | 2,000 characters | 10 | 2.27 ms | 3.85 ms | 1.7 |

Most of the work in the text cases does not depend on the texts' length, so their ratios are far under 16 and would catch only strongly super-linear growth.

### A tick

`StreamingTickTimingTests`, which CI does not run: the main thread's CPU time for one paced tick of a 1,366-character reply, 66 ticks, in a hosted 720 by 480 pt window.

| Turns | Median | 95th percentile | Worst |
| --- | --- | --- | --- |
| 1 | 21.3 ms | 59.0 ms | 82.0 ms |
| 75 | 28.0 ms | 64.8 ms | 91.0 ms |

These are not comparable with the ticks in `2026-11-17-streaming-text-foundation.md`: that test hosted the transcript alone, this one the whole thread with its field and the Mac's card, and its clock was not the main thread's CPU time.

### Broken on purpose

Each fault was planted once, run, and taken out again.

- **A token that writes the thread.** `WorkspaceModel.applyToDetail` added a full stop to the thread's title and assigned `detail` for each token. `aTokenReachesOneBlock` failed at both sizes, with 22 projections and 22 cards for 22 tokens where it wants none. The other five tests of the suite passed, and so did `MarkdownViewTests.aTokenDoesNotRerunTheGrouping`, which has no model and cannot see this.
- **A quadratic projection.** `DenseTranscript.entries` compared every item's id with every other's, ten times over. `itemsGrow` failed for the line (ratio 247.3) and for the card's projection (247.5). It passed for the card itself (14.4), which does not call `entries`, and `textGrows` passed, since the number of items does not change there.

### Not checked

- A Release build: the counters are not in one, and these tests do not run in one.
- An iPhone or an iPad, on hardware or in the Simulator. The phone's transcript is in the growth ratios by its projection only.
- Threads of real sizes and shapes: every thread here is made up.
- The running app's frames.
- The upload of the numbers from CI, until its first run.
