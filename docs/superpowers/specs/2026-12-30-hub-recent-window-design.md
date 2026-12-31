# Hub recent window

Date: 2026-12-30. Owner: Brian Love. Status: draft for the owner's approval.

This is the second of the projects that take the hub from "it works for the owner" to "ready for the first people who sign in". It enforces the two history entitlements that project 1 defined and stored (`docs/superpowers/specs/2026-12-30-hub-entitlements-and-metering-design.md`, pull request 526). It is written on top of that branch and cannot merge before it.

## Intent

The hub keeps every thread forever. An account without a larger entitlement should have only its recent threads on its iPhone. Older threads stay in the list and are read from the Mac, which holds everything.

The owner's reason: restrict access without a paid plan, and never lose data. Later restrictions (search, other features) may follow the same pattern; retention never changes.

## What the owner decided (2026-12-30)

- "The hub keeps recent threads, older ones stay on the Mac." Older threads are "listed, opened from my Mac".
- Recent is 30 days of activity, pinned threads exempt, up to a size.
- Tapping an older thread on the iPhone **loads its transcript live from the Mac** through the relay. Nothing loaded that way is kept on the phone.
- **The phone drops a transcript** when its thread leaves the window. The window is a limit on what a phone holds, not only on what the hub sends from now on.
- **Pinned threads count against the size.** They are exempt from the days, not from the budget. Pinned threads are served first, then recent ones newest first.
- **A thread is on the phone whole or not at all.** Nothing is cut mid-thread.
- **No support for older builds.** The only devices in the field are the owner's. Breaking changes are allowed.
- **No new protocol version.** The window ships on client protocol 2; the hub and the apps are built together.
- **The hub keeps the list of served threads** (approach A below).

## Goals

1. With `history.servedDays` or `history.servedBytes` set, a phone holds transcripts only for the threads inside the window, however long it has been syncing.
2. Every thread stays in the phone's list with its title, date, order, pin and unread state, inside the window or not.
3. An older thread opened on the phone shows its transcript from the Mac when the Mac is online, and says where the history is when it is not.
4. A thread that becomes recent again, or is pinned and fits, gets its transcript on the phone without the user doing anything.
5. A hub with neither entitlement set behaves exactly as it does today.
6. The operator can see what an account is being served and why.

## Non-goals

- Restricting search, or any feature other than which transcripts a phone holds.
- A window on the Mac. The Mac holds everything locally and is the source.
- Restoring threads onto a new Mac from the hub. One Mac per user is still assumed (`docs/milestones.md`).
- Any plan, billing or upgrade screen. An older thread explains where its history is; it does not sell anything.
- Changing what is stored, metered, or refused at the ceiling. Project 1 is untouched.
- A web client. None reads threads today.

## Anti-goals

- Deleting or truncating anything on the hub. The window withholds; it never removes (D-089, D-424).
- A thread that vanishes from the list. Being outside the window changes how a thread opens, never whether it is listed.
- "No messages yet" on a thread that has messages. A withheld transcript must never look like an empty thread.
- A phone that keeps a transcript it is no longer entitled to, or one that never receives a transcript it is entitled to. Both directions must converge without a reinstall.
- A thread at the edge of the budget flipping in and out on successive pushes, each flip costing the phone a delete and a refetch.
- History loaded from the Mac being written to the phone's store, the hub's database, or any log.
- A limit that applies on a hub whose operator set none.

## Constraints

