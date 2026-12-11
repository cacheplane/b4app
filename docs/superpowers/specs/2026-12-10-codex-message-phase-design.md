# Codex message phase in the transcript: design

Date: 2026-12-10. Size: a small change (one function in the projection, its tests, a decision file).

## Intent

A finished turn draws one activity line and the answer (D-255), and the line names the messages it folds
(D-261). Today the answer is picked by position: the last non-empty `agentMessage` of an ended turn, shown
only when no counted step comes after it, and everything before it folds. In D-261 the owner chose to fold
all interim messages and have the line name them. Codex's app-server says what each message is: an
`agentMessage` item carries an optional `phase`, one of `commentary`, `partial_answer` and `final_answer`.
The owner's goal: commentary folds into the turn's line, and partial answers stay visible.

In the owner's last 60 days of Codex rollouts, the phase rule and the position rule picked the same answer in
every turn, and no `partial_answer` has been sent yet (Codex added it on 2026-10-06). The value is in partial
answers as they start to arrive, and in the turns where phase and position disagree.

## Goals

- In an ended Codex turn, `partial_answer` messages stand after the line, in order, above the final answer.
- Commentary folds behind the line and is counted there, as today.
- A missing, empty or mis-phased final answer never hides a reply (the Codex desktop failure in the survey,
  `reports/Agent UI turn folding.md`, not committed).

## Non-goals

- No change for Claude Code or B4: they send no phase, and their turns draw exactly as today.
- No change to running turns: a running turn draws every message, commentary included (owner, 2026-12-10).
- No change to the adapter, coordinator, hub, sync fixtures or mirror schema.
- No count of tool work by kind; the line's words are D-261's.

## Anti-goals

- A turn whose reply is hidden behind the line because its phase was missing, empty or wrong.
- A line split into pieces by answers drawn where they fell among the steps.

## The rule (decided with the owner)

For one turn's top-level messages (a sub-agent's messages are never answers, as today):

1. **Running, waiting or stopping turn:** unchanged. Every message and the plan draw after the line.
2. **Ended turn with at least one `final_answer` message with text: the phase rule.** The last such message
   is the answer. It is the answer even when counted steps come after it: the model declared it, and hiding
   it is the failure being avoided.
3. **Ended turn with no `final_answer` with text: the position rule**, today's: the last message with text
   is the answer, shown only when no counted step comes after it. This covers Claude Code, B4, Codex turns
   from before phase, a Codex turn whose final answer is empty or missing, and a stopped or failed turn that
   ended on commentary (its last message with text shows, with its note under it).
4. **Shown above the answer, in sequence order, under either rule:** every `partial_answer` with text, and
   every earlier `final_answer` with text (a turn that answered, worked on and answered again keeps both).
   Under the position rule this matters only for a Codex turn with partial answers and no final answer; a
   message already chosen as the answer is not drawn twice.
5. **Everything else folds behind the line:** commentary, a message with no phase in a turn that has phase
   (the builder's call, below), empty messages, thoughts, steps, plans.
6. **The line** counts the folded messages only (D-261's `messages`): partial answers drawn above the answer
   are not counted. Its words, duration, `Show`/`Hide` and the note under a stopped, failed or ended turn are
   unchanged (D-261).
7. **Opened,** the line draws every row in order as today; the visible messages stay drawn as messages where
   they stand.

## Approaches

- **A. The projection reads `payload.phase` (chosen by the owner, "for now"; refactor later if needed).**
  `CodexEvents` already stores the whole app-server item as the message's payload, live (`item/started`,
  `item/completed`) and from history (`thread/turns/list`), so `phase` is expected at `payload.phase` on
  every Codex message since Codex began sending it. Only `DenseTranscript` changes; the phone gets the rule
  through the same projection, and stored Codex threads pick it up. Cost: the UI reads a Codex field name,
  kept in one helper.
- **B. The adapter maps `phase` to a neutral field** (`payload.answerKind`). Cleaner for a future second
  runtime, but stored rows carry only the raw field, so the projection would read both or old threads keep
  the position rule; two layers changed for a runtime that does not exist. Not chosen.
- **C. The coordinator computes the answer and stores a flag.** Against the layout rule that the views draw
  what the projection decides from items, and it needs a rewrite when a message arrives late. Dropped.

## Constraints

- One helper (for example `DenseTranscript.phase(of:)`) is the only reader of the field. It returns a value
  only for an `agentMessage` whose `payload.phase` is exactly `commentary`, `partial_answer` or
  `final_answer`. B4's agent protocol has its own `phase` (`"settled"`); any other value is no phase, so a B4
  item never takes the phase rule.
- `DenseTranscript` has no SwiftUI and links on iOS; no new module dependency.
- The streaming store is untouched: the projection reads items and turns only.

## Left to the builder

- **Check the field on real data first.** No Codex fixture sends `phase` today, and the app's database
  could not be queried from this session (no `psql` in the app). The plan's first step confirms on one
  live Codex turn (or the owner's stored items) that `payload.phase` is where the value lands; if it is
  not, stop and come back before building.
- Fixture coverage: teach `fake-codex.py` to send `phase` on its messages for at least one scenario, so an
  adapter-to-projection test proves the field survives the coordinator.
- Projection tests for each row of the rule: partial answers above the final; two final answers; a final
  answer followed by steps; an empty final answer falling back to position; a stopped turn ending on
  commentary; a turn with partial answers and no final; no phase at all (today's tests unchanged); an
  unphased message in a phased turn; a B4-style `phase: "settled"`; a sub-agent's `final_answer`.
- Whether `TranscriptCorpusTests` needs a phased scenario.
- Decision file (`Scripts/docs-index.sh --next` when the pull request opens), amending D-255 and D-261, and
  `docs/milestones.md` if it tracks this.
- Calls made by the writer, for the owner to check: an unphased message in a phased turn folds as
  commentary; the phase rule has no "no step after" guard; earlier `final_answer` messages draw like partial
  answers.
