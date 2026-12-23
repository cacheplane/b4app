## 2026-12-22: iPhone beta Agent Protocol relay

The previous internal build (2612221609) mirrored Mac execution but disabled Agent Protocol controls. On the physical phone an incoming approval could show the new transcript under an archived title, and the disabled approval buttons overlapped the warning.

- The isolated iPhone 17 Pro Simulator on iOS 26.5 reproduced the failure. After archiving the selected thread and inserting another with a pending request, tapping its tab failed to show the new title within ten seconds. The same test passed after the pager fix. It also checks the vertical bounds of the disabled Deny button and both captions.
- The focused Swift run passed 50 tests across five suites. Fixtures covered flavour and Hub mismatch, thread ownership, relayed start, send replay, permission batching, stale or missing interrupt targets, cancellation and settlement.
- No Hub, schema, protocol minimum or production activation change. Signed device execution and visible notification delivery require separate live checks on the updated pair. An APNs acceptance alone does not establish that the alert appeared or opened the intended conversation.
