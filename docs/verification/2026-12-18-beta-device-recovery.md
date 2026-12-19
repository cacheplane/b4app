## 2026-12-18: Beta device recovery and Apple-only reauthentication

### Build and upgrade

Built both 0.1.0 betas at merged main `612645da`. The signed Mac beta passed deep signature verification. The previous installation was archived and the extracted app, CLI and coordinator matched their installed counterparts. The upgrade ran with no work or uploads pending. The installed executables matched the new package. The original account and Mac registration returned, and a local digest comparison of all six threads matched the pre-upgrade history and read markers. The build was signed locally without a new notarization submission.

The iPhone beta and widget passed signing and entitlement checks. Apple validated and processed internal TestFlight build `2612190540` with no errors. Warning 90725 concerns the SDK requirement beginning in April 2027. App Store Connect reported `VALID`, `INTERNAL_ONLY` and `IN_BETA_TESTING`.

### Apple-only coverage

Both existing account sign-in methods were retained. The native and web Apple ceremonies ran against fixtures. No live Apple authorization was requested. Eleven focused Swift tests passed, including Apple confirmation, logout overlapping pairing, rejected session cleanup, the first pull after recovery and reopening Diagnostics.

All 46 local hub Apple tests passed with PostgreSQL and a simulated Apple service. Those 46 tests included two new scenarios covering native confirmation from a phone removing a Mac and web confirmation from a Mac removing a phone. Each account had only Apple sign-in. Each removal required fresh proof, rejected reuse of the grant, disconnected the target on its next authenticated request and left the other same-name device and caller signed in. The temporary database was stopped.

### Isolated signed-package check

The signed beta coordinator and a Simulator built from the same source passed `Scripts/test-import-sync.py --app` with a temporary loopback hub. The phone received 1,202 unique ordered items and then two further items. Both ordinary re-pairing and replacement after revocation restored the 1,204 IDs in order. The test also verified offline draft and pin recovery, preservation of the Mac title, draft clearing and removal of exactly one of two same-name registrations.

### Physical devices

The Mac displayed the new removal warning with the intended phone suffix. It distinguished retained synced history, offline visibility and loss of unsynced changes. Cancellation followed by refresh left both phones registered.

The owner confirmed installing build `2612190540`. B4 in Mirroring showed the four active rows and marked the intended registration as the current phone. The test hub was connected. Diagnostics showed a recent sync with no unreadable rows, pending uploads or refused edits. After the owner approved the Mac passkey prompt, only that registration was revoked. The phone automatically left Diagnostics and displayed the signed-out explanation and scan button. The Mac retained all six histories and both sign-in methods.

The owner scanned a fresh Mac QR code on the physical phone. The pairing sheet had already closed when checked. Both device lists identified the same new phone registration, with exactly three active devices including the untouched older phone and original Mac. The revoked registration stayed retired. The phone had no action to remove itself. Its confirmation preview for a different phone included the offline and unsynced edit warning. Cancelling and refreshing kept all three active devices.

On the first visit after recovery, the iPhone showed a last sync 0.827 seconds after the reported mirror start, at cursor 906. All four active titles returned in order. Showing archived threads revealed one Maple and one Harbor. Maple opened with the earlier replies through FIR and an empty draft. An unsent “RIDGE 42” typed in Mirroring reached the Mac composer. Clearing it on the Mac cleared the still-open phone composer and disabled Send. No message was sent.

Reopening Diagnostics without tapping Refresh showed cursor 914 and a newer sync time, with no unreadable rows, pending uploads or refusals. The Mac report also advanced its sequence on reopen. Both clients returned to four visible threads with archives hidden. The Mac coordinator reported an empty Maple draft, seven turns, fourteen items, no pending sync and the same six-thread history digest as before the upgrade.

The physical run exercised revocation and a subsequent scan. Controlled Swift tests forced the two overlapping logout and pairing sequences. Offline recovery in this run used the Simulator. The [previous physical test](2026-12-18-physical-device-recovery.md) covered offline behavior with both network paths disabled.
