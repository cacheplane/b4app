## 2026-12-20: Send while a B4 conversation reconnects

After Stop, a local Mac coordinator paired with the published 0.15.13 CLI lost its observer image for 162 ms. A Send in that interval returned `protocol_invalid`. The passive stream and the server heartbeat both used a 15-second interval.

The B4 observer now tolerates a missed heartbeat and five seconds of jitter. During a disconnect, a caller waits for the same observer to recover or close. The coordinator checks the account, connection and thread again before the command can proceed. Recovery does not resend the command. Snapshot reads and Stop keep their existing deadlines.

- A temporary probe watched the same thread for 34 seconds after stopping a held tool. Before the fix the image disappeared at 29.862 seconds. After the fix the image stayed available.
- The coordinator regression disconnects the peer and submits the same operation during recovery. The old code refused it. The new code returns the original turn and the peer sees only one command.
- The focused suite covers stale proof, permission batches, refused drafts, bounded resubscription and Mac execution gates. The live signed beta walkthrough is a separate check.
