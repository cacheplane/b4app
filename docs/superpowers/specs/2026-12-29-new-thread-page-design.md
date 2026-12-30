# The new-thread page: design

Date: 2026-12-29. Status: approved by the owner on 2026-12-29. The mockup is `2026-12-29-new-thread-page/mockup.html`.
Builds on the horizon (D-412, D-413, D-415) and on plan progress in the list (D-410).

## Why

The new-thread page has a horizon in the sky's colours, and always the same words and options. The owner wants it quiet at rest,
alive when they start to write, and on the Mac a view of the work going on. The iPhone felt cluttered.

## What the owner chose

1. **At rest, only what matters:** the greeting, the field, the horizon. No line under the greeting. No options under the
   field.
2. **Gather:** as they start, the light runs down from the horizon and settles under the field, and the options come in:
   under the field on the Mac, inside it on the iPhone. A press outside the field plays it backwards.
3. **The greeting follows the time of day, with a variety for each part of it, and tells them what their
   projects and agents are doing.** On the iPhone it is the page's title, in place of "New thread", and there is no
   headline over the field.
4. **On the Mac, a capsule for each project with work in it**, resting on the horizon, each opening on its own. No total. When
   they don't all fit: as many as fit, then a "+3" capsule for the rest. **None on the iPhone.**

They turned down: weather, moon and stars, sparks, strands, a breathing or brightening light, a sun that shows progress, one
line of changing text, a total, capsules on the iPhone, and the iPhone's options under the field (crowded by the glow), over it
or in the title.

"The Mac" here includes an iPad at full width; "the iPhone" is any compact width.

## The greeting

A small set for each part of the day, so the page does not always say the same thing:

| Hours | Greetings (the plain one first) |
|---|---|
| 5 to 7 | Early start · Up with the birds · Quiet hours · First one up · A clean slate |
| 7 to 12 | Good morning · What's first? · Fresh start · Where to begin? · Coffee first? · Big plans? |
| 12 to 16 | What's next? · Good afternoon · Back at it · Second wind? · On a roll? · What else? |
| 16 to 18 | Wrapping up? · Home stretch · One more thing · Loose ends? · A quick one? |
| 18 to 22 | Good evening · After hours · Evening shift · Side project? · Something fun? · One for tomorrow? |
| 22 to 5 | Still up? · Night owl · Midnight oil · Can't sleep? · One last idea? · The quiet shift |

And five for particular days: "Fresh week" (Monday, 7 to 12), "Friday finish?" (Friday, 16 to 18), "Happy Friday" (Friday, 18 to 22),
"Weekend project?" (Saturday and Sunday, 7 to 16), "Ready for Monday?" (Sunday, 18 to 22).

Others come from the owner's projects and agents ("hub" stands for the project's name, "3" for the count):

| When | Greetings |
|---|---|
| A thread needs the owner | hub needs you · hub has a question (only for a question) · One needs you · 3 need you |
| A thread failed, unread | hub hit a snag · One hit a snag · 2 hit a snag |
| Threads finished, unread | Fresh from hub · hub wrapped one up (exactly one) · 2 just landed (in the last hour) · 2 finished overnight (after 22:00, said before noon) · 2 finished (otherwise) |
| Agents are working | hub is on it · Busy in hub · 4 agents on it · One agent on it (no name to say) · hub, nearly there (a plan three quarters done) |
| None of these | All quiet · All caught up · A blank page |

**Which one,** the first that applies:

1. **News:** something that needs the owner, then a failure, then something finished, if no greeting has told them of it yet.
   Each piece of news is told once; after that the page goes back to the others.
2. **The day's own,** the first time the page opens in its hours that day.
3. **About one time in three, the work:** one of "Agents are working" or "None of these", whichever is true.
4. **The hours' set.** The page goes through it in a shuffled order, using each one before any comes again.

Never the same one twice running.

- It is picked as the page opens and stays while the page is open, with one exception: words about the work that stop being true
  fade to the hours' plain greeting. Nothing newer takes their place while the owner is there.
- **Always true:** words about the work come from the states the thread list shows, never a guess. Until the list has loaded, or on
  an iPhone that cannot reach the hub, there are only clock greetings; an offline Mac's agents are not called working.
- A thread in no project, more than one project in the same news, or a name too long for the iPhone's title gets the words
  without a name. A thread's title, a command or a path is never in a greeting.
- A turn the owner stopped is not news, and a card they hid does not need them. With no name to say, one is "One".
- It is only words: pressing it does nothing.
- The device keeps what it has shown only while the app runs. Nothing is stored or synced.
- The clock ones claim nothing the app does not know.
- **To add one:** at most 18 characters from the clock and 22 about the work, name included, so it is whole in the iPhone's title. A
  test holds this.
