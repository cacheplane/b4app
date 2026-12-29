# A horizon for a new thread: design

Date: 2026-12-28. Status: approved by the owner on 2026-12-28. A small change to the new-thread screen on the Mac and
at the iPad's full width. The mockup is idea 5 in `2026-12-28-polaris-ideas/five-ideas.html`.

## Why

The owner wants mood as well as noticing. This is the one screen with nothing to read, so it can carry some. They
liked Polaris's light but found a full version "too close to polaris", and chose this one from the mockup: a pale
line of light under the field that sinks away as they type.

## Goals

- A quiet moment of light when starting a thread, gone once there is something to do.
- Blue and red light still only ever mean that something waits or has failed.

## Non-goals

- The iPhone and a narrow iPad window, where the field and keyboard have that space.
- Light on any other screen, a colour, a texture, or a setting for it.

## Anti-goals

- Polaris's planet: no stars, no blue, no picture.
- Anything that makes the words harder to read, or that moves while the owner thinks.

## Approaches

| | Gives | Costs |
|---|---|---|
| **A. Drawn in the app (my pick, which the owner accepted)** | Fits every window and both appearances | No fine texture |
| B. A picture | Richer | Needs one per appearance, crops badly, and is nearer to Polaris |

## The look

The top of a very wide, shallow curve, centred, well below the field's choices. A thin line along it is brightest in
the middle and gone before the edges of the column. A soft light spreads above it, and less below. Neutral grey: pale
in dark, a soft mid-grey in light.

On white there is no light to add, so there the curve is a fine grey line with a faint shade under it. In the mockup it
reads more as a hill than as light. If it still does on screen, the light appearance goes without it (my call).

It sits behind everything, takes no clicks, and is not spoken. Its line starts at about three quarters of the way
down, but never closer than 24 pt to the words above it. Where there is no room for that, it is not drawn (my call):
a short window, or an iPad with its keyboard up.

## The motion

- It is there when the screen opens on an empty draft. It does not play an entrance.
- At the first character it sinks 26 pt and fades, over 1.1 s. If the field is emptied it comes back the same way.
- A draft that already has text opens without it.
- With **Reduce Motion** it fades over 0.2 s and does not move.
- With **Increase Contrast** or **Reduce Transparency** it is not drawn (my call).

It draws only while it changes. Nothing loops.

## Building it

One pull request, in `WorkspaceUI` only: a view behind `NewThreadView` at a regular width, and its colours as `LLA`
tokens. Its place and whether it fits are one pure rule. The decision record amends D-036 (no gradients or glow) for
this screen only.

**Checks:** the rule for the smallest and largest windows, both sides open, and a draft with text; pictures in light
and dark, with a failed start under the choices, with the folder palette open, and on an iPad with and without its
keyboard; the iPhone's screen is unchanged; no drawing while it rests. The owner sees it in the local Mac build,
in both appearances, before it merges.

## Left to the builder

The curve, the strengths and the blur, tuned on screen against the mockup.
