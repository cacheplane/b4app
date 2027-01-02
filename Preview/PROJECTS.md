# Back up a B4 project from a Mac

Use a synthetic project on a test account. The shared beta needs a separately
approved rollout before the hosted steps below work. No cloud access is
needed for local inspection. The coordinator must be signed in.

## Find and review the folder

Open Project sync from the menu bar or Settings → B4 projects. Create
**B4 Projects** and place a copy of a trusted project in it using Finder,
or choose an existing folder where it is. The sheet rescans immediate
children for `b4.config.ts` while open. It skips hidden folders and links
and lists up to 64 projects. Dropping a folder into the library does not
start a backup. **Show in Finder** reveals the folder.

Choose **Review**. Check the source size, agent entry candidates, tools,
runtime packages and warnings. The Mac reads the files without running
the project. Check for embedded credentials and private data yourself.
A project can qualify for backup while remaining ineligible for deployment.

- Use a standalone ESM project with `b4.config.ts`, `src/app`, npm and a
  version 3 package lock. Workspaces, alternative locks, install hooks,
  linked files and non-registry packages are unsupported.
- The snapshot includes eligible source, configuration, tests and the lock.
  Keep it within 1,000 files, 2 MiB per file and 8 MiB total. Local runtime
  output, `.env`, `.git` and `node_modules` stay out of the snapshot.
- For an automatic preview use a private package, exact runtime pins,
  B4 CLI 0.15.18, 0.15.19 or 0.15.20, the reviewed private authentication and
  thread access modules, and up to 32 static TypeScript agent routes.
  The operator checks the actual generated graphs and approved build.
  A local readiness result cannot authorize a deployment.

## Save edits and recover

Approve **Start backup** on the Mac. Wait for **Saved** and check the
snapshot in **History**. Keep the Mac awake to detect edits. A stable
change creates a new revision and the coordinator sends only missing
content. A restart retains pending work. The menu bar summarizes the last
local status. Check the project row for a paused writer, connection problem
or preview failure. Use **Storage & activity** to check the account's project count,
retained bytes and pending work.

One Mac writes each project. If the writer changed, check history and
restore the desired revision into a new sibling folder before transferring
ownership. The copy starts unsynced. A restore leaves the serving preview
alone. Pausing stops uploads and asks the Hub to fence new jobs. It does
not erase backups or immediately remove existing servers.

## Request a private preview

After a backup, the [beta operator](hosted/INTEGRATION.md) can prepare a
short-lived offer for that project and exact revision. Choose **Review
previews**. Check the project, tree digest, editable files, destination,
expiry, submission limit and estimated reservation. Approve only if they
match your intended test. After Mac confirmation a separate commit requests
the first preview. Wait for **ready** before relying on it.

Only the reviewed entry files can change during the offer. An eligible
edit can request a replacement within the remaining allowance. A valid
edit outside that list, expiry or **Turn off previews** ends the automatic
preview session. The Mac waits for the Hub pause receipt before resuming
backup only. If a file is unsafe for backup, correct it locally. A new
window needs operator review. The worker reconciles uncertain results
and limits submissions. A verified rollback is an operator action that
also consumes a submission. Neither the app nor the CLI takes a provider
key for this workflow.

## CLI equivalents

Use the CLI in the same profile as the Mac. Replace shell variables below
with the local project path and the public identifiers and limits reported
by the preceding commands. The Mac still prompts before backup and preview.

```sh
agent-workspace project-sync library --create
agent-workspace project-sync inspect --project "$folder" --json
agent-workspace project-sync start --project "$folder" --reviewed-tree "$tree"
agent-workspace project-sync status
agent-workspace project-sync history "$project"
agent-workspace project-sync usage
```

`project-sync usage` prints the project count and stored bytes against the
account's limits, or the figure alone where the account has no limit. With
`--json`, a limit the account does not have is left out, not `null`.

Only after a matching operator offer is available and costs are approved,

```sh
agent-workspace project-sync inspect --project "$folder" --saved-id "$project" --json
agent-workspace project-sync start --project "$folder" --preview \
  --consent-project-id "$project" --reviewed-tree "$tree" \
  --grant-id "$grant" --max-submissions "$limit"
agent-workspace project-sync disable-previews "$project"
```

The original unmodified Release Team starter still supports its first-save
offer. General projects require the reviewed grant. Use `project-sync stop`
to stop all uploads. See [the Hub contract](hub/API.md) for history,
restoring a copy and writer transfer.
