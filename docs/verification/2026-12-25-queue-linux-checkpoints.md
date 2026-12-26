## 2026-12-25: Early stop on a failed Linux gate

Replay the attempt 1 jobs of [51871939825](https://github.com/cacheplane/b4app/actions/runs/51871939825)
using only jobs complete by the start of Build, Install XcodeGen and
Begin iOS Simulator boot. The Hub gate failed at 00:38:27 UTC. At 00:38:42
the first checkpoint would stop a Mac that ran from 00:37:57 to 01:55:08.
Of 77m 11s observed, 76m 26s followed that check. This upper bound excludes
lookup and cleanup overhead. The subsequent layout failure would be hidden.

The same replay continued on groups 51879514488, 51879516804 and 51879773299.
The script tests cover stale identities, unconfirmed outcomes and API errors.
Only a hosted merge group can exercise the injected token and runner timing.
