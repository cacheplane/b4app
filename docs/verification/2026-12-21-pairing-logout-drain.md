## 2026-12-21: Pairing while logout drains the previous sync

The [failed package job](https://github.com/cacheplane/b4app/actions/runs/50927967036/job/157212899336)
reported one issue in `pairingWhileLogoutDrainsSyncKeepsTheNewToken` after 45.247 seconds.
The test gave logout ten seconds to detach the old sync on the shared main actor.
On expiry the helper recorded an issue and let the caller start pairing anyway.
If the old sync is still attached, pairing can wait for the very batch the test
holds until pairing returns. The CI log cannot establish how long each actor waited.

The fixture now waits for the held batch to start and receive cancellation.
Cancellation happens inside `MirrorSync.stop()`. The test then yields until the
main actor detaches that loop, requires an empty sync slot and checks that the old
session has yet to end. It keeps the batch held through pairing. After logout
finishes, the old secret must be gone and the replacement device, token, signed-in
state and exact sync instance must survive. The device-list test waits for
`onDevices`. Both tests use a two-minute test limit to catch hangs.

- Delaying logout by 11 seconds exposed the old helper returning with the original
  sync attached at 10.039 seconds. Both the accepted merge and the refused-token
  fallback passed with the same delay in 11.466 seconds. Removed the delay.
- Temporarily reading the link after draining sync reproduced replacement token
  loss in both cases. Restored the original runtime source before the full run.
- `swift build -j 6` passed. All 297 tests in 21 mirror suites passed.
  Twenty consecutive runs of the 38 pairing tests passed with both cases each time.
  Strict Swift formatting passed.

This check used an in-memory mirror, fake hub and memory secret store. No hosted
accounts, physical devices or application code changed.
