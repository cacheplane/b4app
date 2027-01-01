## 2027-01-01 (numbers from use)

- **D-NNN The app counts broken rules of order while it is used, in a closed list of numbers that stays on the device.** Events can be lost, and a read can be overtaken by newer events, without anything recording it, so nobody could say how often it happens or whether a fix worked. `WorkspaceClient.faults` and `InUseRecorder` now count it per build, on the Mac and the iPhone, and Diagnostics shows the counts under "On this device". This amends no decision. The design is section F1 of `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md` (added by #539); what was and was not checked is in [the gate record](../verification/2027-01-01-fault-counters.md).
  - **The list is closed.** Each counter keeps the meaning below through any change to the code that counts it, so the numbers from before and after a fix compare. One whose meaning changes raises the report's schema, which drops what was stored; a new one reads as absent in an old report and does not.

    | Counter | What one is |
    |---|---|
    | `gaps` | A hole in the events: the first gap at a cursor position, not each event refused after it |
    | `eventsMissed` | Per hole, the event's sequence minus the cursor's, minus 1 |
    | `epochChanges` | The first change of epoch at a cursor position |
    | `repairs` | A signal the desync loop in `observe` takes, counted before the repair starts and never per retry |
    | `readsOvertaken` | A read of the open thread during which one of its item or turn events was applied, between the request and the rows going into the thread |
    | `staleReadsRefused` | A read, not a row, refused as stale. Absent, and "Not measured", until the app can refuse one; then 0 or more |
    | `snapshotsOvertaken` | An `events.snapshot` during which any event was applied, whoever asked for it. Text counts too, so it is an upper bound on snapshots that were wrong |
    | `liveTextCut` | A message of the open thread completed unfinished |
    | `endBursts` | An end that showed paced text still held back at once: how many, their characters in all, and the largest |
    | `reads`, `snapshots`, `turns` | What the counts above are out of. `turns` counts the open thread's `turn.finished` events |

  - **Beside the counts** the report holds its schema, the platform, and for each build its version and number, its flavour, whether it is a Debug build, the day it first counted, and the linker's UUID of the binary. That UUID is the one value that is neither a number nor the name of an enum. It tells two builds of one version apart, and is the same on every device that runs the build. Four builds are kept, of which one Debug; the oldest go first.
  - **Never collected:** text, titles, commands, tool or model names, paths, URLs or the words of an error; the id of a thread, turn, item, account or device, or a hash of one; clock times, which are working hours; typing rhythm; which features are used. D-035 says redaction is not proof that a text holds no secret, so the report has no field for text at all. The reveal's numbers (D-252) stand as they are.
  - **Local only.** The app sends none of it. The README said "There is no telemetry." until #533 rewrote it; that is still true of the app, and the README is not edited here. Any upload needs a new decision. Two ways off the device are the owner's own: a system backup copies an app's preferences, and Universal Clipboard can carry what Diagnostics' Copy puts on the pasteboard to the owner's other devices. Clear forgets everything counted until then.
  - **Where it is kept.** One preferences key, `inUse`, written at most once in 30 s, and as the Mac app quits and the iPhone app goes to the background. A crash can lose the last 30 s. The flavour is part of the build's identity because beta and prod on the iPhone share one bundle id, and so one store.
  - **On in every flavour,** Release and `hosted` included, as the design proposes, since nothing is sent. The owner has not yet answered this and may still refuse it.
  - **A number that decides nothing after two releases is deleted,** with the code that counts it.
