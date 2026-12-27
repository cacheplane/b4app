## 2026-12-27 (Retired merge groups)

- **D-382 Stop Queue Mac before its next expensive phase once its commit has left both the temporary ref and the queue (amends D-359).** A replacement group can use a different ref and leave the old job waiting for a runner.
  - **Evidence.** On main merge groups only, use one read-only query at each existing checkpoint. Either source still naming the commit keeps the tests running. An unknown ref format, unreadable or partial response, or timeout also keeps the tests running. A retired group fails the worker. No protected result becomes green through this check.
  - **Limits.** No cancellation rights, cross-run writes or changes to required jobs. A running phase finishes. The worker still has to acquire a Mac. The existing B4APP_QUEUE_FULL override disables both checkpoint rules.
