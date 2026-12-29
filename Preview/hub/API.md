# Project revision API

These routes belong to the opt-in [project sync companion](README.md).
Use a Hub Mac device bearer token and the same `B4-Protocol` header as Hub
sync. The service derives organization, owner and writer from the active
session. No owner, credential, deployment destination or absolute path
belongs in a request body. A project ID is a UUID selected by the Mac,
scoped to the authenticated organization and owner. The first committed
write binds it to one Mac registration and session. Replacing or revoking
that registration, or ending the session, prevents new work under that
binding. The pilot requires new enrollment under a fresh project ID if the
session is replaced and the owner wants to resume writes. The owner's
other active Mac sessions can still read history and download saved revisions
while the project metadata exists.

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
   owner's objects.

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

## Observe and pause

- **GET** `/v1/projects/{projectId}/status` returns the latest generation,
  tree digest and preview state in the same shape as a receipt. HTTP 404
  means no head in the caller's account. The state is one of `disabled`,
  `queued`, `building`, `submitting`, `unconfirmed`, `failed`, `ready`,
  `superseded`, `removing` or `removed`.
- **POST** `/v1/projects/{projectId}/pause` with
  `{"requestId":"<fresh UUID for this pause>"}` returns the paused head with
  preview disabled. Persist the request ID before sending and reuse it for
  all retries, including after restart. Each distinct pause advances the
  generation once to invalidate outstanding transfers, including one racing
  the first upload. An initial pause records the empty inventory digest.
  A later save against the new generation resumes work. Repeating the pause
  returns its original receipt, leaving subsequent work intact. Use status
  for the current head. Sharing an ID between a commit and a pause in the
  same project returns HTTP 409 `project_conflict`. Pausing does not delete
  a hosted server or cancel a request already accepted by a provider.

## Read history and restore a copy

Any active Mac registration for the same owner in the same organization
can find and read backups, including paused projects. The original writer
still owns status, saves and pauses. These reads leave the head and preview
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
Macs. Deleting the writer's device row removes the project metadata and
ends recovery through this service.

**GET** `/v1/projects/{projectId}/history` lists up to 25 committed revisions
in descending generation order. Each revision appears once. Pause generations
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
positive generation. Missing revisions and pauses return HTTP 404. HTTP 200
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
- 2 MiB JSON body for plan and pause, 15 MiB for commit.
- Four concurrent requests per service. HTTP 429 means retry later.
- HTTP 400 covers invalid inputs, 401 invalid session, 403 incompatible
  writer, 409 stale generation or unsupported protocol, 413 oversized body
  and 503 paused writes or storage failure. Errors use the Hub JSON envelope.
