# Usage against the clock: design

Date: 2026-12-28. Status: approved by the owner on 2026-12-28. A small change to the usage meters in Settings (Mac,
iPhone and iPad) and to the line under the name in the Mac's sidebar. The mockup is idea 2 in
`2026-12-28-polaris-ideas/five-ideas.html`.

## Why

"62% used" says little without knowing how much of the time has gone. The owner chose this idea from the
mockup: a mark for the time gone, and words only when the allowance would run out early.

## Goals

- See at a glance whether use is ahead of the clock or behind it.
- Hear about an early end before a turn fails, without opening Settings.

## Non-goals

- A notification, a history or chart of use, and advice on which model to choose.
- Agent Protocol and B4 connections, which have no plan limit.
- A usage line on the iPhone's list. Its header has only the avatar, so the pace shows in Settings there.

## Anti-goals

- A warning that comes and goes, or one drawn from an old reading.
- Hiding a connection problem behind a usage line.

## Approaches

| | Gives | Costs |
|---|---|---|
| **A. The average since the window opened (my pick, which the owner accepted)** | Works from the reading the app has, on every device, at once | Slow to notice a sudden burst |
| B. A history of readings and the recent speed | Notices a burst sooner | New storage and sync, and an estimate that jumps about |

## What it does

**The mark.** A thin upright line on each meter's bar, at the share of the window that had gone **when the
reading was taken**. The bar's fill is from that moment too, so the two can be compared.

**The words.** "Runs out in about 1h 40m", in ink, between the bar and "Resets in…". A day or more away, it
names the day: "Runs out about Wed".

**The sum.** The window opened at its reset time less its length. If 62% went in the first 2h 46m of five hours,
the rest goes in about 1h 42m at the same rate. It counts down from the reading, not from now.

**When the words show** (my calls). All of these must hold:

- at least 20% of the window had gone when the reading was taken;
- it would run out before the reset by at least 10% of the window: 30 minutes of five hours, about 17 hours of
  a week;
- the reading is no older than 10% of the window;
- the time it gives is still ahead, less than 100% is used, and the runtime is not already refusing use.

The mark needs none of these. It goes only once the window has reset. Without a reset time or a length there is no
mark and there are no words.

Times are rounded to 5 minutes under an hour, 10 minutes under a day (my call). The danger colour still means
90% used, and nothing here changes it.

**The line by the name (Mac).** "Codex runs out in about 1h 40m" takes the place of "Coordinator connected",
using the connection's own name. With several, the soonest shows. A long name is cut before the time is. While the
app is connecting or has lost the coordinator, that line shows instead, as today.

**Spoken.** The meter adds "55% of the time gone" and the words. The line by the name is spoken as drawn.

## Limits to know about

- Claude reports only during a turn, so its warning goes 30 minutes after the last turn, for the 5-hour window.
- A weekly pace assumes the days ahead are like the days so far.

## Building it

One pull request, in `WorkspaceUI` only: a pure rule beside `UsageFormat`, the mark and words in `UsageMeter`, and
the line in `SidebarFooter`, read again each minute. `linkStatusText` itself stays as it is, since the
unreachable-coordinator notice uses it too. No sync, storage or coordinator work.

**Checks:** the rule at each limit above, for both windows; old, reset, blocked and incomplete readings; two
connections; link trouble taking the line; pictures in light and dark, at large text, and with a long name in the
narrowest sidebar.

## Left to the builder

The mark's exact size, and how it stays visible where it meets the end of the fill.
