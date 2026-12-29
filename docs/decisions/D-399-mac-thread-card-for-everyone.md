## 2026-12-28 (the Mac thread: one card, one line, one field)

- **D-399 The Mac's thread is its conversation, one card and one field, for everyone; its header, ••• menu, badge, notices, docked requests and floating question card are gone (amends D-317, D-364, D-365 and D-393).** The eighth and last stage of the redesign (`docs/superpowers/specs/2026-12-27-mac-thread-card-design.md`). The iPhone and iPad are unchanged.
  - **The switch is gone** with what it kept: there is one way a thread is drawn on the Mac.
  - **The thread is not named on its own screen** (the owner's direction). The sidebar's selected row names it, and so does the window, to the Window menu, Mission Control and VoiceOver.
  - **What the ••• menu held** is in the row's menu and in the palette. Delete was not in the palette, and with the sidebar hidden would have had no place, so it is there now, last in the thread's commands. It asks first, in the window the palette was opened over.
  - **One card at a time has one height rule** (`CardRoom`): half the column's room while it works, all but the transcript's 120 pt while it asks.
  - **A conversation that can only be read says that, once, and offers nothing.** An old one whose last turn never ended here would otherwise have said "Lost contact" over a Check again that can find nothing out. What it asked stays in its stored rows and is not shown, since nothing can answer it.
  - **What the iPhone and iPad still draw** (the docked requests, the question card and its chip, the notices, the turn's note) stays shared code that compiles on the Mac, where its rules are tested.
  - **Found by a fresh review of the whole series, and fixed before it is on for everyone** (amends D-391 and D-396; those about what a request says and how it is answered landed with D-394):
    - A message that never reached the agent has no line, so the card says why and offers the fix.
    - An error is said beside a request in view, and stays when the request is answered. Before, a refused message or a failed Stop said nothing while something was asked.
    - Text put back after a refused send, or read from another device, is a message and never the answer to the question in view.
    - A shell command is drawn as one only for the shell's tool. Another tool's `command` is shown with the tool's name and the rest of its input, such as the host it goes to.
    - A Codex approval for the network alone names the host.
    - Typing answers one of several questions the agent does not wait on, as pressing does. A message would have ended the request and lost the answers before it.
    - Stop also waits its second after the `/` list's Choose, which stands in the same place.
    - What was answered so far, which may be secret, is forgotten when its request ends anywhere.
