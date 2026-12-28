## 2026-12-27 (the Mac thread: one card, one line, one field)

- **D-394 On the Mac an approval or a question opens in the step that needs it, and a question can be answered from the field (amends D-317 and D-343 for the Mac thread; builds on D-393).** The fifth stage of the redesign (`docs/superpowers/specs/2026-12-27-mac-thread-card-design.md`), behind the same switch. The iPhone, the sidebar's cards and the popovers are unchanged.
  - **Where it opens.** By the item it names: in the agent's row that asked, else the step that item was recorded in (D-392), else the current step, else on a line of its own. With no plan its own words take the place of "Working".
  - **What is approved is never cut.** The whole command, plan or input is there, with the buttons after its last line. The card then takes all the room but the transcript's 120 pt, and scrolls.
  - **What the card adds to what the runtime says:** the folder, only when the command would run outside the thread's; the host it wants to reach; what Codex's wider file permission opens; and what "for session" covers when that is more than the command shown. A tool's input is shown whole, as JSON when it is not one text.
  - **One at a time**, oldest first, with "1 of 2". An Agent Protocol prompt whose answer is kept gives way to the next (D-352). Every answer waits a second after something moves it; a tick moves nothing.
  - **The field answers a question the agent waits on**, and nothing else: not an approval, a prompt or a secret. A draft that was there when the question came stays a message, and the card says so, until the field has been emptied. After leaving the thread and coming back, a draft counts as such: being sent as a message is the safer mistake.
  - **Either button sends the whole answer.** Where several may be picked, Send answers takes what is ticked and what is typed for the question, as the field's own button does; a draft that is a message stays in the field.
  - **A question the agent does not wait on** (Codex's) has a line of its own and a light outline, and stays after its turn. An ordinary message still answers it, by D-317.
  - **"Keep planning"** tells Claude just that. Before, it heard "User declined".
  - With several questions the middle ones say **Next** where a button is needed; only the last says Send answers.