- VoiceOver says "New thread" with it, since the greeting alone does not name the page.
- The UI tests look for the page by its identifier, not by its words.

## Starting

- **When:** a click or tap in the field, or the first character, whichever is first. The cursor is already in the field when
  the page opens, so opening it does not start this.
- **The light:** in about 0.9 s the bright spot runs along the line as it folds down to the field's lower edge, and stays as a soft
  light there while the owner writes, however long the draft gets. Today it sinks away (D-412).
- **The options:** the folder, model and permission come in one just after another as the light arrives.
  - *The Mac:* under the field. Their room is kept, so the field does not move.
  - *The iPhone:* inside the field, on a second line under the text, beside Send. The field grows upward by that line in the
    same movement, and nothing stands between it and the glow. A longer draft grows it further, as now, with the options
    staying at its foot. Where they don't fit, the folder's and model's names are cut short, and then the permission becomes
    its shield, unless it is one that never asks (the Mac thread's rule, `FieldFit`). At the accessibility text sizes they
    stack.
- **The capsules** fade as it starts.
- **Back to rest:** a press anywhere outside the field and its options plays it backwards: the options leave, the light runs
  back out to the horizon, and the capsules settle on it as it lands. On the iPhone the keyboard goes away with it. Esc does the same.
  Words already typed stay in the field, and a press in it starts again.
- Opening one of the options' menus, choosing in it or closing it is not a press outside.
- A draft that already has text opens as started, without the motion.
- The options are also there whenever they are needed to fix something: a start that failed, or a reason Send is off. With
  VoiceOver or Tab they can always be reached.

## Capsules (the Mac)

- **Which:** one for each project (environment) that has a thread working or needing the owner, by the list's own rules
  (`ListLayout.groups`, `Attention`), with "No folder" last. A card the owner hid does not count as needing them. An "agent"
  is a thread; its sub-agents are not counted.
- **At rest:** a ring, the project's name, and the number of agents if there are two or more. The ring turns slowly, and
  fills as far as its agents' plans have got. An agent without a plan reports no progress, so with no plans it only turns.
- **Needs the owner:** that project comes first, and the thread list's own mark takes the ring's place (blue for an approval
  or a question, red for a failure). "+3" takes the mark if a project behind it needs them.
- **Open:** a click opens it and the others make way. It lists each agent with its ring or mark, its title, and what it is
  doing ("Running the tests") or wants ("Wants to run a command"). Never a command or a path. Pressing a row opens that
  thread; the draft is kept. Nothing is approved here. A long list scrolls.
- **Closing:** a press anywhere outside it, or Esc, closes it and brings all the capsules back. A press in the field closes it and
  starts writing.
- **Finishing:** the capsule widens to say "Fix the login bug finished" for about 2.5 s, then shrinks back; two at once say
  "2 finished". With its last agent done, the capsule goes. With no work there are none.
- **Order:** the projects that need the owner, then by name. Nothing changes place while one is open or under the pointer.

## When things differ

- **Increase Contrast or Reduce Transparency:** no light, as now. The options still come in; the capsules have a solid fill.
- **Reduce Motion:** fades only, and rings that stand still.
- **Too little room** (the horizon's own rule): no horizon and no capsules.
- **VoiceOver:** a capsule is a button ("hub, 2 agents, one needs you", expanded or collapsed). A finish is not announced.
- The rings stop when the window is not in front. Nothing else moves by itself.

## Approaches

| | Gives | Costs |
|---|---|---|
| **A. Build on what the list already has (my pick)**: its groups, marks and plan progress, and the popover's read for an open capsule's steps | Always agrees with the list; nothing new to sync | An opened capsule's steps can fill in a moment later |
| B. A new "work overview" from the coordinator | Everything in one read | A second source that can disagree with the list |

## My calls, to check

- The light stays while writing.
- A press outside rewinds even when something is typed, and keeps the words.
- A failed thread counts as needing the owner. Rows open the thread; approving stays in the thread and the list.
- The greetings, their hours, and the days that have their own.
- News is told once, and the work about one time in three, so the page stays varied.

## Building it

Two pull requests, once the combined horizon (#510) has merged, and for the second also list progress (#504):

1. **The page:** the greeting, the iPhone's title, Gather and the options. Amends D-412 (the light no longer sinks away) and D-356
   (the options are not always there, and on the iPhone they are in the field).
2. **The Mac's capsules.** Amends D-412 (something moves at rest). The light itself still says nothing (D-413).

Each rule is pure and tested first: the greeting at each hour and for each state of the work, when the page is started and when it rests, which capsules in what
order, and what fits. Pictures in both appearances on the Mac, iPad and iPhone, at rest and started, with one, three and seven
agents. The owner sees each one running before it merges.

## Left to the builder

Sizes, blur and springs, tuned on screen against the mockup.
