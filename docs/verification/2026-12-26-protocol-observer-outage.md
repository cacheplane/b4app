## 2026-12-26: Passive recovery after a temporary service outage

### Released Mac 0.1.3

The signed production coordinator from `2378dd39` joined a disposable Hub
account and ran a conversation on a separate authenticated HTTPS endpoint.
The service used the published 0.15.16 packages from the Mac integration lock
and live GPT-6 Luna responses. A test wrapper paced long replies and closed
the event stream. With the service available the coordinator subscribed
again, kept the prefix, and stopped the same run. Restarting the service and
coordinator preserved the interrupted reply.

With the same cut followed by 4.5 seconds of HTTP 503 and `Retry-After: 1`,
the first recovery request failed. At six seconds the coordinator still had
the 50-character prefix and no new subscription. A normal thread open
restored the reply. Stop settled the original run and the transcript survived
restart. The harness used cached thread reads until the deliberate open.

A second deployment reproduced this on the signed local build of the same
revision with a loopback Hub. The request 24 ms after the cut received 503.
The prefix stayed at 59 characters for about 14 seconds. Opening the thread
resumed the stream. Stop retained 2,316 characters, with one admission and
one provider request for that prompt. Neither run measured GUI refresh.

### Separate transport checks

The release-tag Node and Swift probes passed authenticated HTTPS and WSS,
including refusal without a valid bearer, missed-event replay after HTTP
settlement and reopening an interrupted turn. In six additional WSS trials
the server closed the socket mid-reply. After two seconds offline the client
sent Stop over HTTPS. Reconnecting twice from the saved cursor returned the
same 385 missed events across the six trials. The reconstructed partial
matched storage in each case. All six interrupted runs retained their IDs,
generation and messages across a service restart.

### Patched coordinator

A private copy of the local 0.1.3 app ran the patched debug coordinator
built from the worktree based on `c0a19875`. Both bundles were signed with
Developer ID and verified against the original local entitlements. This
check used the same remote endpoint as the local baseline and a fresh
loopback account and conversation per trial. It did not replace either
published archive or exercise a graphical client.

The first trial resubscribed after 5.141 seconds. The next trial observed
a refreshed snapshot before a subscription was visible at the server and
then opened the thread, so it could not establish passive resubscription.
The two further trials required a server-confirmed subscription followed
by at least 50 additional characters, using only cached reads throughout.

| Trial | 503 times after stream cut (ms) | Resubscription | Stop to terminal | Retained |
| --- | --- | --- | --- | --- |
| First strict repeat | 20, 1,219, 2,425, 3,596 | 5.035 s | 653 ms | 804 characters |
| Second strict repeat | 280, 1,550, 2,758, 3,975 | 5.972 s | 988 ms | 1,067 characters |

Each strict repeat retained its prefix, made one command and one provider
request for the interrupted prompt, aborted inference and preserved the
ordered messages and cancellation across coordinator restart. Each
account synced and signed out. The temporary service credentials were
retired, Railway accepted project deletion and the endpoint returned 404.

### Regression coverage

The transport and retry-policy tests passed alongside the account tests
(44 plus 11, then 55 together). The linked-account fixture disconnects a
running turn, rejects the replacement snapshot and resubscription, then
checks the same owner and a single command. Closing during a later retry
wait cancels the observer without another read. The existing stale-proof,
credential, approval and three-attempt resync checks passed.

```sh
Scripts/test-swift.sh --filter 'AgentProtocolTransportTests|ProtocolOperationTests|AccountManagerTests/.*[Pp]rotocol'
```

The next distribution build still needs the same live check. Phone, push
and TestFlight verification remain deferred.