- Everything in project 1's Constraints section still holds: one image for cloud and self-hosting, frozen forward-only migrations, forced row-level security on every tenant table, two hub tasks in production, `lock_org` serialising pushes, `ORG_TABLES` kept by hand.
- The phone reads threads only from its local mirror (`Sources/WorkspaceMirror`). Opening a thread fetches nothing today.
- Two read paths fill the mirror: the change feed (`GET /v1/changes`, per-column changes carrying a table and a row id, not a thread id) and the snapshot (`GET /v1/snapshot`, one unpaged document). Both must apply the window.
- The feed is pruned after 30 days by receipt time. That is independent of the window, which is by thread activity.
- The phone's cursor only moves forward. A change it was not sent is never sent later by the feed.
- "Last activity" is not a hub column. The apps compute it as the newest of the thread's `createdAt`, its latest turn's `updatedAt` and its latest request's `updatedAt`, and never the thread's own `updatedAt`, which moves on renames and pins (`Sources/WorkspaceProtocol/Attention.swift`). The hub must use the same definition. These columns are text on the hub.
- The relay (`b4hub-core/src/relay.rs`, D-054) has an allowlist of methods on both hub and Mac, a host frame limit of 256 KiB, a client frame limit of 64 KiB, and a 15 s reply wait. No method reads history. Relay data is never written to the mirror.
- The Mac truncates `displayItems.payload` and `runtimeRequests.payload` above 1 MiB before syncing (`Sources/Coordinator/HubSync/SyncFilter.swift`). Its local copies can be larger.
- The hub's push badges are computed from turns and requests (`b4hub-db/src/push.rs`).

## Approaches

Decided by the owner on 2026-12-30.

| | Approach | Trade-off |
| --- | --- | --- |
| A (chosen) | The hub keeps, per user, which threads are served, and tells the phone when a thread enters or leaves | The most hub work; the limit is enforced where the entitlement lives, and ordinary sync stays as fast as today |
| B | The feed carries no transcripts; the phone fetches each thread's transcript from an endpoint the hub guards | A simpler feed; new messages in a recent thread no longer arrive through sync, so the common case gets slower and chattier |
| C | The Mac marks each thread served or not and the hub filters on the mark | The least hub work; the client being restricted enforces the restriction, and nothing ages out while the Mac is off |

Loading older threads from the Mac has one sensible shape under any of them: a read-only relay method that pages through a transcript.

## Design

### What is withheld

The transcript of a thread is its `displayItems` rows. Those are what the window withholds and what `history.servedBytes` counts.

Everything else is always served: the thread row, its turns, runtime requests, background tasks and draft, and every table not tied to a thread. This is my call. Turns and requests are what the list's date, order, unread state and the hub's badges are computed from, so those stay right.

Two things in the phone's list are read from transcript rows today and need handling:

- **"Has messages".** A thread with no turns (an imported one) is labelled "No messages yet" unless the mirror holds a transcript row for it (`hasMessagesWithoutTurn`, `MirrorStore.swift`). The state the hub sends for a withheld thread therefore carries whether the thread has a transcript, and the phone uses that instead of looking in the mirror.
- **Plan progress.** The list reads a working thread's plan progress from its transcript (`planProgress`, `MirrorStore.swift`). A withheld thread shows none. This is my call: a working thread is the most recently active one and is withheld only when it cannot fit the budget at all, and keeping its progress would need an exception to "whole or not at all". The builder should measure `runtimeRequests.payload` and `backgroundTasks.details` on the test hub; if they are a large share of what a phone holds, say so before building rather than widening the window's scope silently.

The window applies to every device's pulls and snapshots, not only phones. The Mac already ignores transcript rows written by a Mac (`RemoteApply.swift`), so nothing changes for it, and "served" stays one fact per user instead of one per device. This is my call.

### Which threads are served

For each user the hub keeps two numbers per thread, current as of the last push: its last activity, by the apps' definition, and its transcript bytes, by project 1's size function over the thread's `displayItems` rows that are not deleted.

"Not deleted" means neither the hub's `deleted_at` nor the user's `userDeletedAt` is set. A user-deleted thread is still synced today and only hidden from the list; its transcript has no reason to take budget.

Last activity follows the mirror's own query exactly (`MirrorStore.swift`): the latest turn is the one with the greatest `createdAt`, then `id`; activity is the newest of the thread's `createdAt`, that turn's `updatedAt`, and the greatest request `updatedAt`, compared as the text they are. It is not the greatest turn `updatedAt`.

