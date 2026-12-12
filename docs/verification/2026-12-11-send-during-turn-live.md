## 2026-12-11: A send during a running turn, live on the Mac and the phone (D-277)

The live checks `docs/verification/2026-12-10-send-during-turn.md` left open: the coordinator, the relay and both screens, with real inference. The Local Mac app was packaged from `blove/send-during-turn` at 804f8dfb (PR 261, merged as d2e3c15; `B4APP_FLAVOR=local B4APP_SKIP_NOTARIZE=1`, Developer ID identity), copied to `/Applications` and its LaunchAgent re-registered and restarted onto the new coordinator. The Compose hub was rebuilt from the same tree (24 migrations applied, `readyz` ok), and the Mac's relay link connected. The Local iPhone app was a Debug build of the same tree on the iPhone 17 Pro Simulator (iOS 26.5), already signed in. Claude Code 2.1.282 and codex-cli 0.166.0, on the owner's accounts. The CLI checks used the app's bundled `agent-workspace`.

| Check | Result |
| --- | --- |
| Claude Code, through the coordinator (CLI) | Pass. A second `turn send` while the first turn ran returned an `itemId` on the running turn; the thread kept one owner turn with the message as its user item. Claude Code had moved `sleep 10` to the background, so its answer came in a wake-up turn (`origin` `task-notification`): "The sleep finished, and the colour is teal. BANANA". |
| Codex, through the coordinator (CLI) | Pass. Sent during `sleep 20`: one turn, the message stored in it, "The colour is blue, BANANA". |
| Codex: a command during a turn (CLI) | Pass. `/compact` during the running command was refused (`command_during_turn`, "A command runs once the turn ends…") and its item stored as `notSent`. |
| Mac: Codex thread | Pass. While the turn ran the composer read "A turn is running. What you send joins it." with Stop beside Send; the message joined the turn, the field cleared, and the turn ended as one group ("1 message · 1 step · 34s", "A monkey ate a BANANA"), the composer back to Send alone. |
| Mac: Claude Code thread | Pass. While the turn was being sent (no native turn yet) the note read "A turn is being sent. Your draft stays here until it finishes."; once running it read "What you send joins it." Sent during the foreground command: one turn, "The 25-second wait finished, and the fruit is mango. BANANA". |
| Phone: Codex thread over the relay | Pass. The same note and Stop beside Send; the message sent from the phone joined the running turn, the draft cleared with no pending bubble left, and the turn ended as one group ("In Paris, I ate a BANANA"). The Mac's earlier refused message showed "Not sent." on the phone too. |

**Found** (D-281 fixes the first, third and fourth in the same pull request; the second is left as the design has it, by the owner's choice)
- **A Codex compaction turn refuses a steer with Codex's own words.** A message sent while `/compact` ran was refused by Codex (`-32600`, `activeTurnNotSteerable`, "cannot steer a compact turn"). The coordinator marked it `notSent` and both apps read it as refused, but the error is `internal` with Codex's message rather than D-277's `steer_refused` shape with words of the app's own.
- **A background shell leaves no open work.** Claude Code 2.1.282 moved `sleep 10` and `sleep 25` to the background by itself. The turn ended with `openWork` 0 while the shell ran, so the thread read finished until the wake-up turn came; D-272 counts background agents, not background shells.
- **The steered message is drawn above the turn's earlier work.** On both screens a message sent during the command sits above the command row and the line Codex wrote before it, though both came first; the stored order is right.
- **A compaction row prints its raw kind,** "contextCompaction", on both screens.

**Not exercised live:** a refusal reaching the phone while its stored item arrives first (fixture-tested, `SendStateTests`); a Claude Code thread from the phone (the relay path is the one the Codex check used); the fallback where a Codex turn ends just before the steer (fixture-tested).
