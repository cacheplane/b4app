## 2026-12-21: Hosted Mac beta, signed production refusal and production minimum 2

### Signed Mac beta

The signed Mac app and coordinator built from `efb1530c` used an isolated test account on the test Hub at minimum 2. The [0.15.14 integration merge](https://github.com/cacheplane/b4app/pull/389) changed only tests and documentation. The installed app used a private coordinator socket and the published CLI on loopback. A bridge paced selected live responses from `gpt-5.4-mini` so the tester could interrupt them in the UI.

All 16 provider requests succeeded over 12 turns. The first partial answer grew from sentence 41 to 87 before finishing at 180. Deny executed no tool. A second approval survived an app and coordinator restart. Allow Once prompted again on the next call. Always Allow survived another restart. Three guarded calls ran in total. A held lookup stopped without another model request. The warning cleared at settlement.

The streaming Stops on turns 2, 9 and 11 each produced one applied control, no more recorded characters after the control, and `user_stop`. The server settled 19, 79 and 55 ms after receipt respectively. These intervals exclude client and network delay. The held tool settled after its release. The last two interruptions each allowed another Send on that thread, including a Send 31 seconds after the last Stop. The app synced all changes and signed out.

### Production before activation

The signed production coordinator from `072df75b` joined a separate disposable account on Hub v0.8.0 at minimum 1. Catalog and connection creation both returned `unsupported_capability` before and after restart with zero adapter contacts. The coordinator saved no profile. Both test and production checks ended with zero active device registrations, unrevoked tokens or usable codes for their respective test accounts.

### Production cut

The [Hub release](https://github.com/cacheplane/b4app/actions/runs/50700960994) and the minimum change were separate operations. The fleet consisted of one service with two healthy revision 14 tasks. No other task or scaling target was active. The operator used the serving digest and a non-serving entry point. Only revision 14 was qualified for restoration. Older task definitions must be independently qualified before reuse.

- At 06:14:17 UTC the operator requested zero serving tasks. Both original tasks exited 0. Both logs confirmed a clean HTTP drain, link closure and release of claims, with no shutdown or outstanding-command warnings. No load balancer targets remained and ingress answered 503.
- At 06:16:01 UTC the owner CLI raised the minimum from 1 to 2 and read it back. The change is irreversible. Protocol-1 clients must upgrade before syncing or using relay.
- At 06:16:02 UTC the operator restored the original count and image. Three readiness checks starting at 06:16:32 UTC confirmed current migrations, healthy instances and relay, and minimum 2. By 06:17:22 UTC the operator had stopped and only the two healthy serving tasks remained.

This record covers the hosted prerequisites for [D-340](../decisions/D-340-mac-production-protocol-execution.md). It does not claim a post-activation production conversation or phone execution.
