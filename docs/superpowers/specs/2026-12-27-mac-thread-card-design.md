# The Mac thread: one card, one line, one field: design

Date: 2026-12-27. The Mac's open thread, from under the search to the window's bottom edge, and one badge in
the top row. The iPhone and iPad keep what they have; the iPhone's version is a later design.

"The owner decided" marks what the owner chose. "My call" marks what they have not been asked about or have
only seen in a mockup; those are also gathered at the end.

## Why

The owner's words: "We need to reduce this to what is most important. When I return to a thread, I want to
see the most recent reply, the current status, the steps and current step it is working on, the question it
needs me to answer, the approval it needs from me. I need to be able to take action quickly. I don't need to
know the thread title…, the platform, the location, etc."

Today those five things are in five places: a badge in the header, an activity line in the transcript, a plan
row under it, request cards docked over the field, and a note above the field. The title, the platform and
the folder take the most prominent place of all.

## Goals

- Returning to a thread, the reply, the status, the steps, and anything it needs are all in view, together,
  just above the field.
- An approval or a question is answered where it is asked, in one press.
- One thing changes shape from start to finish. Nothing is swapped for something else.
- When work ends, almost nothing is left behind: one line under the reply.
- Minimal, clean, in the app's own ink, hairlines and type.

## Non-goals

- The iPhone's and iPad's thread. Every stage below leaves their screens as they are.
- Notifications or a Dock count on the Mac. Worth doing, separately.
- New keyboard shortcuts, a new right-panel pane, a density setting, or changes to the new-thread screen.
- Background tasks. They keep their own place in the right panel, and a server left running never holds the
  card.

## Anti-goals

- A Stop button anywhere but the field's round button. The owner: "In all instances, never put the "stop"
  button anywhere else but the chat input button." The palette's Stop turn is a command, not a button. A
  background task's own Stop, in the right panel, stops that task and not the turn; it stays (my call).
- An answer the owner did not mean, because something moved under the pointer.
- Buttons that do nothing, or a state that hides why the thread cannot be used.
- Tool cards, a live count of tool steps, approvals as rows of the transcript, or approvals in place of the
  field. The owner has turned each of these down before.

## Constraints

- The Mac's minimum window is 740 by 600 and the thread's column is never under 480 pt (D-364).
- The transcript code (`DenseTranscript`, `TranscriptView`) and the composer's parts are shared with the
  iPhone and iPad. A change for the Mac is a form the caller asks for, whose default is today's.
- Answers wait one second after anything moves (`AnswerHold`), as they do now.
- Icons come from `Glyph` and `GlyphRole` (D-385); marks from the `StepMark` and `ThreadMark` family (D-339).
- Only `SessionService` writes turns, items and requests. No new column is needed (see Recording).
- Synced and logged data never holds a runtime's raw error text or a secret.

## Approaches

