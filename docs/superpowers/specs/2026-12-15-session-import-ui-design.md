# Import a session on Mac

**Design for review · 15 December 2026**
[Implementation plan](../plans/2026-12-15-session-import-ui.md) · [Discovery baseline](https://github.com/cacheplane/b4app/pull/321) at `dd683795` · [Prior live verification](../../verification/2026-12-15-live-session-discovery.md)

## Product decision

The person has just been working in a terminal or another app. They remember the conversation, perhaps its folder, rarely a native identifier. The best outcome is to recognize the last exchange, understand what bringing it into b4app means and type the next message in the **same native session**. A person looking for older work can start from a project or type immediately.

The approved direction is one Mac sheet with Recents, Projects, persistent Quick Open search, and inline review. It combines Codex and Claude Code results. Provider choice filters what is visible. It never changes which connection owns a session. Review and Import Session are separate actions, even for a single result. The browser stays visible through confirmation and recoverable errors. No second review sheet, import-by-ID form, visible session IDs, drag-and-drop, batch import, transcript search, background indexing or phone entry point. Keep the existing known-ID CLI path intact. No changes to ordinary workspace search, notification policy or thread-list settings.

This is a proposal for product code. The companion uses fictional exchanges. [D-305](../../decisions/D-305-session-discovery.md) supplies **metadata only**. A selected-session preview is a new local read. [D-300](../../decisions/D-300-session-import-and-recovery.md) and [D-302](../../decisions/D-302-import-writers-and-sync.md) still govern adoption, sync, deletion and writer checks. Follow the [roadmap](../../roadmaps/Personal_Agent_Workspace_Technical_Spec_and_Roadmap.md) for continuity, native identity and recovery. A preview proves neither completeness nor historical authorship.

## Walkthrough and layout

1. In the signed-in Mac workspace choose **File → Import Session…** or the same catalog command in the command palette. Present once over the workspace, after closing the palette. Preserve the underlying Mac detail view, focus, unsent text and scroll. Disable reentry while presented. No new app-wide shortcut.
2. As in the companion’s File-menu entry, show eligible local connections by label and provider, with safe display identity where available. Default to all eligible connections. Explain that the selected conversation can show local messages, including work from a previous login, before **Show Sessions**. Allow deselection and hiding previews before any read. This explicit step chooses which sources to read. Do not remember the choice or silently scan additional connections. Empty eligibility offers connection settings and Cancel.
3. Every new browser starts at **Recents · All**, empty query, most recently updated result selected. Search is ready to type. The filter is scoped to this sheet and survives review, Back, source retry, refresh, searching and switching views. Never auto-import. If only one provider was selected, show its label in place of redundant choices. Closing clears state and local excerpts.
4. **Review** reveals an editable name and consequences in the existing details pane. **Import Session** is the only new-adoption action. On confirmed success, close directly into the thread with the composer ready. No success interstitial, synthetic message, automatic turn or approval.

```text
Recents
┌ Import Session                   [ All 17 | Codex 9 | Claude Code 8 ]  ↻ ┐
│ [ Recents | Projects ]    [ Search sessions and projects               ] │
├──────────────────────────────────┬───────────────────────────────────────┤
│ Today                            │ Restore the last active tab        ✎ │
│ ▸ Restore the last active tab    │ Codex · Work · ~/Projects/b4app      │
│   Codex · Projects/b4app   2 min │ Today, 4:16 PM                       │
│   Projects/b4app · 4:11 PM       │ You   Can we reopen the same tab?    │
│   Claude Code              7 min │ Codex The app now remembers it…      │
│   b4run · 4:06 PM         In use │ Before you import                    │
│                                  │ Close session · folders · sync       │
│                                  │ Deletion warning and archive option  │
├──────────────────────────────────┴───────────────────────────────────────┤
│ Hide previews                                    Back  [Import Session] │
└──────────────────────────────────────────────────────────────────────────┘

Projects at full Mac width
┌ Import Session                   [ All 17 | Codex 9 | Claude Code 8 ]  ↻ ┐
│ [ Recents | Projects ]    [ Search sessions and projects               ] │
├─────────────────┬────────────────────────┬───────────────────────────────┤
│ ▸ b4app       6 │ Projects/b4app       6 │ b4app · Today, 4:11 PM     ✎ │
│   ~/Projects    │ Restore the last tab   │ Claude Code · Personal        │
│   b4run       5 │ ▸ b4app · 4:11 PM      │ ~/Projects/b4app              │
│   website     2 │ Review sync changes    │ You   Why two notifications?  │
│   b4app       2 │             In b4app   │ Claude Code Both devices…     │
│   ~/Experiments │                        │ Before you import …           │
├─────────────────┴────────────────────────┴───────────────────────────────┤
│ Hide previews                                    Back  [Import Session] │
└──────────────────────────────────────────────────────────────────────────┘
```

The diagrams abbreviate copy. Use native SwiftUI controls, b4app typography, existing provider marks and selection colors. Aim for 1,080 × 700 pt within the available window. At about 1,000 pt and up use a leading folder column in Projects, a scrolling list and a 42–47% inspector. Below that width put folders in a horizontal scrolling strip above the two panes. Around 690 pt give the inspector roughly 57%. Below 620 pt stack a short list above the details. Keep search, source filter and footer reachable. Support independent scrolling, large text, keyboard focus, dark appearance, increased contrast, reduced motion and VoiceOver. Never truncate a warning or hide it in a tooltip. Long paths can wrap in details. If the window is short, scroll the inspector and expose the consequences before enabling confirmation, including for keyboard users.

## Finding the right conversation

- Eligibility requires a local supported connection, enabled, compatible, with a verified nonempty native scope. No remote, managed B4 or protocol read-only target. List unavailable sources with a short remedy. Use a safe account label, never the raw authentication scope. Distinguish multiple profiles of the same provider.
- Read each selected connection once per scan. Merge one result per connection as each finishes, with native pagination internal to that provider. Show per-source progress. If the user has not interacted yet, allow the newest to win as sources finish. After interaction preserve the selected key, scroll anchor and edit. A slow second connection must never move a pending review. Page limit, skipped records, empty, error and still loading are distinct. Use “Showing recent sessions. Some results may be missing.” with counts and Retry for that source. Keep good sources usable. Never present a failed source as zero sessions.
- Use sheet-local identity `(connectionId, nativeSessionId)` within the workspace account. Same native ID on two connections stays distinct. Tie all asynchronous work to the current account generation, link, sheet instance and per-source scan generation. Inconsistent duplicates within a source are ambiguous. Do not deduplicate by title or folder.
- Recents sorts by parsed update instant descending, then stable connection and session keys. Group by the Mac calendar’s Today, Yesterday, Earlier and Unknown. Missing dates sort last. Show title, provider, disambiguating folder, relative time and state. An untitled conversation uses folder plus local time and day where necessary. Never invent a summary. Show in Projects selects the same row and folder.
- Group Projects by the exact canonical directory supplied by the coordinator. Do not merge by repository, environment, case-folded name or path prefix. Distinguish repeated names with the shortest unique parent suffix. Order by newest matching session, then path. Keep a selected folder visible at zero matches with a clear-filter action. Missing paths remain diagnosable in a separate group. Provider counts cover successful selected sources before query and folder filters. Folder counts reflect the active provider.
- Search runs locally on the scanned metadata. Include title, folder components, provider and connection label. Allow an exact pasted native ID or a recognized simple resume command to find an already listed row only. Match provider as well as ID for a command. Never execute, log, persist, echo extracted IDs in details, submit unknown input as a path, or broaden discovery. A filtered match offers Show All Providers. Do not accept trailing shell arguments as instructions.
- Prioritize exact identity, then name or path hits, then existing palette fuzzy matching. In Projects group ordinary matches in this folder first and other projects below. A row outside the folder shows its path. Rank ties by recency then key. Clearing search restores the prior folder, row and scroll if still eligible. Keep the current provider. Show a helpful empty result with Clear Search.
- Typing or ⌘F focuses search except while editing the name. Arrows move selection, Return reviews or opens an existing thread. Escape unwinds name editing, review, search and sheet in that order. Respect IME composition. During review use an explicit click, accessibility activation or ⌘Return for import. Plain Return, key repeat and the second click of a double-click on Review must never confirm. Provide named buttons, list position and selected state, accessible status announcements and predictable focus after Back. No message text in automatic announcements.

## Inline review contract

Selection shows title or folder, provider and connection, original working folder, timestamp and the **latest safely attributable user request and its assistant reply**. Plain, labeled text only. “Preview stays on this Mac” describes the excerpt, not the imported history. Hide previews clears the excerpt immediately. A missing preview uses folder, time, provider and name with “Preview unavailable. Check the folder and time before importing.” Do not synthesize either participant. A missing excerpt alone does not prohibit import.

Review keeps the same selected row, list position, filter, query and project. Put a pencil beside the title, use a labeled text field, trim outer whitespace, limit new edits to 120 characters, and use the displayed default when blank. Keep edits per key until close. A changed custom title is local to the b4app thread. Keep the original title available if renamed. Never derive the thread title from the preview. Retain a known native title if the user did not edit it. For untitled rows submit the displayed folder/time fallback. Provide a stable fallback for missing time.

Show these consequences together in the inspector before confirmation.

- “Close this session in [provider] first. You’ll continue the same conversation here.” Detection of external writers is advisory.
- Display the full original project. Show the matching environment and additional accessible folders from the current workspace snapshot when known. Otherwise say “The original folder determines the environment. Future turns can use its other folders.” Explain app-managed folders when known. Treat this as guidance. Membership is resolved atomically at import. Invalidate review on observed changes to the matching environment. Never promise a fixed permission set.
- “Messages sync to your signed-in b4app devices.” Large histories can arrive in batches.
- “Deleting this thread on any device can delete the original session and its subagent files. Archive it to keep the original.” Keep this warning visible alongside the primary action.
- “Local history can include sessions from a previous login.”

Footer changes from Cancel / Review to Back / Import Session. Back preserves edits. Switching views while the exact reviewed source is still selected can retain review. Selecting another row, hiding it by filtering, refreshing its source, losing eligibility or changing the reviewed facts immediately disarms confirmation. Restoring that row requires Review again. Preview text is advisory, excluded from import parameters and frozen during review. Ignore late preview results. The native transcript can advance before import. The contract is adoption of the checked session’s **current complete history**, never a promise of byte-for-byte equality to the excerpt.

| Source or outcome | What the user can do |
| --- | --- |
| Candidate with verified folder | Review, then Import Session. |
| Busy before review | Finish work in the original app, close it and refresh. No takeover. |
| Ambiguous / missing folder | Explain the conflict or missing folder and offer refresh after repair. No editable path. |
| Owned / archived owner | Open Thread by current workspace owner ID, preserving archive state and drafts. No import or automatic unarchive. |
| Deleted owner | Explain the previous deletion. No resurrection, open or import. |
| Busy on confirmation | Leave the name and context in place. Explain nothing was imported on this rejection. Try Again rechecks the same selection. |
| Authentication, profile, source identity, ownership or folder changed | Disarm, clear excerpts and stale rows, refresh the affected source. Re-review before a new attempt. |
| Incomplete history, malformed data, missing or provider-archived source | Show a safe explanation and repair or refresh action. Never import just the readable part. |
| Request timed out or connection lost | Outcome unknown. Offer Check Status. Never claim failure or automatically send a second mutation. |
| Committed, detail could not open | Show “Imported. Open Thread” with a retry of the read only. |

## Read path and privacy

**New local method** `thread.preview` through WorkspaceClient. Negotiate optional `sessionPreviewVersion == 1` in hello, independently of `guardedSessionImportVersion == 1`. Missing or unknown preview support falls back to metadata and still permits guarded adoption. Missing reviewed-import support disables import and offers a coordinator update. Existing CLI users and metadata schemas remain compatible. No relay method, sync schema, mirror support, database table, migration, retained registry, provider inference call or public URL scheme.

| Field | Contract |
| --- | --- |
| Request | Required connection ID, safe native session ID, canonical working directory, expected local workspace account ID, expected profile revision and expected native scope. No arbitrary transcript path, provider argument, title or operation ID. |
| Successful result | At most one bounded user text and one bounded assistant text belonging to it. Optional assistant, separate truncation flags. No raw records, attachments, owner, IDs, tool data or timestamps. |
| Unavailable result | Fixed status for unsupported read, budget exhaustion, no safe text or sanitization refusal. Zero message fields. Never send provider error text. |
| Safety rejection | Sanitized typed error for wrong account, changed scope or directory, known writer, conflicting ownership or unsafe source. Invalidate the selection. A transient read-capacity error is distinct from a writer. |

The Mac coordinator requires an active account and bypasses the global response cache. Use a disposable reader. Validate scope and connection before and after native work, canonical directory equality, stable selected ID, source eligibility and owner absence. Check the account gate again after awaits. Disallow unsafe IDs, control characters, nonabsolute or changed paths. No transcript path from UI, resume, creation, mutation, sync, app events, conversation process, commands or tool execution. The UI does no filesystem, process, secret or socket work. A reader may start a bounded local provider metadata process. Do not call `loadSession`, which can acquire a writer lock or load the entire transcript.

On Show Sessions with previews enabled, request only the selected eligible row after 250 ms of settled selection. No prefetch. At most one preview request outstanding in the sheet, with only the newest selection queued. Debounce using an injected clock. Leave the browser interactive. Clear old text synchronously on selection change, hiding previews, source invalidation, account change, disconnect or dismissal. Discard stale replies by generation **and** key, including A → B → A. UI timeout is 4 seconds, coordinator cancellation budget 3 seconds, independent of discovery. Keep one preview worker per account and at most one read per connection, sharing discovery’s two simultaneous read slots. Cleanup may outlast the deadline. Hold capacity until disposal, handle saturation with bounded retry, and let import proceed without waiting for an advisory preview. Cancel work and dispose once on teardown. No claim that disconnect cancels admitted server work.

Limit each excerpt to 240 extended grapheme clusters **and** 1,024 UTF-8 bytes, with a 4 KiB encoded result cap. Normalize whitespace, remove unsafe controls and directional overrides, reject sensitive-looking or unclassifiable material before clipping, and truncate at a grapheme boundary. Exclude tool payloads, reasoning, system messages, synthetic prompts, agent children, attachments, command output and raw JSON. Only positive allowlisted human and assistant message shapes qualify. Treat excerpts as untrusted, inert text without Markdown, links or copy buttons. Use the same exclusion rules on candidate titles before display/search. Never include raw messages in logs, telemetry, thrown details, persisted settings, search indexes, diagnostic captures or caches. No heuristic can certify arbitrary prose secret-free. Provide a pre-read opt-out, reject known credential shapes conservatively and omit questionable excerpts. Keep only the selected pair transiently in memory. Imported display history follows existing policy independently.

### Codex

Probe the pinned app-server on a fresh disposable external session before building on an undocumented assumption. Verify a fresh client can use `account/read`, `thread/read` with `includeTurns: false` and `thread/turns/list` with full items in descending order **without** `thread/resume`. Validate identity, canonical cwd and idle or unloaded state, and repeat identity and source checks after reading. Block active work. Bound to a single page of eight turns and 2 MiB aggregate stdout including framing, enforced before decoding and queuing. Reject malformed or oversized input. Inspect the newest complete eligible turn. Pair its last real user text with the final assistant answer after it, only within that turn. Skip commentary and tool output. No silent fallback to an earlier exchange if the newest user turn cannot be identified safely. A server requiring resume or lacking trustworthy ordering gets metadata-only fallback and an explicit blocked live preview gate until a supported read exists. Never read private rollout files as a workaround.

### Claude Code

Use the existing verified auth-status projects root before and after the read. Check writer registrations. Locate exactly one direct regular `<session>.jsonl` under a project descriptor. Reuse discovery’s checked opens, no-follow flags, bounded enumeration, before/after inode, size and modification checks. Refuse symlinks, ambiguity, unsafe types, incomplete uniqueness checks, or conflicting header, session or cwd evidence. No full history projection, child transcripts, stream-json session or inference. Bound to discovery’s directory and registration limits, 64 KiB header and last 256 KiB of the chosen file, with a 64 KiB per-record ceiling. Discard a leading fragment at a known byte cut. Reject incomplete trailing JSON, malformed evidence or an unprovable exchange. Use only main-conversation records with matching session, folder, role and unique message identity. Exclude meta, sidechain, compacted summaries, tool-result users and injected instructions. Pair the latest real user with its final textual assistant descendant on the same verifiable branch. If ancestry or a full request crosses the bound, omit the unsafe portion. Never combine unrelated tail records. Test both string content and typed text blocks.

## Import and recovery

Use typed side clients from the existing Mac transport provider. The server processes one request at a time per socket. Use up to two independent clients for concurrent source reads to keep the primary workspace responsive. Recheck account, connection and hello on the actual client performing each operation. Hold no cross-sheet cached hello. Close side clients deterministically. The main client continues to receive committed workspace events.

Freeze the source key, working directory, account ID from `accountStatus.account.id`, profile revision, native scope, proposed name, source and environment facts at review. Revalidate on confirm. Create one operation UUID per confirmed intent. Send existing `ThreadImport.Params` with **all three expected fields** and the exact reviewed directory on a client that advertised guarded import v1. No unguarded retries. While pending, lock navigation and repeat submission, show inline progress, and explain that closing or losing the window cannot undo committed work. The coordinator checks the native source, full history and external writers before the transaction. Storage rechecks the connection and ownership inside the transaction, committing environment resolution, thread, binding, projected history and sync records together. No client-created thread or history writes.

On transient disconnection during submission, dispose clients and clear excerpts and results immediately. Keep only the unresolved operation and its exact submitted parameters in the sheet owner’s memory. Offer Check Status after reconnecting to the same account and validating the original connection. Forget this intent on logout, account swap, dismissal or app exit. A later browser can still find an existing owner. On uncertainty reconcile via targeted rediscovery and current ownership. Absence from a limited page proves nothing. Permit an explicit same-account, same-parameters, same-operation replay after rechecking guards on a fresh client. Re-read an existing owner before offering Open Thread. Respect tombstones. A definitive rejection allows a new reviewed attempt. Never replay after a scope change. A successful thread result and a workspace event may arrive in either order. Merge by workspace thread ID, save the prior draft once through the normal open path, reuse the active Mac window, load detail and focus the composer only if the initiating workspace is still current. Never steal focus after dismissal or an account switch. A restart loses sheet state. Durable duplicate prevention and owned-row recovery remain authoritative.

## Release acceptance

- Both providers pass real, isolated discover → preview → reviewed import → restart → continue on the same native identity. Confirm the preview contains only the latest known fixture exchange, creates no workspace rows or sync, costs no turn, and leaves an independent writer able to attach. Record runtime versions and limitations. A metadata fallback is a valid runtime behavior and cannot count as a live preview pass.
- Exercise both views, filtering, type-to-search, repeated folder names, no preview, short windows, keyboard-only operation, VoiceOver, appearance, failed sources, active writers, duplicates, tombstones, disconnect, sign-out, late replies, long histories, preserved drafts and same-window navigation. Measure first usable list and preview latency separately. Verify no preview data on the paired phone, then validate normal post-import convergence on a long history.
- Ordinary tests use fake runtimes and deterministic clocks. Live checks require opt-in. Record material decisions, compatibility, gate evidence and remaining blocks at implementation time. This document changes no shipped behavior.
