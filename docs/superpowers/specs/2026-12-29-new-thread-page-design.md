# The new-thread page: design

Date: 2026-12-29. Status: waiting for the owner's approval. The mockup is `2026-12-29-new-thread-page/mockup.html`.
Builds on the horizon (D-412, D-413, D-415) and on plan progress in the list (D-410).

## Why

The new-thread page has a horizon in the sky's colours, and always the same words and options. The owner wants it quiet at rest,
alive when they start to write, and on the Mac a view of the work going on. The iPhone felt cluttered.

## What the owner chose

1. **At rest, only what matters:** the greeting, the field, the horizon. No line under the greeting. No options under the
   field.
2. **Gather:** as they start, the light runs down from the horizon and settles under the field, and the options come in there.
3. **The greeting follows the time of day.** On the iPhone it is the page's title, in place of "New thread", and there is no
   headline over the field.
4. **On the Mac, a capsule for each project with work in it**, resting on the horizon, each opening on its own. No total. When
   they don't all fit: as many as fit, then a "+3" capsule for the rest. **None on the iPhone.**

They turned down: weather, moon and stars, sparks, strands, a breathing or brightening light, a sun that shows progress, one
line of changing text, a total, and capsules on the iPhone.

"The Mac" here includes an iPad at full width; "the iPhone" is any compact width.

## The greeting

"Early start" (5 to 7), "Good morning" (7 to 12), "What's next?" (12 to 16), "Wrapping up?" (16 to 18), "Good evening" (18 to 22),
"Still up?" (22 to 5). It is picked as the page opens and does not change while it is open. VoiceOver says "New thread" with it, since the
greeting alone does not name the page.

## Starting

- **When:** a click or tap in the field, or the first character, whichever is first. The cursor is already in the field when
  the page opens, so opening it does not start this.
- **The light:** in about 0.9 s the bright spot runs along the line as it folds down to the field's lower edge, and stays as a soft
  light there while the owner writes. Today it sinks away (D-412).
- **The options:** the folder, model and permission slide in under the field, one just after another, as the light arrives. On
  the Mac their room is kept, so the field does not move. On the iPhone the field rises by their height, in the same
  movement.
- **The capsules** fade as it starts.
- **Back to rest:** with the field empty, by Esc, a press on the empty space, or putting the iPhone's keyboard away.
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
  thread; the draft is kept. Nothing is approved here. A press elsewhere, or Esc, closes it. A long list scrolls.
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
- The iPhone's field rises a little as the options arrive, rather than leaving a gap under it at rest.
- A failed thread counts as needing the owner. Rows open the thread; approving stays in the thread and the list.
- The greetings and their hours.

## Building it

Two pull requests, once the combined horizon (#510) has merged, and for the second also list progress (#504):

1. **The page:** the greeting, the iPhone's title, Gather and the options. Amends D-412 (the light no longer sinks away) and D-356
   (the options are not always there).
2. **The Mac's capsules.** Amends D-412 (something moves at rest). The light itself still says nothing (D-413).

Each rule is pure and tested first: the greeting at each hour, when the page is started and when it rests, which capsules in what
order, and what fits. Pictures in both appearances on the Mac, iPad and iPhone, at rest and started, with one, three and seven
agents. The owner sees each one running before it merges.

## Left to the builder

Sizes, blur and springs, tuned on screen against the mockup.
