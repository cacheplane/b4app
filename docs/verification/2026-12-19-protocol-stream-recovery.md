## 2026-12-19: Recover quiet Agent Protocol conversations and pending permission decisions

### Why the Mac needs recovery

The installed Mac beta walkthrough used a test account, a local 0.15.12 agent and a live provider. After one unavailable Stop, the server had completed a 13,927-character answer while the coordinator held 312 characters and still showed Running. Restarting and opening the conversation recovered the answer. Two other text replies completed after the runtime applied Stop. Those runs motivated [the server fix](https://github.com/cacheplane/b4run/pull/1178).

### Coordinator fixtures

A closed subscription must reopen under the same account and thread. A separate missing terminal event leaves the subscription open. The coordinator checks for an updated snapshot after four seconds without progress on an active turn, then reconciles the receipt. The test checks the final text, the true completion outcome and exactly one start and one Stop. A completed run can win the cancellation race.

The permission fixture covers the interval between answering and receiving the tool result. Only the matching permission pause on the immediate predecessor is exempt during resume. A new uncertain execution, a different predecessor and explicit run uncertainty still warn.

### Integration boundary

An isolated loopback run paired the Swift coordinator with the local server build from [b4run #1178](https://github.com/cacheplane/b4run/pull/1178). A temporary extension to the provider fixture stopped a reply after partial text and completed a follow-up on the same thread. It observed eight provider requests across the extended scenario, one held lookup and one allowed tool execution. The provider was simulated. The published dependency pin remains at 0.15.12.

Repeat the signed beta walkthrough with a live provider after the server fix ships. Production and phone execution remain gated.
