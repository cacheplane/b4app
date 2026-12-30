## 2026-12-29 (step times)

- **D-409 An opened line of a finished turn says when each step of its plan ran and for how long, and the longest stands out (extends D-393).** The owner picked it on 2026-12-28 from mockups. The design is `docs/superpowers/specs/2026-12-28-step-times-design.md`. The Mac only: the iPhone and iPad do not draw a plan's steps.
  - **One rule, `StepTimes`,** from what is already stored: a step runs from its first work to the next step's, thinking and waiting for the owner included, so the steps add up to the line's own total. A step returned to has two stretches and one time.
  - **The reply is work** of the step it was written in, though it is drawn over the line: a last step that only writes it up has its own time (`TurnPlan.step(of:)`).
  - **No time rather than a guess:** none for a turn whose length is not known, with no work filed under a step, or with only one step that has work; and none when an agent ended after the last thing the turn began, since the turn's end then moves to the agent's (D-263) and its own is not kept. A turn stopped while an agent ran has none for the same reason.
  - **The track** shows only where the row has 440 pt; the time shows at every width, and the step's words are cut before it.
