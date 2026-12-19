## 2026-12-18: Physical iPhone revocation, history recovery and offline draft sync

### Installed betas

The signed Mac beta 0.1.0 from `68cebb09` and the physical iPhone running iOS 27.2.1 used the hosted test hub. The phone reported B4 0.1.0. The owner last confirmed internal TestFlight build `2612190010`. The owner handled the passkey, camera scan and network changes on the physical devices. iPhone Mirroring showed B4’s phone UI. These observations precede the fixes below.

### Revocation and replacement

1. Matched “This device” on each client to its registration on the other. The account also had an older phone registration with the same name. There was no active work, and the phone reported zero queued uploads, refused uploads and unreadable rows. The Mac had four active threads and two archived. Maple’s draft was empty.
2. Cancelled removal of the current phone from the Mac and refreshed Devices. The registration remained. Rechecked its suffix, confirmed removal and completed the passkey prompt. Only the selected registration became inactive. With B4 open on the phone, the settings sheet closed and B4 showed its signed-out explanation without manual logout or refresh.
3. The Mac issued a new pairing code and the owner scanned it in B4. After pairing, the phone’s current registration matched a new ID on the Mac. The revoked ID stayed retired. Exactly three registrations were active, comprising the original Mac, the untouched older phone and the replacement phone. This checks replacement after revocation. Ordinary logout and reuse are covered by the [earlier beta check](2026-12-18-device-lifecycle-beta.md).

### History and offline sync

- Before removal and after re-pairing, a comparison on the Mac matched all six threads by identity, title, provider binding, archive, pin and read state, turn IDs, and transcript item IDs, roles and text. The phone showed the same four active titles in order and both archived titles once. Maple was read and Harbor was unread. Maple opened with the earlier exchanges through the latest FIR reply and an empty composer. The phone check sampled the visible transcript.
- With Wi-Fi and cellular data off, the owner entered an unsent draft on archived Maple and confirmed it survived leaving and reopening the thread offline. The Mac draft remained empty. After reconnection the coordinator and both composers showed “Lake 42”. The only change in the history comparison was Harbor’s read marker. The owner confirmed opening Harbor, so that read was retained.
- Clearing the draft on the Mac left an empty composer with Send disabled on reopening Maple in Mirroring. Maple remained archived with seven turns and fourteen items. No message was sent. Show archived was returned to off. A refreshed phone report showed no pending uploads, refusals or unreadable rows.

### Findings and local regression coverage

The removal dialog promised that local copies would survive. On iOS, B4 clears the mirror and queued edits when it processes a rejected session. The revised confirmation distinguishes synced history from unsynced edits and explains that offline data can remain visible. A fixture test verifies that a rejected session clears mirrored history and an unsent edit. The Simulator checks the warning, cancellation and refresh.

On the recovered phone, Diagnostics initially reported “Last sync never”. After reconnection it still showed an older cursor until manual refresh. A fake hub reproduced a 25-second long poll before the first successful pull could be recorded. The mirror now checks the snapshot cursor immediately, then resumes normal polling. Only a successful pull records success. A hosted view test verifies that opening Diagnostics refreshes a cached report. A held response test checks that leaving an account invalidates an outstanding read.

The initial mirror and UI rerun passed 1,511 tests. A preview timing check failed in the first concurrent run and passed both alone and in the rerun. Both device layout tests passed on the iOS 26.5 Simulator. Strict Swift lint, documentation checks and whitespace checks passed. The installed clients were unchanged. Apple-only reauthentication and production deployment remain outside this check.

### Logout and pairing overlap

The first PR run hit two ten-second deadlines while many tests shared the main actor. The sign-out check now revokes during a parked pull and waits for the account’s status callback. The pairing test waits for the old session’s logout call before scanning. Only the held fixture calls use a longer guard. The app’s logout timeout remains ten seconds.

A separate fixture held a batch callback open, started logout and paired again before that callback returned. Before the fix, the replacement registration remained visible but its credential was gone. Logout had read the current link after waiting for the previous loop. It now captures the departing link first, releases only that loop and checks the account generation immediately before clearing the mirror. The test verifies that the old credential is gone and the new link, credential and sync survive. This overlap was exercised with in-memory accounts and a fake hub.

The preview timing failure recurred in a combined local UI run. CI now runs the session browser tests in the existing discovery group, away from unrelated UI rendering work. The preview deadline is unchanged. Locally the final split passed all 57 discovery tests and all 1,485 remaining mirror and UI tests, including both overlap cases and automatic sign-out.
