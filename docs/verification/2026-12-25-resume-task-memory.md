## 2026-12-25: Task list memory on session resume

The ordinary resume path only needs the current task list and tool uses that
have no result yet. History display and strict imports still need the snapshot.
Measure the former in isolation with a fresh test process each time.

The synthetic fixture starts with the two task creations from the adapter
task fold tests. Append 10,000 pairs of a Bash use and its successful result,
numbered from zero with IDs `shell0` through `shell9999`. Each result contains
8,192 ASCII x characters. Write one pair at a time so fixture construction
does not itself hold the entire file in memory. Time just the seed read and
take `getrusage(RUSAGE_SELF).ru_maxrss` immediately afterwards. On macOS this
is the process high-water mark in bytes, including the test runner.

### Results

Compare the original reader at d9deba92 with the streaming reader in a debug
build. Both processes ran the same 25-test filter, with two concurrent cases.
The seed file was 85,495,342 bytes. The benchmark is opt-in.

| Reader | Peak process RSS | Process user CPU through sample | Elapsed seed read |
| --- | ---: | ---: | ---: |
| Whole file and history projection | 320,552,960 bytes | 4.37 s | 15.17 s |
| Stream and fold, releasing read buffers | 124,616,704 bytes | 2.47 s | 7.10 s |

These are single observations on a busy Mac. CPU and peak RSS include fixture
generation and any other tests that ran before the sample. The 61% peak reduction
and 43% reduction in user CPU apply to this comparison. A separate task-fold
suite process reached 163,233,792 bytes with the streaming reader. Neither set
establishes an app-wide memory bound. A large individual line, the task list and
pending uses still require memory.

To repeat the comparison, use the same benchmark function on both readers,
including the existing private test helpers. Run from a fresh process each time.

```sh
B4APP_RESUME_BENCHMARK=1 SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=2 \
  swift test -j 2 --filter 'InlineProjectionTests|LeafBlockTests|syntheticResumeMeasurement'
```

The 25 matched tests and the 29 task-fold file tests passed. The latter include
the restart fixture and a regression for long UTF-8 records, CRLF, malformed
rows, a failed update, a pending use, the last unterminated result and invalid
UTF-8. The CRLF case failed with the old reader. No live provider calls.
