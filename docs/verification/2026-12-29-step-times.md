## 2026-12-29: Step times

On an Apple silicon Mac, macOS 26.

- **The rule** (`StepTimesTests`): the design's turn, a step returned to, sums at fractions of a second, a step with no work, work with no step, a tie, two steps with the same words, clocks set back, turns stopped or failed, and every case with no times.
- **The line's rows** (`TurnLineTests`): what each speaks, a last step that only writes the reply, and an agent that outlived its turn. The review found the last two: the time went to the wrong step.
- **The rows as drawn** (`ThreadCardViewTests`): as tall as before at 380, 480 and 720 pt, with a long step too. Pictures at 480 and 720 pt in light and dark.
- **A real Claude Code turn** with a plan of three steps, in a throwaway data directory: "12 seconds, longest step", "11 seconds" and "2 seconds", against work stamped at 12.6 and 23.0 s of a turn of 25.4 s.
- **A real Codex turn** (`gpt-6.2-sol`), its thread archived after: the model has no plan tool, so its line has no steps and no times.
- **Not checked:** a real Codex turn with a plan, and VoiceOver by hand.
