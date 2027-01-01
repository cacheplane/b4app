# Project revision API

These routes belong to the opt-in [project sync companion](README.md).
Use a Hub Mac device bearer token and the same `B4-Protocol` header as Hub
sync. The service derives organization, owner and writer from the active
session. No owner, credential, deployment destination or absolute path
belongs in a request body. A project ID is a UUID selected by the Mac,
scoped to the authenticated organization and owner. The first committed
write binds it to one Mac registration and session. Replacing or revoking
that registration, or ending the session, prevents new work under that
binding. The owner's other active Macs can read and restore saved revisions.
Moving the writer requires a separate [handoff](#move-the-writer).

Suspending an account or its organization returns HTTP 403
`account_suspended` for project and phone status requests. Keep the session
for resumption. An invalidated session returns HTTP 401. Transfers recheck
both suspension flags before acknowledging a save or returning source.

## Save a revision

1. **POST** `/v1/projects/{projectId}/plan` with this JSON shape. Angle-bracket
   values stand for computed values. The file array below shows one entry
   for brevity. Send the entire eligible inventory on every request.

   ```json
   {
     "requestId": "<fresh UUID for this commit>",
     "baseGeneration": 0,
     "treeSha256": "<project tree digest>",
     "preview": false,
     "files": [
       {"path":"package.json","size":2,"sha256":"<content digest>","executable":false}
     ]
   }
   ```

   HTTP 200 returns `{"missing":["<content digest>"]}`. Each missing digest
   appears once. A plan neither creates a project nor reserves a writer.
   The client may retry it. It only reuses objects in the same project's
   last committed revision. A new owner gets no information about another
   owner's objects. After a claim include `writerGeneration` from the
   claim receipt's generation in both plan and commit.

2. **POST** `/v1/projects/{projectId}/commit` with the same fields and
   `"blobs":{"<content digest>":"<standard padded base64>"}`. Include exactly
   the missing contents, or an empty object when the server already has
   them. The server recomputes the missing set and checks every new file
   before transferring bytes. The companion uses a write-only credential for
   immutable, checksum-bound PUTs under organization, owner, project and
   digest. It can acknowledge duplicates after confirming identical bytes.
   A timeout or rejection leaves the previous revision intact. Interrupted
   uploads can leave unreferenced private objects.

3. HTTP 200 returns the original receipt for this request ID.

   ```json
   {"generation":1,"treeSha256":"<project tree digest>","previewState":"disabled"}
   ```

   The initial base is zero. The next base is the returned generation.
   Identical content and preview intent on an active project are a no-op.
   A changed tree, changed preview opt-in or resume advances generation.
   Repeating a committed request ID with the same base, digest and preview
   intent returns that original receipt without reading objects or creating
   a second job. Reusing that ID for another intent or using a stale base
   for new work returns HTTP 409 `project_conflict`.

A successful save rechecks session, writer, admission floor, maintenance and
parent generation in a short transaction after storage I/O. That transaction
records the inventory and receipt, advances the head, supersedes old queued
work and queues a private preview only when opted in. A worker also requires
an independent server-side grant. A source file cannot grant deployment
permission. No credentials travel with the source manifest.

## Read account usage

**GET** `/v1/projects/usage` returns totals for the authenticated Mac's
organization and owner. Another active Mac for that owner can read them.

```json
{
  "projectCount": 2,
  "projectLimit": 32,
  "storedBytes": 392320,
  "storageLimitBytes": 134217728,
  "queuedJobs": 1,
  "inFlightJobs": 0,
  "cleanupPending": 1
}
```

`projectLimit` and `storageLimitBytes` are the owner's effective
`projects.count` and `projects.retainedBytes` [entitlements](../../Hub/API.md).
With nothing assigned they are the values above. Each is a whole number, or
`null` when the account has no limit or one too large for the client's
integer. Zero is a real limit. A Mac build from before this change expects
positive numeric limits, so with `null` or `0` its usage line reads
unavailable. Its backups are unaffected.

Every head counts, including a pause before first upload. Each retained
content digest counts once per project across all saved manifests.
`inFlightJobs` counts builds, submissions, uncertain outcomes and removals.
`cleanupPending` counts jobs with an outstanding provider attempt, including
a ready server or a nested rollback. These counts can overlap. The response
omits source, receipts, provider IDs and other owners' activity.

A plan or commit returns HTTP 409 `project_quota` only when it would add a
project or new source and leave that total above its limit. Ending exactly on
a limit is allowed. A first pause that creates a project is held to the
project limit too. The Hub rechecks both limits after uploading, under a lock
shared by all commits for that owner. An account already over a limit, for
example after an operator lowers it, can still replay a receipt, pause an
existing project, transfer its writer and save a tree whose objects that
project already holds. Stored bytes exclude unreferenced
uploads, private storage versions and database overhead.

## Accept a private project preview

The invited beta starts with backup only. The operator must separately
approve the exact owner, project UUID, reviewed source tree, editable files,
builder, workspace, deadline and budget. The same owner can have independent
approvals for multiple projects, even with identical source trees.

1. **GET** `/v1/projects/{projectId}/preview-offer` as the current writer.
   An eligible reviewed backup can be the first save or a later backup-only
   edit. An unavailable offer returns 404. A different Mac cannot accept on
   the writer's behalf.

   ```json
   {
     "terms": "b4run-us-project-v2",
     "grantId": "<grant UUID>",
     "treeSha256": "<reviewed tree digest>",
     "expiresAt": "2026-12-31T18:45:00.000Z",
     "maxSubmissions": 2,
     "editable": ["src/app/hello/index.ts"]
   }
   ```

2. Show the exact paths, deadline and submission limit for approval. The
   terms cover one or two private US workspace submissions, each with a
   30-minute maximum and a 15-cent reservation estimate. The window lasts
   at most 45 minutes. Reservations are admission estimates. Actual charges
   depend on provider billing and successful cleanup.

3. **POST** `/v1/projects/{projectId}/preview-consent` with just the following
   fields from that offer.

   ```json
   {
     "terms": "b4run-us-project-v2",
     "grantId": "<grant UUID>",
     "treeSha256": "<reviewed tree digest>",
     "maxSubmissions": 2
   }
   ```

   The server echoes these four fields plus `projectId`. The same writer can
   retry an identical request against the same saved generation. A changed
   tree, budget, expired or previously closed offer returns HTTP 409.
   Consent alone creates no job.

4. Commit with `preview: true` to enqueue the reviewed tree or edits limited
   to the displayed paths. An unapproved change still saves a backup with
   `previewState: "failed"`. The Hub never queues that revision. Its failed
   head allows the operator to roll back to an earlier verified deployment.
   The worker checks grant terms, authority, budget and the sealed package
   again before provider writes.

Pausing, transferring the writer or advancing with a backup-only revision
ends that grant permanently. Backup-only edits can continue. Generate a new
project UUID and request a separate review for another preview window.
The original Release Notes offer keeps its two-field `terms` and
`treeSha256` consent format and first-generation restriction.

## Observe and pause

- **GET** `/v1/projects/{projectId}/status` returns the latest generation,
  tree digest and preview state in the same shape as a receipt. HTTP 404
  means no head in the caller's account. The state is one of `disabled`,
  `queued`, `building`, `submitting`, `unconfirmed`, `failed`, `ready`,
  `superseded`, `removing` or `removed`.
- **POST** `/v1/projects/{projectId}/pause` with
  `{"requestId":"<fresh UUID for this pause>"}` returns the paused head with
  preview disabled. Persist the request ID before sending and reuse it for
  all retries, including after restart. After a claim include the same
  `writerGeneration` as in plan and commit. Each distinct pause advances the
  generation once to invalidate outstanding transfers, including one racing
  the first upload. An initial pause records the empty inventory digest.
  A later save against the new generation resumes work. Repeating the pause
  returns its original receipt, leaving subsequent work intact. Use status
  for the current head. Sharing an ID between a commit and a pause in the
  same project returns HTTP 409 `project_conflict`. Pausing does not delete
  a hosted server or cancel a request already accepted by a provider.

## Move the writer

**GET** `/v1/projects/{projectId}/writer` is available to any active Mac
in the owner's account. It returns HTTP 404 when the project has no saves.
A typical response following a pause and release looks like this.

```json
{
  "state": "released",
  "generation": 7,
  "savedGeneration": 5,
  "writerGeneration": 0,
  "treeSha256": "<project tree digest>"
}
```

| State | What this Mac can do |
| --- | --- |
| `current` | Save, pause or release. |
| `active` | Read and restore. The bound Mac must release first, even if it is offline or paused. |
| `released` | Claim after owner approval. The previous writer can claim again to cancel a handoff. |
| `revoked` | Recover by claiming after owner approval. The bound session ended or its registration changed. |

1. On the current Mac, stop sync, confirm the pause and read the writer.
   Review any unsaved edits. After owner approval, **POST**
   `/v1/projects/{projectId}/release`. Skip this step only for recovery
   from a revoked binding or a project already released.
2. On the destination Mac, read the writer again. Use `savedGeneration`
   to [restore the source](#read-history-and-restore-a-copy) to a new
   folder. Check its digest locally against `treeSha256`. With separate
   owner approval, **POST** `/v1/projects/{projectId}/claim`. The caller's
   active Mac session becomes the writer. The companion checks the head
   and session. Only the Mac can check its local folder.

For **each** POST use a fresh request ID and that step's observed head
`generation` as `baseGeneration`. Pauses and handoffs advance this value
while preserving the latest downloadable generation.

```json
{"requestId":"<UUID>","baseGeneration":7,"treeSha256":"<project tree digest>"}
```

Each step returns a normal receipt with the next generation, unchanged
digest and `previewState` set to `disabled`. It invalidates pending uploads,
supersedes queued previews and removes worker authorization for the previous
head. It never schedules a build, starts a watcher, transfers preview consent
or removes an existing deployment. Provider calls already in flight may finish.

For an uncertain response, read the writer before proceeding. A retry using
the exact same ID, operation, head, digest and session returns the original
receipt without repeating the change. It can describe a past binding.
Confirm `state` is `current` and `writerGeneration` matches the claim
receipt's generation before linking the stopped folder. Seek fresh local
approval to start uploads or enable previews.

Keep that `writerGeneration` constant on plan, commit and pause until the
next claim. Before the first claim it defaults to zero for older clients.
A stale or missing writer generation after a claim, changed head, conflicting
request ID or claim against an active binding returns HTTP 409
`project_conflict`. Read the writer again before deciding what to do.
An inactive writer has no access to plan, commit, pause or status. Even if
that Mac claims the project back, its previous save and pause requests
cannot be replayed.

## Read history and restore a copy

Any active Mac registration for the same owner in the same organization
can find and read backups, including paused and released projects. The
current writer owns status, saves and pauses. Reads leave the head and preview
queue unchanged and use `Cache-Control: no-store`. Unknown and other owners'
project IDs return HTTP 404.

**GET** `/v1/projects/backups` finds projects even if the original Mac is
unavailable. The response contains `backups` and `nextAfter`. Each backup
has a project UUID in `id` and its newest saved revision summary in `latest`,
in the same format as an entry in `revisions` below. Use that UUID to read
history or download a revision. Projects with no saves are omitted. An
account with no saves receives `{"backups":[],"nextAfter":null}`.

Each page contains up to 25 projects in ascending UUID byte order. When
`nextAfter` is a UUID, pass it as `/backups?after=<uuid>` to fetch the next
page, starting strictly after that UUID. A null cursor ends the list.
Revoking a lost Mac keeps existing backups available to the owner's other
Macs. Deleting the bound device row removes the project metadata and ends
recovery through this service. A release retains the previous device binding
for deletion until a claim moves it to the new writer.

**GET** `/v1/projects/{projectId}/history` lists up to 25 committed revisions
in descending generation order. Each revision appears once. Pauses, handoffs
and repeated saves that left the head unchanged are absent. A project paused
before its first save has an empty list. The server returns HTTP 200 with
a page like this one.

```json
{
  "revisions": [
    {
      "generation": 1,
      "treeSha256": "<project tree digest>",
      "createdAt": "2026-12-28T12:00:00Z",
      "fileCount": 4,
      "byteCount": 320,
      "previewState": "disabled"
    }
  ],
  "nextBefore": null
}
```

When `nextBefore` is a number, pass that number in the next request as
`/history?before=123`. This positive generation is an exclusive upper bound.
A null cursor ends the list. `createdAt` is UTC in RFC 3339 format.
`byteCount` counts each file, even when files share content.
`previewState` reflects the revision's current job state or `disabled`
when it has no job. History needs no object reads.

**GET** `/v1/projects/{projectId}/revisions/{generation}` downloads one
positive generation. Missing revisions, pauses and handoffs return HTTP 404. HTTP 200
includes `generation`, `treeSha256`, the full `files` array and a `blobs`
object mapping each distinct digest to its standard padded base64 content,
using the same fields as a commit. Check the inventory and digests again
on the Mac before restoring to a new directory.

The companion checks the stored inventory, reads each object with a
dedicated credential and checks its length, digest and source content.
It releases the database transaction during the transfer and rechecks
the reader's registration, session, protocol and revision before returning
source. Transfer time is limited to 15 seconds per object and 60 seconds
in total. Disabled downloads, missing or invalid content and storage failures
return HTTP 503 without partial source.

## Inventory and limits

The canonical `b4-project-tree-v1` digest is SHA-256 of the UTF-8 header
`b4-project-tree-v1` followed by LF, then one line for each file in ascending
relative-path byte order. Each line contains path, lowercase SHA-256,
decimal byte length and `0` separated by tabs, ending with LF. Timestamps
and local filesystem identities do not participate.

Require `package.json`, `package-lock.json` and `b4.config.ts`. Optional
root files are `AGENTS.md` and `tsconfig.json`. Other entries are supported
source files under `src/`, `test/` or `tests/` following the B4 CLI's
portable path rules. Unsupported names, hidden paths, runtime workspaces,
nested manifests, dependencies, likely secret literals, case conflicts,
executable files and binary content are rejected. Only allow trusted
projects. Pattern checks cannot identify every embedded secret.

- 1,000 files, 2 MiB per file, 8 MiB total source bytes.
- 2 MiB JSON body for plan, pause, release and claim, 15 MiB for commit.
- Four concurrent requests per service. HTTP 429 means retry later.
- HTTP 400 covers invalid inputs, 401 invalid session, 403 incompatible
  writer, 409 stale generation or unsupported protocol, 413 oversized body
  and 503 paused writes or storage failure. Errors use the Hub JSON envelope.
