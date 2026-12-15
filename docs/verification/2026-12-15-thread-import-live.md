## 2026-12-15: a Claude Code session started outside the app, imported live (R11.1's last cell)

`docs/verification/2026-12-13-r11-1-rescored.md` scored R11.1 Pass with one cell not covered: a live thread with no cached rows, because the CLI had no import of an existing session. D-296 adds one (`thread.import`, `agent-workspace thread import`). This record runs it live.

- **Run.** `B4APP_LIVE_CLAUDE=1 swift test --filter ThreadImportLiveTests` on this branch, Claude Code 2.1.282 signed in on the Mac. The test starts a session outside the app (`claude -p "Reply with exactly the single word: pong" --output-format json` in a new folder, session `05a83427-…`), starts a coordinator with a fresh database, adds a Claude Code connection, and imports the session with that folder.
- **Seen.** The imported thread's rows are the session's history and nothing else: `user: Reply with exactly the single word: pong`, `assistant: pong`; continuity `available`. A new message ("Reply with exactly the single word: ping") resumed the same session in that folder and ended with a reply containing "ping". Passed in 16.8 s.
- **R11.1.** The cell is covered live; R11.1 stays Pass. Not covered here: an import with sub-agents in its history (D-284 reads them the same way through `loadSession`, live through a reconcile on 2026-12-13), and an imported thread on the phone.