A thread is a **candidate** if it is not deleted and either it is pinned or its last activity is within `history.servedDays`. Archived threads follow the same rule as any other.

Candidates are taken in order: pinned threads, most recent activity first, then the rest, most recent activity first. Each is served if its transcript fits in what remains of `history.servedBytes`. A thread that does not fit is passed over and the next is tried, so one very large thread cannot keep every smaller thread behind it off the phone. This is my call; the alternative (stop at the first that does not fit) is simpler to state but lets one thread empty the phone.

An unlimited `servedDays` makes every thread a candidate. An unlimited `servedBytes` serves every candidate. With both unlimited every thread is served, which is today's behaviour.

A thread larger than the whole budget is never served and always loads from the Mac.

**Stability.** The rule is a pure function of the inputs: the same threads, sizes, pins and clock always give the same set, so nothing changes between pushes unless an input crosses a threshold. It keeps no memory of the previous set. That is deliberate (amended 2026-12-30 during the build): a rule that preferred already-served threads would keep older threads on the phone ahead of a newly pinned or newly active one, against the owner's order of pinned first, then newest first. The cost is that when a newer thread grows, a thread in the middle of the order can be withdrawn and a smaller, older one served in its place. Each such change costs the phone one delete or one refetch, once per threshold crossed.

### When the set is decided

- **In a push**, inside the transaction and under the organisation lock it already holds, when the batch changed any input: a transcript row, a turn, a request, a pin, a deletion.
- **Daily**, in the maintenance loop beside project 1's recount, for threads that simply age out. A thread can therefore stay on the phone up to a day past its 30 days. The same pass recomputes the two per-thread numbers from the tables and logs drift, as the recount does.
- **On demand**, by an operator command, for one organisation or all. Changing an assignment or a default does not recompute by itself; the next push or daily pass does, and the operator command does it at once. This goes in the runbook.

The push-time decision must be cheap: it runs on a path that fires every 250 ms while a reply streams. It reads the per-thread numbers, never the transcripts.

### Telling the phone

The phone learns a thread's state from the same two paths as everything else, in order with the other changes.

- **No state means served.** The hub records and sends a thread's state only once it has been withheld. An unlimited hub sends nothing new, and a thread the phone has never heard a state for is treated as today.
- **Withdrawn.** When a thread leaves the set, the feed carries an entry saying so. The phone removes that thread's transcript rows from its mirror. This is a local removal: it must not produce an outbox change, and it must not be confused with the user deleting anything.
- **Available.** When a thread enters or re-enters the set, the feed carries an entry saying so. The phone fetches that thread's transcript from a new endpoint and writes it to the mirror.
- **Filtering.** Feed changes to `displayItems` rows of a thread that is not served at the time of the pull are left out of the page. The page's cursor still advances past them. Changes to served threads flow as today.
- **Snapshot.** It leaves out the `displayItems` rows of threads that are not served and includes every thread's current state, so a phone rebuilt from a snapshot ends in the same place as one that followed the feed.

How the state travels is left to the builder within these rules. My suggestion is a twelfth, hub-written table of one row per withheld-or-restored thread, whose changes ride the feed as ordinary inserts and updates and whose rows appear in the snapshot. Two existing facts the builder must handle:

- `changes.device_id` is not nullable and feed entries are unique per device and device sequence, so hub-written entries need a rule.
- The Mac treats a change from a device it does not know, on a table the phone may write, as coming from another Mac after refreshing its device list (`HubPull.swift`). Hub-written entries must therefore stay in a table of their own and never touch a phone-writable one. The Mac ignores that table.

A pull must read the served set and the page consistently, so that a page never contains transcript changes for a thread together with a stale state for it. Pulls and snapshots already run in a repeatable-read, read-only transaction (`b4hub-db/src/tenant.rs`); reading the served set inside it is enough.

### The transcript endpoint

A new authenticated read returns one thread's transcript: its non-deleted `displayItems` rows, in the same row shape the snapshot uses for that table, paged within the existing page limits.

