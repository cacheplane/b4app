## 2026-12-19: Hosted test hub and Mac beta permission recovery

### Hosted rollout

The signed coordinator from [the Mac beta change](https://github.com/cacheplane/b4app/pull/368) joined the hosted test hub. At minimum 1, catalog discovery refused access before opening a single adapter connection. The first maintenance attempt also refused to change the minimum. The operator task had registered its own serving instance. After restoring the service and preparing a non-serving operator task, we drained test again, raised the minimum with the owner CLI and restored the original service count. Readiness reported minimum and supported protocol 2, current migrations and healthy instances and relay. Production stayed gated.

At minimum 2, the packaged coordinator and a SwiftUI test host used published B4 0.15.12 with a scripted provider. Streaming, Stop, permission recovery across a runtime restart, Allow Once, Deny, Always Allow and a remembered grant passed. After a full restart the conversation continued. Eleven provider requests produced one held tool and three authorized guarded calls. Another account could neither list nor read the first account's thread. After sign-out the three seeded test organizations held zero active device tokens and zero usable enrollment codes.

### Regression checks

An open tool waiting for consent triggered an uncertainty warning before execution. The focused regression reproduced it. After the change a matching pending tool no longer causes that warning. A different namespace, another tool call, an interrupted tool and explicit run uncertainty still do. The permission batch and restart checks also passed.

The new operator entrypoint test failed against the serving template. With the non-serving entrypoint all 32 render and admin shell checks and all 21 mocked ECS module checks passed. The operator task can stay available during a drain without registering a server.

### Installed candidate with a live provider

A private side-by-side installation of the first signed candidate connected to its own signed coordinator. The check drove the coordinator over its local socket with a disposable test hub account, the published 0.15.12 server on loopback and live OpenAI `gpt-5.4-mini`. Three streaming responses completed. The tool waited for approval, ran exactly once, and returned the expected value. Synchronization drained. Restarting the app and coordinator recovered both completed turns without another provider or tool call. This checked the installed processes and projected transcript. Direct interaction with the visible permission card remains a separate UI check.

The check found that a completed call could still display a warning after consent. Both approval and denial leave the old open activity on the permission run and a later completion on the resumed run. The regression covers the ordered pause and matching completion, missing evidence and an unrelated turn. Explicit uncertainty from the run still takes precedence.