| | Gives | Costs |
|---|---|---|
| **A. Small parts first (the owner's choice)** | The count and the field ship first. The card and the line are built behind a switch that is on only in local builds, so they are used in real threads while the released app stays whole. They ship together, because the end of a turn is one movement from one to the other. What each command's step was starts being recorded alongside, unseen (my call). | Two versions of the thread's lower half exist for a while and must be kept in step with main |
| B. Piece by piece | Something new at every step | For several releases the new card sits beside the old approval cards and notices; the most work thrown away |
| C. All at once | The released app is never half-changed | Nothing ships until everything does, not even the count, which depends on nothing else; problems from daily use come late |

## The thread, top to bottom

```
 (search)                                          the top row, unchanged (D-364)

                         ┌──────────────────────┐
                         │ Sync feels slow. …   │
                         └──────────────────────┘
 Found it. Each push reads the whole change table …

 ┌───────────────────────────────────────────────┐
 │ ✓ Find the slow query                         │  the card, only while there is
 │ ✓ Add an index                                │  work or something to say
 │ ◔ Run the sync tests                          │
 │   swift test --filter SyncTests          0:43 │
 │ · Compare the timings                         │
 └───────────────────────────────────────────────┘
 ( Message            Opus ⌄   ⛨ Accept edits ⌄ ■ )  the field
```

**No header** (the owner decided). The title, the badge, the connection and folder line, the ••• menu and the
hairline under them go. The transcript starts under the top row. The window's title stays the thread's title,
unseen, for VoiceOver, Mission Control and the Window menu. Rename, Pin, Archive and Delete are in the
thread's row in the sidebar, which has them today. The palette has the first three and gains **Delete**, with
the same confirmation, since a thread's row can be out of the list (archived, filtered or in a closed project).
The roadmap's thread header lists the connection, agent, folder and model, so leaving it out needs a recorded
decision.

An archived thread says nothing about it here (my call). It works like any other, as it does today; the
sidebar and the palette's Unarchive say what it is.

## The card

A separate box above the field (the owner decided): the thread's background colour, a 1 pt `rule` hairline,
the field's corner radius, 8 pt above the field. It holds the turn's plan, **every step on its own line, with
requests inside the step that needs them** (the owner decided).

### When it is there

- From the moment a message is sent until its turn ends, and while that turn's agents still work.
- While a question the agent does not wait on is open.
- When something must be said although nothing runs (see Problems).
- Otherwise it is not there at all.

The card belongs to the thread's latest turn.

### Its rows

- **A done step:** a muted tick and muted words.
- **The current step:** the working ring, semibold ink. Under it, the command in progress in mono, muted, with
  its clock at the right. The step wraps to two lines; the command stays on one and is cut at its tail.
- **Pressing a step that has work** opens the commands that already ran in it, beneath, as the line does (my
  call: without it, they would be out of reach until the turn ends).
- **A step to come:** a small dot and muted words, one line.
- **Between commands** the command's row says "Working". The row stays, so the card does not change height.
- **An agent at work** has a line of its own under the steps ("Agent: check the hub's query") with its command.
- **No plan:** one line, "Working", with the command under it. It opens to the earlier commands: the last eight,
  under a row "18 earlier".
- **Just sent:** "Sending", with no command row, until the runtime takes it. **Stopping:** the command's row
  says "Stopping".
- **After the reply, with an agent still going:** the card stays until the agent ends (the finished steps stay
  in it) and then becomes the line. With no plan, what ran is one muted row in the line's words, "3 steps",
  which opens to it. If the owner sends again first, the card moves on to the new turn and the
  older reply gets its line at once, saying "1 agent still working", which settles when the agent ends. From
  then on that agent shows only there. If it asks for something, the request opens on a line of its own in the
  card, by the agent's name.

A runtime may rewrite its plan. The card follows it: rows keep their identity by the step's text, then by its
place.

### Its height

While it works the card takes at most half the height between the top row and the field. When it needs the
owner to answer or approve it may take all of it but 120 pt of transcript. Past that it scrolls inside, as one
scroll, following the current step and resting on whole rows. A command to approve and a plan to approve are
always there in full, never cut, with the buttons after their last line. It must fit in the 600 pt window with
a plan and an approval, which today's 240 pt limit on docked requests would not allow.

### When it needs the owner

The step's mark changes to the pause or question disc and the card's hairline turns to ink. **The dark outline
means one thing: the work cannot go on until you act.**

| What it asks | What opens in the step |
|---|---|
| Run a command | The command, in ink, wrapped, in full. If it is already the row in progress, only the mark changes and the buttons open. The runtime's reason above it, when there is one. |
| Change files | "Change 2 files", then a row per file with its counts; a row opens to its diff. A new file shows its content |
| Go ahead with a plan | "Go ahead with this plan?" and the plan's own text; **Go ahead**, **Keep planning** |
| Read a page, use a tool | What it wants in words, then the address or the input |
| A question | The question in semibold, then its choices |

Buttons are the ones the runtime offers (`RequestChoices`), never more: **Allow once** (ink), **Allow for
session** (quiet), **Deny** (words only). When "for session" covers more than the command shown, a line under
the buttons says what.

- **Where it opens.** In the step whose command or agent asked, where the request names it; else in the
  current step; with no current step, on a line of its own under the steps. The card
  never guesses.
- **Several at once.** Oldest first, one at a time, with "1 of 2" muted at the right. After an answer the next
  one's buttons wait a second.
- **A question's choices** with descriptions are rows; short ones are buttons in a line. One press answers.
  Where several may be picked, they are ticked and **Send answers** sends them. Several questions in one
  request come one at a time, with **Back**, and are sent together after the last.
- **A question the agent does not wait on** (Codex's, D-317) has its own line under the steps with
  **Dismiss**. The outline stays light and the card keeps its working height. It outlives the turn: the turn
  becomes its line as usual, and the card closes down to the question alone, until it is answered or
  dismissed. The floating question card, its Hide, and the hidden question's chip go on the Mac (my call).
- **An Agent Protocol prompt** keeps its rules (D-352): its own choices, its expiry, and the note that a kept
  answer waits for the others.
- **A refusal** (the answer did not arrive, or the request had gone) is said under the buttons.

**Typing an answer.** While a question the agent waits on is in view, the field's placeholder is "Or type your
answer" and Send answers it.

- **A draft begun before the question came stays a message** (my call). The card then says, muted, under the
  choices: "What you've typed will be sent as a message." Emptying the field makes the next text an answer.
- With several questions, the text answers the one in view and moves on. Where several may be picked, it goes
  with what is ticked. If the request has gone, the text stays in the field.
- A question the agent does not wait on takes an ordinary message, which already answers and closes it
  (D-317). The placeholder is the same, unless an approval is open too; then it is "Message". Such a message
  ends them all, so where several are open, or one asks several, the text answers the one in view alone, also
  while an approval is open.
- It never applies to an approval, an Agent Protocol prompt or a secret question, whose secure field is in the
  card. There the placeholder is "Message without answering" where the agent takes messages, else "Message".
- The request's own answer already takes free text, so no new command is needed.

**Where the content comes from**

- A request names its command by a different key per runtime (`toolUseId`, `itemId`, `callId`), matched to the
  item's native id. An Agent Protocol prompt names none.
- A Codex file change's files and diffs are on its item, not on the request; the counts are worked out from
  them. Claude's edits arrive as a request to use a tool, and are told by the tool's name; the change is built
  from its input. With neither, the card says "Change files" and the path it has.
- Claude's plan arrives as a request to use `ExitPlanMode`. **Go ahead** lets this turn leave plan mode and
  leaves the thread's permission alone, as D-313 has it, so the field still says Plan mode. **Keep planning**
  declines it, and should tell Claude to keep planning, where today it hears only "User declined".

**Checked live on 2026-12-27** (Claude Code 2.1.358, Codex 0.178.0). The plan's whole text is in the
`ExitPlanMode` request (`input.plan`), and Claude reads the words a refusal carries: told to keep planning, it
stays in plan mode and asks what to change. Codex takes typed text for a question that lists choices, and marks
such a question `isOther`. A new file's `diff` is the file's content with no `+` before its lines, and its
change says `kind.type: "add"`, so every line of it counts as added.

### Problems

The steps stay, so it is clear where the work stopped, and the card says one thing in plain words with what
fixes it.

| | Words | Buttons | Outline |
|---|---|---|---|
| The runtime is retrying | "Connection problem. Trying again." in the command's row; other words when it is not the connection | none; it clears when work moves again | light |
| Signed out | "Codex is signed out" / "Sign in, then send a message to continue." | Sign in | ink |
| Lost contact, outcome unknown | "Lost contact with Codex" / "It may have finished this step, or still be running. Move on to send a new message." | Check again, Move on (today's Abandon turn) | ink |
| Claude must restart | "Claude has to restart to use the new settings", and which agents that ends | Restart and send. The message is back in the field, and this button sends it | ink |
| Folder gone, after a message was refused | "This thread's folder is gone" and its path, the only time a thread shows its folder | New thread, which takes the message with it | ink |
| The runtime's session is gone, or the account changed | Today's words from the continuity banner | New thread | light |
| A connection turned off | Today's reason | Open Connections | light |
| Read-only history | Today's reason | none | light |
| Any other error that is not a turn's failure | The error's message, with **Details** | Its remedy, if it has one, and Dismiss | light |

- **When several hold, one is said**, in this order: lost contact, since nothing can be answered then; a
  request, which can still be answered when its connection is off; what stops a new message (folder, session,
  connection, read-only); the turn's failure; any other error. The next one shows when the first is settled. An error is the exception:
  something you just did came to nothing (a message was refused, Stop did not arrive), so it is said beside a
  request too (D-399).
- **A turn that failed keeps the card while a button here can fix it**, until the fix works or another message
  is sent. It then becomes the line. A failure with nothing to press, such as a usage limit, becomes the line
  at once (my call).
- After a relaunch the card returns from what was recorded: the thread's latest turn failed for being signed
  out, and the connection still is.
- **Retrying is new.** The runtimes already say an error will be retried, but the app ignores it and shows a
  lasting error. On the Mac it becomes a passing state of that thread, cleared by its next event.
- The iPhone's own notices (its link, a send that may not have arrived) are not the Mac's and are untouched.

## The line

When the work ends **the card becomes the line, under the reply** (the owner decided).

```
 Sync is fast again: 40 ms, down from 2.1 s. …

 ✓ 4 steps · 2 messages · 2m 10s ⌄
```

- **It counts plan steps when there was a plan** (the owner decided), else each command or edit, by the
  counting rule the app has. It then counts the messages that folded away, and says how long the turn took.
- **The mark says how it ended.** A tick when it finished; a dash when it was stopped or left steps open; an
  exclamation mark in ink when it failed; a broken ring when nobody knows.

| Ended | The line |
|---|---|
| Finished | ✓ 4 steps · 2 messages · 2m 10s |
| Finished, its own list incomplete | – 3 of 4 steps · 2 messages · 1m 38s |
| Stopped | – Stopped · 1 of 4 steps · 1 message · 48s |
| Stopped before it began | – Stopped · 3s |
| Failed | ! Usage limit reached · 1 of 4 steps · 1 message · 52s |
| Outcome unknown, moved on | ◌ Outcome unknown · 1 of 4 steps · 1 message |
| Agents still working after a newer message | ◔ 1 agent still working |
| Finished and only replied, or only thought and replied | no line |
| Finished with no reply | the line, under the owner's message |
| Never sent | no line; "Not sent." as today |

- Only the failure's words are red. They are a short phrase of ours, true to the cause: a usage limit, a rate
  limit and a billing problem are different phrases. "Failed" when the cause is unknown. Opened, the line gives
  the cause a sentence. When a usage limit's reset time is known from the connection's usage and has not
  passed, the line says it: "Usage limit reached, resets 4:30 PM" (my call).
- The notes "Turn stopped.", "Turn failed." and "Turn ended." go on the Mac. "1 failed" and "1 declined" leave
  the line; those marks are on the commands inside.
- **When work ends early, the last thing it wrote stays in view.** Today it folds away and leaves no reply.
- **Opening.** Pressing the line opens it **below**: the steps, each with its mark, and each opens to the
  commands that ran in it, and a command to its output as today. The messages it wrote along the way are in
  their places among the steps. With no plan it opens to the last eight commands under "18 earlier". The line
  keeps its place on screen; if what opens would fall below the view, the thread scrolls just enough to show
  it, never moving the line above the top.
- **Order in a turn, closed:** the owner's messages, the visible replies, the line, system notices.
- **Show in Transcript**, from a background task, opens the line, the step and any agent above the row it wants.
- A thread from before recording began has no steps for its commands: it opens to a plain list, with the plan
  above it, and its line still counts the plan's steps.

**Only this turn's steps count.** Claude keeps one list for a whole session, so a turn's list can hold steps
finished in earlier turns. The line and the card leave out steps that were already done when the turn began. A
turn that never touches its list has no plan, and counts commands.

## The field

**The model and the permission are inside the field, beside the one round button** (the owner decided).
Nothing sits under the field in a thread. The new-thread screen keeps its row (D-356), since the folder and
the agent are chosen there.

- **Two pickers, each with its own words, arrow and menu**, listing what `ComposerPickerMenu` lists now.
  Unchosen, they say "Default model" and "Permissions". An agent with nothing to choose (B4, Agent Protocol)
  shows neither. The field does not name the agent: the placeholder is "Message".
- **One row always; the permission shrinks to its shield** (the owner decided). It does so when the text would
  have less than 200 pt, and its tooltip and spoken name still say it in full. The model keeps its name.
- **A permission that never asks always keeps its words, in ink**: Claude's Bypass permissions and Codex's Full
  access. There a long model name is cut at about 96 pt instead (my call).
- Whether it is tight depends on the width and the choices, never on the draft or on what the thread is doing,
  so the field does not change shape as someone types or as work starts and ends.
- A message too long for the row makes the field taller, as now, with the controls on its last row. It grows
  at once, with no animation.
- **Changed while a turn runs**, the choice applies to the next turn. The menu is headed "From the next turn"
  and the changed picker's tooltip and spoken name say "next turn" until then. The words show in the row too
  where there is room, and never cause the permission or the model to shrink.

**The one button.** Send when there is text that can go, as a message or as an answer; else Stop while there
is work to stop; else a quiet Send that cannot be pressed. This replaces Stop and Send side by side (D-277).

- Where the agent cannot take a message now (a B4 or Agent Protocol turn, or a turn being sent, stopping or of
  unknown outcome), it does not turn into Send. The draft waits.
- With a draft typed, Stop is reached by clearing the text or by the palette's Stop turn.
- After a send it becomes Stop at once, but cannot be pressed for at least a second, so a double press cannot
  stop what was just started, nor until the runtime has named the turn, before which there is nothing to stop.
- While only agents still run, it is Stop and stops them, as today.

## The count

With the sidebar hidden, nothing in the window says another thread is waiting. The sidebar's button in the top
row then becomes **a mark and a number; clicking opens the sidebar to answer** (the owner decided).

- **It counts the cards the sidebar would show, other than the open thread**: threads that need the owner by
  `SidebarLayout.isCard`, within the chosen connection. A card the owner has hidden is not counted (my call:
  the click must show what was counted).
- The mark is the most pressing one, in `ThreadState`'s order: approval, question, failure.
- At zero, and whenever the sidebar shows, it is the plain sidebar glyph.
- The click also releases a pressed tile, so the cards are there.
- The tooltip and the spoken value name the thread: "Release checklist wants to run a command, and 2 more".
- It fades in and out. The search gives way to its width as it does on the right.

## Motion

"Magic motion", in the owner's words, and "very subtle". One card changes shape and is never replaced.

- Its bottom edge sits above the field and moves only when the field changes height. Its top edge moves, with
  the conversation, as one sheet, on one spring: `.smooth(duration: 0.35)`. The rows are laid out at full
  size, held to the bottom edge, and clipped, so the buttons are in place as the gap opens.
- Words fade where they stand, about 0.2 s: the old goes, then the new comes. They never slide, roll or type.
  A command stays up for at least a second before the next replaces it.
- A step keeps its row and its mark from first to last. The ring closes and becomes the tick.
- An approval opens a gap under its command. Everything above rises and everything below stays. An answer runs
  it backwards, and the pressed button goes first.
- **At the end** the last mark lands on a still card. After half a second the outline and the other steps go,
  the card closes to the height of the line, and that mark is the line's, whether a tick, a dash, an
  exclamation mark or the broken ring. The folded messages leave in the same movement, so the reply travels
  once. With no plan, "Working" and its mark become the line the same way.
- **With no line to become** (it only replied), the card fades and closes. **With the end of the thread out of
  view**, because the owner has scrolled up, the card fades and closes and what they are reading stays still.
- The next change can turn a running one round without a jolt.
- **Reduce Motion:** places change at once; words, marks and colours fade; the ring stands still.
- No bounce, glass, matched geometry or morph between separate views.

Answers are held for a second after any change that moves them: a request arriving or leaving, the plan
changing, a step opening, a problem appearing, the field changing height, a resize, and the card's own spring.

## Recording

Nothing today says which step a command ran in, and it cannot be worked out later: a turn's plan is one item,
replaced whole. The facts below go in payloads the coordinator already stores and syncs, so there is no
migration, no hub release and no new command.

1. **The step.** Each tool item, message and thought of a turn with a plan carries the step it belongs to, its
   text and place: the step in progress or, with none in progress, the last one that was. Items from before
   the plan belong to the first step and items after the last step ends to the last; those two are read that
   way, not written. An agent's own steps follow the call that started it.
   - A runtime's later writes replace an item's payload. Today's rule for `backgroundTaskId` keeps one key, on
     tool items only; the step has to be kept on messages and thoughts too.
   - It is rewritten in one case: a command Claude sends in the same message as a change to its list belongs to
     the new step, although its row opens before the change takes effect.
2. **Why a turn failed.** A cause of ours, finer than today's error codes, which put usage limits, rate limits
   and billing together. It is kept with the owner's message of that turn, since a new row in the transcript
   would show on the iPhone at once, under a key of its own (the iPhone reads `sendFailure`). Never the
   runtime's words. A turn the runtime started has no such message, and says "Failed". B4 failures may say
   only "Failed" at first.
3. **What the turn was sent with**: its model and permission, on the same message, so "next turn" is right
   after a relaunch.

No screen shows any of this yet. One place would: an opened step with nothing better to show prints its raw
payload, on the iPhone too. That view leaves these keys out in the same change; an iPhone still on an older
build may show one there.

## Accessibility

- The card is one group: "Step 3 of 4, Run the sync tests, running". Its rows are read in order; an open row
  says so. The clock is not read out each second.
- A request arriving is announced as now, by its title. Focus stays where the owner is; it never
  jumps to the buttons.
- After an answer, focus goes to the next request, or to the field.
- The line is one button: "Finished. 4 steps, 2 messages, 2 minutes 10 seconds. Collapsed."
- The mark's meaning is always spoken, since the drawing alone carries it.
- Everything is reached by the keyboard, in reading order: transcript, card, field.

## Building it

1. **The count.** Ships alone.
2. **The field**: the pickers and the one button, with what each turn was sent with. The notices, the note and
   the docked cards above it stay as they are. The hidden question's chip moves to its own row above the field
   until the card lands.
3. **Recording** the step and the cause of a failure. Ships alone and shows nothing. It does not wait for the
   field: the sooner it runs, the more threads open by step later.
4. **The card and the line, behind the switch**: working and the line first, then approvals and questions, then
   problems. With the switch on, today's docked cards and notices stay until the card takes each one over, so
   nothing the owner needs is ever missing.
5. **The switch goes on for everyone**, and in the same change the Mac's header, badge, turn note, running line,
   docked cards and the switch itself are removed.

**The switch** is one value on the model, off unless the Mac app turns it on, which it does in a local build. An
environment variable forces it either way. Tests that want it ask for it. With it off, the thread is today's
with the new field.

**The checks that matter**

- The live checks named under Typing an answer, before stage 4's approvals and questions.
- At every stage the iPhone's layout tests and the shared transcript's tests pass unedited.
- A pure rule gives the card's rows, open request and problem from the thread's data, tested without views; so
  do the line's words, the field's fit and the count.
- Every row of the tables above in light and dark, at 480 and 720 pt, and the plan with an approval in the
  740 by 600 window.
- The reply's place on screen is followed frame by frame as a turn ends: it moves one way, once.
- Used for real, with Codex and with Claude, by the owner in the local build, before stage 5.

## Records to amend

New decisions, taken when each stage opens its pull request, that amend: D-061, D-224 and D-356 (what the
field holds, and the row under it), D-223 and D-255 (the line's place and that both apps draw one), D-243 (the
plan as a transcript row), D-261 (what the line counts), D-274, D-276, D-277 and D-282 (open work, partial
replies, the two buttons), D-313 (what Keep planning tells Claude), D-317 (the question's card and chip),
D-339 (the line's marks), D-364 and D-365 (the ••• menu by the title, the toggle). `AGENTS.md`'s layout
section changes with them.

## Left to the builder

- Names, files and types; how the step is matched when a runtime rewords it; how steps finished in earlier
  turns are recognised.
- How the card is laid out and clipped, and how the finished card and the line hand over, within Motion.
- How the old Mac pieces and the new share the request's body, answers and drafts while both exist. An answer
  half filled in must survive the card redrawing.
- The exact words where a table says "today's".
- Spacing inside the card, from the app's scale.

## Calls made here that the owner has not decided

What is on screen:

- A background task keeps its own Stop in the right panel, the one Stop outside the field's button.
- The card also appears when nothing runs, if something is wrong or a question is open.
- Steps in the card open to their commands, and with no plan "Working" does.
- A failure with nothing to press becomes the line at once; one with a button keeps the card.
- A usage limit's line gives its reset time when it is known.
- An archived thread says nothing about it. Delete is in the sidebar's row menu and, newly, the palette.
- The floating question card's Hide goes. A question the agent does not wait on stays until answered or
  dismissed.
- Never-asks permissions keep their words, and a long model name is cut instead.
- Until the iPhone's design, the same turn can say "4 steps" on the Mac and "11 steps" on the iPhone.

What a press does:

- While a question is open, typing answers it, except a draft begun before it came, which stays a message.
- With text typed, Stop is reached by clearing it or by the palette. Where the agent cannot take a message, the
  button stays Stop.
- Go ahead on a plan lets this turn carry it out; the thread stays in Plan mode for the next message, as now.
- Hidden cards are not counted, and clicking the count releases a pressed tile.
- What each command's step was starts being recorded before the card exists.
