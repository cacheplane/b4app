## 2026-12-18: Local Mac Agent Protocol execution

[Decision D-325](../decisions/D-325-local-protocol-execution.md) limits execution to the local Mac app and its coordinator. Beta, production and phone execution stay disabled.

- Focused Swift tests cover flavour and bundle mismatches, owned profiles, managed project selection, stale proofs, relay refusal, permission batching and recovery.
- The [coordinator check](../../Tests/B4Runtime/README.md#coordinator-qualification) passed with published 0.15.10 and 0.15.11 on loopback. A simulated account and local helper identity drive the real coordinator, PostgreSQL and B4 server. A scripted provider makes the partial reply, final transcript, repeat operation after reopening, held tool interruption and permission decisions reproducible. Six provider calls, one held lookup, one approved guarded call and zero denied calls.
- A separate Swift adapter run against authenticated published 0.15.11 on loopback rejected anonymous thread search and passed live streaming, interruption and reopening with `gpt-5.4-mini`. The server settled the interrupted turn with no pending requests.
- The coordinator check exercises service recovery. Signed app interaction with a real local account and physical phone acceptance remain separate. No hub minimum, deployment or distribution change.
