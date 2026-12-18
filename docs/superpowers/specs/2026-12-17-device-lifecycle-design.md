# Pairing and managing devices

## Audit and choice

A registration belongs to one user at one hub. Two iPhones can have identical names. Two records with the same name and different last-seen times do not establish whether the owner has one phone or two. Inferring identity from names, activity or push tokens could disconnect the wrong phone. Hiding old rows would leave credentials valid. Give people a way to inspect and remove a particular registration from either platform.

- D-096 and D-108 already retain up to eight candidate IDs per hub on the phone. Sign-in, enrollment, switching and merging ask the hub to select the first unrevoked match for this user, tenant and platform. Preserve that contract and restore missing local memory from a surviving signed-in link at launch. A reinstall with no evidence of identity, an evicted candidate or a revoked ID gets a fresh registration. No hardware fingerprint or cross-install tracking.
- D-170 checks a same-account link before prompting. This is a preview, leaves the code available, and must never complete a Mac watch. Preserve merge refusal, explicit account switching, sign-out and account deletion semantics.
- The Mac snapshots IDs before minting. It misses re-enrollment with the same ID and accepts unrelated new phones. The hub already atomically claims a code but also marks withdrawn codes used. A used timestamp alone cannot prove pairing.
- D-044 and D-100 cover self-revocation. Log out ends one session and leaves a reusable registration. Neither lets a user retire another lost registration. Last seen is throttled and can be absent. It is neither online presence nor an authorization check.
- Reuse currently checks revocation only inside a candidate subquery. After a concurrent update the outer write must also check revocation. A confirmation from an old list must never revoke a renewed device.

## Pairing contract

Mint returns an additional random non-credential tracking UUID. Save it with the code hash and record the redeeming device ID in the same transaction as successful iOS redemption. Failed redemption, rollback, withdrawal and same-account checks cannot fill it. A bearer-authenticated status lookup scoped to the minting Mac, user and org returns a name only for that receipt and an unrevoked phone. Preserve the existing D-110 QR fragment. No codes in hub request URLs, tracking requests, watcher state, diagnostics or new logs. Keep the five-minute monotonic watch, final poll and reset/replacement fences. New clients on older hubs can still display and redeem a code. They cannot positively confirm a scan without a receipt. Deploy the hub first.

## Account → Devices

Use the shared native Settings section on Mac and iPhone. Fetch directly when opened and on refresh. Show nonrevoked registrations, a local-device indicator, name, platform, short distinguishing ID and last seen or never. Explain that logged-out registrations can remain. Disable destructive actions on unknown or incompatible data. Preserve existing Log out and Remove this Mac. Never offer remote removal of self.

Confirm the specific other device with identifying details and explain that this ends access, retains synced history and cannot erase offline copies. Use the same D-150/151 step-up as changing identities, including operator recovery and the established exception for operator-only accounts without any identity. A cancelled prompt changes nothing. Keep credentials inside the existing authentication path. Fence responses and pending confirmation across account changes. Refresh after success or a stale confirmation. A failed refresh must not claim the mutation failed or allow blind repeats.

## Hub and clients

Add a registration revision that changes on credential issuance including reuse. Return it and a server-computed current-device flag in the existing list. Older responses are read-only. Require a live signed-in principal, step-up policy, maintenance gate, exact target ID and expected revision for remote revocation. Scope by org and user, refuse self and wrong or missing targets without revealing other accounts. Serialize with re-enrollment and minting by locking and rechecking the active device row. A concurrent mint either commits before withdrawal or fails. Test both orders, including a mint already authenticated while removal commits. A repeat must be harmless. In one transaction invalidate device tokens, pending pairing codes, push registration and existing grants, leaving the device tombstone and all uploaded data. Reuse existing relay closure and multi-instance session notifications. Revocation stops subsequent authorized access, with sign-out on the target's next authorization check. It cannot recall an in-flight notification or erase a remote disk.

Use typed account commands on the Mac through the coordinator account gate. The phone goes through AccountHost and MirrorAccount. No UI network, storage or credential access. No automatic deletion, changes to the owner's beta devices, hosted deployment, migration of history between IDs or new sign-in method.

## Acceptance

Test both returning and unknown installations, same-name and unrelated registrations, same-account checks, expired and reused codes, grant rules, tenant and user separation, stale confirmations, current device, session invalidation, relay/push cleanup, old hubs, cancellation and account changes. Exercise a real loopback hub and PostgreSQL, coordinator socket and iOS Simulator mirror through pairing, logout, re-pair, removal, recovery and transcript sync. Separate fixture, simulator and physical-device evidence. Publish the audit, plan and gate record with the change and merge only on green CI.
