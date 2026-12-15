# No restarts for settings (Claude Code): design

Date: 2026-12-14. Amends D-272 (the `open_work` refusal of a restarting send). Lands before
`2026-12-14-background-tasks-design.md`. Research: `reports/Claude Code live settings changes.md`
and `research_notes/Claude Code live settings changes/` (outside the repository; the probe scripts
are in its `probes/` folder).

## Why

The Claude adapter restarts the Claude Code process, with `--resume`, when a send's settings differ
in one of three ways (`ClaudeAdapter.needsRestart`): the model or permission was cleared back to
default, the permission becomes `bypassPermissions` on a process not launched in it, or the set of
additional folders changed. A restart ends everything that outlives a turn: background agents,
background shells, "Allow for session" rules and pending requests. D-272 therefore refuses such a
send while agents are open, and PR #302 (D-295) extends the refusal to shells, so a dev server would
block the send.

The owner asked on 2026-12-14 why these restart at all. The rules came in three commits on
2026-11-04 and rest on assumptions about the wire that were never tested. Live runs against Claude
Code 2.1.282 on 2026-12-14 show each has a live request. The owner decided to remove the restarts.
**(owner)**

## What changes

1. **Bypass.** Every launch adds `--allow-dangerously-skip-permissions`, beside `--permission-mode`
   when a mode is wanted. The process starts in the wanted mode, not in bypass; the flag only makes
   bypass available. Every mode change, into bypass included, is then `set_permission_mode`. The
   adapter records the mode the answer echoes.
2. **Cleared model or permission.** `set_model` with `model: null` clears the model.
   `set_permission_mode` has no null form: a clear sends the settings' own default
   (`get_settings` → `effective.permissions.defaultMode`), or `default` when none is set. The UI
   cannot produce a clear on an existing thread today; this makes the edge harmless.
3. **Folders.** The adapter stops passing `--add-dir`. After each launch's `initialize`, and
   whenever the wanted set differs from the applied one, it sends `apply_flag_settings` with
   `{"permissions": {"additionalDirectories": [...]}}` and the full list, and confirms with
   `list_permission_rules`. Each call replaces the flag layer's whole `permissions` object, so the
   adapter owns that object and sends nothing else in it. The change applies from the next turn. A
   folder that vanished from disk is now just a shorter list.
4. **`needsRestart` loses all three clauses.** A send to a live process never restarts it for
   settings.
5. **A refused control request** no longer fails the turn outright. The adapter branches on
   `error_code`: `bypass_not_launched` (a process launched before this change, or without the flag)
   takes the consented restart below; `bypass_disabled` and `bypass_restricted` are reported to the
   owner, because a restart would not help.

## The restart that is left

A restart remains for `bypass_not_launched` and for anything a later Claude Code refuses live. It is
neither silent nor refused:

- `turn.send` answers with an error whose details carry `reason: "restart_required"` and what the
  restart would end: the open agents' count and the running background tasks' titles (once the
  background tasks work lands; before it, agents only).
- The composer shows that as a caption with a "Restart and send" control, which sends again with
  `allowRestart: true` in the params. The same two steps work over the relay from the phone, with no
  new synced state.
- On a consented restart the coordinator closes open agent rows as today, and background task rows
  `stopped`, `runtimeStopped`.
- The `open_work` reason of D-272 is replaced by this one. `admitSend` keeps its place in
  `turnSend`; it now throws `restart_required` unless `allowRestart` is set.

## Approaches

- **A. Live requests for all three, restart only by consent (chosen).** As above.
- **B. Keep `--add-dir` at launch and add later folders through the flag layer.** Folders named at
  launch keep contributing skills, commands and subagents, but removing one still needs a restart.
  This is the fallback if live check 1 shows flag-layer folders fall short for Edit, Write or Bash.
- **C. Keep the restarts and refuse the send while agents or tasks run.** What D-272 and PR #302 do.
  A dev server then blocks the conversation.

## What it costs

- **b4app becomes the only gate on bypass.** With the flag, Claude Code no longer refuses bypass by
  itself. The adapter must keep dropping `setMode` from echoed permission suggestions (D-250), and
  gains a test that it never forwards a mode change it did not originate. The flag is omitted when
  the effective settings disable bypass (`permissions.disableBypassPermissionsMode`).
- **A flag-layer folder grants file access only.** It does not load that folder's skills, commands
  or subagents, which `--add-dir` does. That is a behaviour change at cold start for a thread whose
  environment has several folders, and the decision file says so.

## Live checks (opt-in, `B4APP_LIVE_CLAUDE=1`, each with a verification record)

1. Edit, Write and Bash, including a background shell's working directory, in a flag-layer folder
   under `default` and `acceptEdits`. Only `Read` was exercised on 2026-12-14.
2. "Allow for session" rules survive an `apply_flag_settings` replacement of `permissions`.
3. Plan mode still blocks an edit on a process launched with the allow flag. If it does not, the
   flag goes behind an app setting and the first switch into bypass takes the consented restart.
4. A model turn after a null `set_model` runs on the default model.
5. Entering bypass live spares a running background shell and agent.
6. What a clean exit and `--resume` report about a running shell, for the restart that is left.

## Tests and documents

- `fake-claude.py` learns `apply_flag_settings`, `list_permission_rules`, `get_settings`, the null
  `set_model`, and the `bypass_not_launched` refusal when launched without the flag.
- Adapter tests: no restart for each former cause; the folder list re-sent after a launch; the
  consented restart path; the echoed-`setMode` drop.
- A decision file (amends D-272), `docs/compatibility.md` (the control requests relied on, pinned to
  2.1.282), `docs/milestones.md`.

## Left to the builder

The exact shape of the `restart_required` details and the composer caption's wording; whether the
folder list is confirmed on every send or only after a change.