- It is refused, with its own error code, for a thread that is not served. A missing thread is `not_found`.
- The phone's result must converge with feed changes for the same thread that arrive before, during or after the fetch. Transcript rows have no column clocks: the mirror applies their inserts and updates in arrival order, and an update to a row it does not hold does nothing (`MirrorApply.swift`). Convergence therefore comes from order. The phone fetches after it has applied the available entry and then carries on through the feed, which re-applies anything newer. A fetched row may briefly show an older payload until the feed catches up; it must never end older. The builder proves this with a test.
- If the fetch fails or is interrupted, the phone owes it and retries, as it already owes a snapshot (`snapshotOwed` in `MirrorAccount.swift`). A thread whose state is available but whose transcript has not arrived shows that it is loading, not that it is empty.

### On the phone

Three states for a thread, where today there is one:

```
Served              opens from the mirror, as today
Available, loading  "Loading history…" until the fetch lands
On your Mac         loads through the relay when opened
```

An "On your Mac" thread, opened:

```
Mac online          transcript appears a page at a time, newest first
Mac offline         "This thread's history is on <Mac name>.
                     It will load when that Mac is online."
```

- The list shows older threads like any other. Whether they carry a mark is left to the builder, following the existing list; the mark, if any, must not read as an error.
- The composer works in an older thread exactly as in a recent one, subject to the existing Mac-presence rules (D-056, D-079). Sending a turn makes the thread active, which makes it recent, which brings its transcript to the phone.
- Pinning an older thread makes it a candidate. If it fits, it becomes available. If it does not, it stays pinned and stays on the Mac.
- History loaded through the relay lives in memory for as long as the thread is open and is discarded when it closes. Live events for a watched thread arrive as they do today.
- Wording is left to the builder, in the existing voice of the presence notices.

### Loading from the Mac

A new relay method, read-only, added to the allowlist on the hub and the Mac. The phone asks for a page of a thread's transcript before a position; the Mac reads its own database and replies with the items and the position to continue from, or the end. The hub routes it to the thread's owning Mac as it routes every other command, and stores nothing.

- Pages are newest first, so the end of the conversation shows first.
- The Mac applies the same truncation to each item that it applies when syncing, so the phone never receives through the relay what it could not have received through sync.
- A truncated item can still be 1 MiB, above the 256 KiB host frame. The builder either raises the host frame limit for this method's replies or splits an item across frames. An item is never dropped silently.
- The hub limits how often one link may call it. The value is the builder's.
- It is available whatever the account's entitlements. Reading your own history from your own Mac is the point of the design, not a way around it.

### Protocol

There is no new protocol version. The owner's direction (2026-12-30): stay on client protocol 2, breaking changes included, because the hub and both apps are built and released together and the only devices in the field are the owner's.

What that means in practice:

- Nothing refuses an app build that predates the window. Such a phone would show "No messages yet" for a withheld transcript, and such a Mac would not answer the history request. Both are accepted for the owner's own devices.
- The protection is the order of operations, which the runbook states: deploy the hub, update the Mac and the iPhone, and only then set either history entitlement. Until an entitlement is set nothing is withheld, so the deploy by itself changes nothing for any build.
- The new relay method, the transcript endpoint and the hub-written state are additions to protocol 2. A Mac that does not know the method refuses it through its existing allowlist, and the phone shows that as the history being unavailable, not as an empty thread.
- Before anyone other than the owner has a device signed in with a history entitlement set, this needs revisiting: at that point an old build is someone else's, and a version raise or a capability check is the way to refuse it. That is outside this project.

### Operator commands

Beside project 1's `entitlements` and `usage` commands: show a user's window (threads served, threads withheld, bytes served against the budget, and for one thread why it is in or out), and recompute the window for one organisation or all. Names and output are the builder's.

### Decisions to record

One new decision record, numbered at pull request time, that:

- amends **D-056**: the phone keeps every thread *listed* when its Mac is unreachable, and every *served* thread readable;
- amends **D-424**'s sentence that the hub never hides a stored row to enforce a limit: it never deletes or truncates one, and withholds only transcripts outside an account's window;
- notes the change to the M8 goal of "the same transcripts on every device".

## What changes

- **Hub database.** One migration: the per-thread numbers and served state, as tenant tables under forced row-level security with `ON DELETE CASCADE` to the organisation and a place in `ORG_TABLES`; a by-thread index on `displayItems`, which has none. The first recompute, when the hub starts, fills the numbers (amended 2026-12-31: a backfill in the migration would hold the tables locked while it measured every transcript). With no entitlement set it withholds nothing.
- **Hub core and db crates.** The served-set rule; maintaining the numbers; the decision in the push path and the daily pass; filtering in the feed and snapshot; the transcript read.
- **Hub service.** The transcript endpoint and its error; the relay method and its limits; the operator commands.
- **Mac.** Answering the relay method; ignoring the hub-written state.
- **iPhone.** Removing a withdrawn transcript; fetching an available one and owing it on failure; the three states; loading through the relay.
- **Docs.** `Hub/API.md`, `docs/schema.md`, the runbook in `Infra/README.md`, the decision record, `docs/milestones.md`.
- **Unchanged.** Metering, the ceiling, sign-in, `/v1/me`, Terraform, the Helm chart and Compose files.

## Verification

Fixture tests, in the style of the existing suites:

- **Rule.** Days only; bytes only; both; neither. Pinned outside the days is a candidate. Pinned threads are taken before recent ones. A thread that does not fit is passed over and a smaller, older one is served. A thread larger than the budget is never served. A deleted thread is never served.
- **Activity.** The hub's last activity equals the apps' for a thread with turns, with requests, with neither, and after a rename or a pin (which must not move it). A timestamp the hub cannot parse does not fail the push.
- **Transitions.** A thread ageing out produces one withdrawn entry at the daily pass. New activity on an older thread produces one available entry in that push. Pinning from the phone produces one in that push when it fits and none when it does not. A thread at the edge does not alternate across successive pushes.
- **Feed.** Transcript changes for a withheld thread are absent and the cursor passes them; changes to its turns and thread row are present. A served thread's changes are unchanged from today.
- **Snapshot.** Withheld transcripts are absent, states are present, and a mirror built from the snapshot equals one built from the feed.
- **Endpoint.** Refused for a withheld thread; pages a large transcript; a fetch racing feed changes for the same thread converges.
- **Unlimited.** With no entitlement set, feed, snapshot and mirror are identical to today and no state is written.
- **Tenancy.** Another organisation's window is invisible and unwritable; account deletion removes it; the previous release's deletion still succeeds with the new rows present.
- **Phone.** A withdrawn entry removes the transcript and writes no outbox change. An available entry fetches it; a failed fetch is owed and retried. A thread with a state of withheld never shows the empty-thread text.
- **Relay.** The method pages newest first to the end; an item above the frame size arrives whole; a Mac that is offline yields the notice; nothing loaded is in the mirror after the thread closes; the rate limit holds.
- **Mac.** It ignores the hub-written state and answers the method from its own database with sync's truncation applied.

Live, recorded as a gate on the test hub and then production: with a test account given a small window, a phone that held everything ends holding only the window; an older thread loads from the Mac and shows the notice with the Mac asleep; sending in an older thread brings its transcript back; pinning does the same; removing the assignment restores every transcript; push `elapsed_ms` during a streaming reply is not measurably worse than before.

## Left to the builder

- Table, column, endpoint, error and method names, and the HTTP status of the refusal.
- How the state travels in the feed and snapshot, within the rules above, including the device identity of hub-written entries.
- Whether the per-thread numbers are kept by trigger or in the push path, and how feed changes are mapped to their thread.
- The stability margin.
- Frame limit versus splitting for large items, the page size, and the rate limit of the relay method.
- Whether older threads carry a mark in the list, and all wording.
- How the phone holds relay-loaded history in memory and how much of it.
