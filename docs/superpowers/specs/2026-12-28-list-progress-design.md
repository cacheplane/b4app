# Progress in the thread list: design

Date: 2026-12-28. Status: approved by the owner on 2026-12-28. A medium change to the rows of working threads, in the
Mac's sidebar and the iPhone's and iPad's list. The mockup is idea 3 in
`2026-12-28-polaris-ideas/five-ideas.html`; it shows short plans on the Mac only.

## Why

Every working thread has the same spinner, so one that is nearly done looks like one that has just begun. The owner
chose this idea from the mockup: the plan's steps, as a strip in the row.

## Goals

- Tell nearly finished from just started without opening the thread.
- The strip and the thread's own card count the same steps.

## Non-goals

- Cards, whose job is what the thread asks, and threads that are not working.
- The widget, the popover and the hub's notifications.
- An estimate of the time left: steps are not equal, and the strip does not claim they are.

## Anti-goals

- Titles that shift as steps finish.
- A second thing moving in a row.
- A strip that looks finished while the thread still works.

## Approaches

| | Gives | Costs |
|---|---|---|
| **A. Read the plan each device already has (my pick, which the owner accepted)** | No new synced data and no change to the hub | The Mac and the phone each need the reading added |
| B. Store the count on the thread | A simple read | A change to the Mac's, the hub's and the phone's storage for something already there |

And for the look, a strip of one width (accepted) over a count such as "3/5", which is exact but slower to take in.

## The strip

Always 40 pt wide and 4 pt tall (my call), however many steps there are.

- **2 to 8 steps:** a segment each. Done is muted ink, now is the working lime, to come is faint.
- **9 or more:** one bar, filled as far as the steps done, with the step under way in lime at its end, never less
  than 3 pt wide.
- Steps an earlier turn finished are left out, since Claude keeps one list for a whole session.

**When it shows.** The latest turn is running, its plan has at least two steps, the first has begun, and not all are
done. Otherwise the spinner is there as today: no plan, a one-step plan, every step done while the reply is written,
or a finished turn whose agents still work (my calls). If the agent closes one step before it opens the next, the
next one is drawn as under way, so the strip does not flicker.

**On the Mac** it takes the spinner's place at the right margin, after the task marker. The step under way breathes
gently, since nothing else in the row moves. When the strip first appears the title has about 30 pt less room; after
that, nothing shifts.

**On the iPhone and iPad** the spinner stays in front of the title and the strip goes after the task marker, before
the time. The strip is still, because the spinner already moves. At the accessibility text sizes it is left out, so
the title keeps its room (my call).

With **Reduce Motion** nothing breathes. A step finishing changes colour where it stands, over 0.2 s.

**Spoken.** "Working, step 4 of 5", on both, at every text size. So colour is never the only sign.

## Limits to know about

- I have not measured how long real plans are. Eight comes from what fits in 40 pt; the first check below settles it.
- If an earlier turn finished a step and this turn does it again, the list leaves it out once it is done, while the
  thread's card counts it. That should be rare.
- The phone is as current as its sync.

## Building it

One pull request.

- `WorkspaceProtocol`: one pure rule from the turn's plan and the plan before it to "done, under way, total", so both
  devices agree. `ThreadActivity` carries it as an optional field. Sub-agents' plans are not read.
- `WorkspaceStorage` and `WorkspaceMirror`: their thread queries read those plans, only for a thread whose latest turn
  is running, so the rest of the list costs nothing more.
- `Coordinator`: publishes `thread.updated` when a plan's count changes, not on every rewrite of it.
- `WorkspaceMirror`: a changed plan marks its thread as changed.
- `WorkspaceUI`: the strip, its sizes in `SidebarMetrics`, and the spoken words.

No migration and no hub change, from reading the code; none of it has been built.

**Checks**

- First, before drawing: the lengths of the plans in the owner's own store, read only, as counts and with no text.
- The rule, by one fixture both devices' queries are held to: a carried-over list, a step reopened, a cleared plan,
  between two steps, a sub-agent's plan.
- The list query's time with and without running threads, on a store with long threads.
- A step finishing holds no card's answers and moves no row.
- Pictures in light and dark: 2, 8, 9 and 30 steps, a long title, a task marker beside it, a selected row, and the
  phone at ordinary and accessibility sizes. The owner sees the iPhone rows and a long plan before it merges, since
  the mockup has neither.
- The iPhone's layout tests pass unedited.

## Left to the builder

The gaps between segments and the strength of the breath.
