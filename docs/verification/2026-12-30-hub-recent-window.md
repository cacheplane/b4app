## 2026-12-30: Hub recent window, live gate not yet run

**Partly run on the test hub on 2027-01-01,** with a Mac and no iPhone: the hub's side of steps 1, 3, 4 and 5, recorded in [the run sheet](2026-12-31-hub-test-gate-run-sheet.md#the-second-sitting-2027-01-01-utc-with-the-mac). What the phone shows has not been seen. The recent window ([D-426](../decisions/D-426-hub-recent-window.md)) is covered by fixture tests only. No history entitlement is set anywhere.

Run the gate on the test hub first, then on production when the owner approves. Fill in the result, date, hub digest and app builds for each step.

### Setup

1. Before the deploy, note `elapsed_ms` on the `POST /v1/changes` lines in the hub log during a streaming reply.
2. Deploy the hub with migration `0028` in a quiet window ([runbook 14](../../Infra/README.md#14-entitlements-usage-the-storage-ceiling-and-the-recent-window)). The migration measures no transcript; the first recompute fills the sizes. Run `b4hub window recompute` for every organisation and see it exit 0 with no `failed` line before any history entitlement is set.
3. Update the Mac and the iPhone. Sign both in to a test account that has a pinned thread, several recent ones, and several last active before the limit to be used, one of them imported (no turns). Every thread opens on the phone with the Mac asleep.
4. `b4hub window show --org <slug> --user <username>` prints both limits as unlimited and `threads withheld 0`.

### Steps

| # | Do | Expect | Test hub | Production |
| --- | --- | --- | --- | --- |
| 1 | `b4hub entitlements assign` a small `history.servedDays` and `history.servedBytes` to the test user, then `b4hub window recompute --org <slug>`. Let the phone sync, then put the Mac to sleep | `window show` counts the threads outside the window as withheld. On the phone every thread is still listed in the same order; those inside the window open; the others say that their history is on that Mac. None says "No messages yet" | Hub side passes: the thread outside a `history.servedBytes` limit was counted as withheld. Phone not run | Not run |
| 2 | Wake the Mac and open an older thread on the phone, one longer than a page (196,608 bytes) | The end of the conversation shows first, and older pages load as the reader reaches the top. After the thread is closed and the Mac sleeps, the notice is back: nothing was kept | Not run | Not run |
| 3 | Send a message in an older thread that fits the size | `window show --thread <id>` says `served`, and the whole transcript opens on the phone with the Mac asleep | Hub side passes: `served` after the message, with no recompute. Phone not run | Not run |
| 4 | Pin another older thread that fits, then one that does not | The first comes back as in step 3. The second stays pinned and on the Mac: `withheld: does not fit the size` | Hub side passes: the pinned thread that fits is served, the other stays pinned and reads `withheld: does not fit the size`. Phone not run | Not run |
| 5 | `b4hub entitlements remove` both assignments, then `window recompute` | `threads withheld 0`, and every transcript opens on the phone with the Mac asleep | Hub side passes: `threads withheld 0`. Phone not run | Not run |
| 6 | Stream a long reply with the window set, and compare `elapsed_ms` with the setup's | Not measurably worse | Not run | Not run |

### Measurements to take

None has been taken.

- The migration: `SELECT execution_time / 1e9 FROM _sqlx_migrations WHERE version = 28`, in seconds, its waits for locks included. It builds one index on `displayItems` and measures no transcript.
- The first recompute, which does: the time from the new instance's start to the last `corrected a thread's transcript bytes` line.
- How long `b4hub window recompute --org <slug>` takes on the largest organisation. Pushes to it wait that long, once per instance on every deploy.
- The size of `runtimeRequests.payload` and `backgroundTasks.details` against `displayItems` for one account. They are always served; if they are a large share, the window limits less than it seems.
- Transcript bytes per account, from which to choose the limits. The 30 days and 1 GiB in the design are placeholders.

### Afterwards

Remove the test account's assignments, archive the threads the run created (`Scripts/archive-test-threads.py`), and set no default. Production gets one only when the owner says so.
