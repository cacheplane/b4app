# Where the time went: design

Date: 2026-12-28. Status: approved by the owner on 2026-12-28. A small change to the Mac's thread: the steps under a
finished turn's line. The mockup is idea 4 in `2026-12-28-polaris-ideas/five-ideas.html`.

## Why

A finished turn says "4 steps · 2m 10s" but not which step took the time. The owner chose this idea from the
mockup: each step shows when it ran and for how long, and the longest stands out.

## Goals

- See the slow step without opening any of them.
- Steps that add up to the turn's own time.

## Non-goals

- The iPhone and iPad, whose finished turns are not drawn as steps of a plan.
- The card of a turn still at work, and turns with no plan.
- Times for individual commands, which have their own already.
- Comparing one turn with another.

## Anti-goals

- A time that is a guess. Where it is not known, nothing is drawn.
- Making the opened line taller.

## Approaches

| | Gives | Costs |
|---|---|---|
| **A. From one step's first work to the next's (my pick, which the owner accepted)** | Works for turns already recorded, includes the agent's thinking, adds up to the total | A few seconds of thinking at a change of step can fall on the step before |
| B. Add up the commands' own times | Exact for commands | Leaves out thinking, so a step that was all thinking reads as nothing |
| C. Record each step's start and end | Exact | New stored data, for new turns only |

## What it does

Each step's row gains, at the right, a slim track and its time, such as "1:05". The track is the whole turn, and
the bar on it is when that step ran.

- **The first step** starts when the turn does, and **the last** ends when the turn does. So the last one includes
  writing the reply.
- **A step the agent came back to** has a bar for each stretch, and its time is their sum.
- **A step with no recorded work** has no bar and no time. Its time counts with the step before it.
- **The longest step** is in ink. The rest are muted, as today. On a tie, none is. With only one timed step there
  is nothing to compare, so no bars and no times are drawn (my call).
- **Time spent waiting for the owner** counts in the step that asked. The app does not keep enough to show it
  apart.

A narrow column drops the track first, then keeps the time; the step's words always have at least half the row
(my call).

**Where there are no times** the steps look as they do today: turns from before 2026-12-27, when work began to be
filed under its step; turns with no work filed under any step; turns whose own length is not known; and turns whose agents are still working.

**Spoken.** "Run the sync tests, done, 1 minute 5 seconds", and "longest step" on that one.

## Building it

One pull request, in `WorkspaceUI` only. A pure rule works out the stretches from the items `TurnPlan` files under
each step (their recorded `planStep` and `createdAt`) and the turn's start and end. `DenseTranscript.PlanRow`
carries the result and `PlanStepRow` draws it. Nothing new is stored or synced.

**Checks:** the rule for work before the first step, a step returned to, a step with no work, a tie, one step, a
stopped and a failed turn, an old turn, and a clock that went backwards; that the times add up to the turn's, but
for rounding; the iPhone's transcript is unchanged; pictures in light and dark at 480 and 720 pt; and a look at real
Codex and Claude turns, since the two may stamp a message at different moments.

## Left to the builder

The track's width, and the least width of a bar for a very short step.
