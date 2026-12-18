## 2026-12-17: Device pairing, re-pairing and removal

The [audit](../superpowers/specs/2026-12-17-device-lifecycle-design.md) and [implementation plan](../superpowers/plans/2026-12-17-device-lifecycle.md) received independent review before implementation. The final review added overlapping Mac sheets, endpoint validation, early sign-out and a delayed account change to the regression matrix.

### Local integration

Ran `python3 Scripts/test-import-sync.py` against a disposable loopback hub and PostgreSQL, the Mac coordinator over its socket and the iOS 26.5 Simulator running the phone's real mirror, account and sync libraries. The script uses an operator-enrolled account with no identity. History is synthetic. It does not exercise the system passkey or Apple dialogs.

- The Mac minted a code, the phone redeemed it and both clients agreed on one registration. The phone verified 1,202 imported items, archived the thread and checked two appended items.
- A same-account preview left the second code available. After logout the phone redeemed it. Its ID stayed the same, its revision changed and the Mac confirmed the exact mint. A stale removal failed.
- The Mac removed the renewed registration. The phone lost access and cleared its mirror. Pairing again issued a different ID. All 1,204 items arrived in the same order with the same IDs after both recoveries.
- A second mirror enrolled with the same name. The first phone removed only that registration. The second signed out and the surviving phone still synced a deletion to the Mac.

The first run found that the HTTP identity response guard incorrectly rejected a successful removal (204). The corrected guard checks the endpoint and exact status per operation. The harness waits for process launch in its own Simulator because SpringBoard can wait indefinitely on unrelated first-boot migrations. The full scenario passed again after review.

### Automated checks

- All 640 hub tests passed with PostgreSQL, including migrations, step-up using the test authenticator, same-org and cross-org isolation, racing writers, notification cleanup and single- and multi-instance WebSockets. A pre-existing relay queue timeout test missed its two-second frame deadline under concurrent builds. It passed alone and in the complete four-thread rerun. Cargo formatting and strict Clippy passed.
- The full Swift batches exposed the response-status mistake. A second batch included the new revoked-Mac regression before its fix and a timer-sensitive background task test that read the updated row before observing its error event. The latter passed separately. After the fixes all 117 focused tests passed. Both native Xcode targets built with signing disabled. Strict Swift formatting, the documentation checker and whitespace checks passed.

### Release boundary

No production or beta data was touched. No service was deployed. This is a simulator and loopback gate, with Settings behavior covered by model tests. Physical-device Settings, live Apple and passkey sheets, APNs delivery and a hosted rollout remain release checks. Apply migration 0026 and update all hub instances before shipping clients. Unknown hardware and same-name registrations remain distinct until the user explicitly removes one.
