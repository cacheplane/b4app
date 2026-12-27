## 2026-12-26 (Mac conversation recovery during a short outage)

- **D-370 Retry a verified conversation's passive reads through a temporary outage.** Amends D-290. A lost stream can leave an otherwise valid owner waiting indefinitely when the replacement thread read or subscription receives HTTP 503.
  - **Scope.** Only the active observer of an established B4 conversation can retry. It checks ownership and reloads the authorized snapshot before subscribing. An initial unverified read, credentials refusal or command gets no automatic retry here. Shutting down the owner cancels the wait.
  - **Bound.** Seven reconnect attempts wait 100, 200, 400, 800, 1,600, 2,000 and 2,000 ms. A 503 can increase a wait with a numeric or HTTP-date `Retry-After`. If the server asks for more than five seconds the observer stops. Verified event progress replenishes the budget. An empty subscription alone cannot do that.
  - **Independent limits.** A stale generation or resync refusal still has three attempts in total. Recovery does not resend the original command. The signed 0.1.3 release predates this change.
