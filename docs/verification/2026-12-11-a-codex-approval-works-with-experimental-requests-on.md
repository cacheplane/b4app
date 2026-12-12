## 2026-12-11: A Codex approval works with experimental requests on (D-267)

- Live, codex-cli 0.166.0, a Local build of main with `capabilities.experimentalApi` asked for in the handshake (D-267). A Codex thread was set to the Auto permission (`thread.update`, `permission: auto`: `on-request`, workspace write) and asked to run `touch ~/b4-approval-probe.txt`, which writes outside its folder.
- The request card showed "The agent wants to run a command", the command, its folder and Codex's reason, with Allow once, Allow for session and Deny. Allow once from the card left the card, Codex ran the command (the file was made, then deleted after the check), the turn ended "done", and the row's mark cleared.
- A thread with no permission set takes the owner's Codex configuration (D-012); here that turns approvals off, and Codex said "Approval requests are disabled in this session" and ran nothing. That is the configuration, not a fault: the same send with Auto set asked.
