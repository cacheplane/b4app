# Mac Thread Card, Line, Field and Count Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give the Mac's open thread one card, one line, one field and a count, as the design has them, in a series of pull requests that each leave the released app whole.

**Architecture:** Pure rules (`WaitingThreads`, `FieldFit`, `FieldButton`, later the card's and the line's) decide what is drawn and are tested without views. The coordinator records what a turn was sent with, each item's plan step and why a turn failed in payloads it already stores and syncs. The card and the line are new Mac views behind one value on the model until every state works; then the old Mac pieces go.

**Tech Stack:** Swift 6, SwiftUI and AppKit on macOS 26, Swift Testing, the hosted-screen helpers in `Tests/WorkspaceUITests`.

**Spec:** `docs/superpowers/specs/2026-12-27-mac-thread-card-design.md` (approved by the owner on 2026-12-27, who then asked for the whole of it to be built one pull request at a time, merged on green and verified).

## Global Constraints

- Mac only. The iPhone's and iPad's screens, and their tests, do not change at any stage.
- Stop is drawn nowhere but the field's round button, a background task's own Stop aside.
- Icons through `Glyph` and `GlyphRole`; marks through `ThreadMark` and `StepMark`; no colour, radius or font literals outside `Theme/`.
- Answers are held for one second after anything moves them (`AnswerHold`).
- Only `SessionService` writes turns, items and requests. No migration, no hub release, no new command.
- Synced and logged data never holds a runtime's raw error text or a secret.
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift`. Each pull request has its decision (`Scripts/docs-index.sh --next`), its gate record, and AGENTS.md's paragraphs kept true.

## Review Focus

1. A message sent from another device clears the draft here while the pointer is over Send: the button turns into Stop under it, and a press must not stop the turn. Pull request 2.
2. Choosing a model while a turn runs makes the model busy for a moment: with a draft typed, the button stays Send, dimmed, and never turns into Stop. Pull request 2.
3. A thread that starts waiting while the sidebar is hidden and its list is scrolled or filtered: the click shows the card that was counted. Pull request 1.
4. A runtime that rewrites or drops its plan mid-turn: finished steps keep their commands, and none is lost. Pull requests 3 and 4.
5. An approval that arrives, or a step that opens, as the owner presses a button in the card: nothing is sent. Pull request 5.

## Pull request 1: the count

- [x] `WaitingThreads` (`Sources/WorkspaceUI/Sidebar/WaitingThreads.swift`): `of(_:open:dismissed:heldCard:kind:)` gives the count, the most pressing `ThreadState` and the words; `WorkspaceModel.waitingThreads` feeds it. The request's kind comes from the thread's brief, and never a command or a path.
- [x] `SidebarToggle(isShown:waiting:action:)`: the mark and the count in place of the glyph, faded over 0.2 s, the words as tooltip and spoken value. `TopRow.leading(leftShown:fullScreen:toggle:)` takes its measured width.
- [x] `\.cardsRequest`: a press on the count makes `SidebarView` let go of its pressed tile and scroll to its top.
- [x] Tests `WaitingThreadsTests`, `TopRowTests`, `MacShellTests`; the pictures at both appearances; the decision and the gate record.

## Pull request 2: the field

Built as written, but for: `ComposerField` measures its own trailing control when asked (`measuresTrailing`) instead of being given a width; a very long model name is also cut beside the shield, so that the text keeps 120 pt.

**What a turn was sent with**

- `SentWith` (`Sources/WorkspaceProtocol/SentWith.swift`): `struct SentWith: Codable, Equatable { var model: String?; var permission: String? }`, stored under `sentWith` in the payload of the user message that made a turn, by `SessionService.send`, from the same `TurnInput`. `DisplayItem.sentWith: SentWith?`; nil means not recorded. A steer records nothing: the turn keeps what it was made with. Nor does an Agent Protocol or B4 send, which has neither.
- It survives every later write of that message: the runtime's echo (`environmentItem`, role `user`), a failed send, a restart.
- `NextTurn.of(thread:items:activeTurn:)` says which of the two choices the running turn does not have yet: nothing without an active turn or without a record. The record is the newest at or before the active turn, so a turn the runtime started itself is read by the send before it.

**The pickers**

- `RuntimeOptions.neverAsks(_ permission: String?, kind: ConnectionKind) -> Bool`: Claude's `bypassPermissions` and a `CodexPermission` whose `approvalPolicy` is `never`.
- `FieldFit.of(_ input: Input) -> FieldFit` (`Sources/WorkspaceUI/FieldFit.swift`), pure. Input: the field's width, the natural widths of the model, the permission in words, the permission as its shield and "next turn" on each, whether the permission never asks, and the control's size. Output: `permissionInWords`, `modelWidth: CGFloat?` (a cut at 96), `saysNextTurn`. The text keeps 200 pt: in order, everything in words with "next turn"; without "next turn"; then the permission's shield, or, for one that never asks, the model cut at 96 and the permission still in words.
- `FieldPickers` (`Sources/WorkspaceUI/FieldPickers.swift`, macOS): the model, then the permission, each a menu with `ComposerPickerMenu`'s items through the menu `ComposerChoicesRow` uses now (made shared), headed "From the next turn" while a turn runs. Identifiers stay `picker-model` and `picker-permission`. A permission that never asks is ink. The tooltip and the spoken value say the choice in full, and "next turn" when it waits for one.
- `ComposerField` takes `trailingWidth: CGFloat?` (nil is one control, as now) for its choice of line or box. The iPad and the new-thread screen pass none.
- The Mac thread's row under the field goes. Its placeholder is "Message". The hidden question's chip has a row of its own over the field.

**The one button**

- `FieldButton.of(_ input: Input) -> FieldButton` (`Sources/WorkspaceUI/FieldButton.swift`), pure: `.send(enabled:)` or `.stop(enabled:)`. Send when there is text and the agent could take it (no active turn, or one it joins; the thread can go on; nothing blocks a send), dimmed while the model is busy. Else Stop while a turn or open work runs, enabled by today's rules. Else Send, dimmed. While this device's send is on its way it is Stop, dimmed.
- `StopHold`: Stop cannot be pressed for one second after the button last turned from Send into it, whatever emptied the field.
- The iPhone and iPad keep `ComposerView.controls` and both buttons.

**Tests:** `SentWithTests` and a `SessionServiceTests` case per write that must keep the record; `NextTurnTests`; `RuntimeOptionsTests`; `FieldFitTests` (480 and 720 pt columns, a long model name, each never-asks permission, no choices); `FieldButtonTests` (every turn status by joins and text, open work, busy, blocked, sending); `StopHoldTests`; hosted `FieldPickersTests` (nothing changes shape as a draft is typed or a turn starts); the smoke journey's thread half.

## Pull request 3: recording

The step of every tool item, message and thought of a turn with a plan, and why a turn failed, unseen. The spec's "Recording" section is the contract; the details are settled at the top of that pull request, in this file.

## Pull requests 4 to 7: the card and the line, behind the switch

`WorkspaceModel.drawsThreadCard`, off unless the Mac app turns it on (local builds, or `B4APP_THREAD_CARD`). First working and the line; then approvals and questions; then problems; then motion, accessibility and the pictures of every state. Each adds its own section here as it starts.

### Pull request 4: working, and the line

New files in `Sources/WorkspaceUI/ThreadCard/`, the first four without SwiftUI views:

- `TurnPlan`: a turn's plan with the work filed under its steps, for the card and the line alike. Steps that an earlier turn finished and this one did not touch are left out.
- `WorkCard.of(_:isSending:open:)`: the card's rows. `WorkCard.turn(in:)` is the one rule for which turn the card holds; the transcript leaves that turn's work out by it.
- `TurnLine` and `DenseTranscript.cardLayout`: an ended turn as its messages, its reply, its line and what that opens to. `DenseTranscript.Form` picks it; every caller that names no form keeps today's.
- `CardTranscript`: what the lines need beyond their turns (the agent's name, when a usage limit ends), and `ThreadCardSwitch`.
- `TurnLineRow`, `ThreadCardView`: the views.

With the switch on, the docked approvals and questions, the notices, the header and the buttons for an unknown outcome stay. The note about a running turn goes, since the card says it. Changes are not animated until pull request 7.

**Tests:** `TurnLineTests` and `WorkCardTests` (the tables, without views), `ThreadCardViewTests` (hosted: rows, opening, scrolling, half the room, the switch off; pictures with `B4APP_SNAPSHOT_DIR`).

### Pull request 5: approvals and questions

- `CardRequest.of(_:item:in:)`: what one request asks, in full, and what answers it. `FileChange` counts what files would change, from Codex's item, an older Codex's request or the input of Claude's edits.
- `WorkCard.Pending` picks the request in view; `Builder.place` says which row it opens in.
- `QuestionProgress` (on the model, by request id) carries a request's answers from one question to the next. `WorkspaceModel.give` and `giveTyped` send them.
- `FieldAsk` says what the field asks for and which question what is typed answers; `DraftRole` keeps a draft from before the question a message.
- `CardRequestRow` draws it. `CardHeight.asking` lets the card take all but the transcript's 120 pt. `AnswerHold.Watched.threadCard` holds the answers when something moves them.
- `ClaudeAdapter.refusal(of:)`: what Claude hears when a plan is not approved.

With the switch on, the docked approvals, the floating question card and its chip are not drawn. The sidebar's cards and popovers, and the iPhone, answer as before.

**Tests:** `CardRequestTests`, the request half of `WorkCardTests`, `CardRequestViewTests` (pressed and typed).

### Pull request 6: problems

- `CardProblem.of(_:facts:isAsked:)`: the one thing that is wrong, in the spec's order, its words and its buttons. `CardProblem.heldTurn` is the ended turn the card keeps: one that failed for being signed out, while the connection still is.
- `CardProblem.Facts` is what the model knows (`WorkspaceModel.cardFacts`): the connection, the thread's continuity, why nothing can be sent, the last error and the turn it ended (`failedTurnId`).
- `WorkCard` puts a turn's problem under the step it stopped in and any other on a line of its own. `CardProblemRow` draws it, runs its buttons (`WorkspaceModel.perform(_:in:)`) and says what came of a press that did not settle it.
- `WorkspaceModel.retrying`: a runtime's "will retry" is a passing state of its thread. The adapters say why with `turnFailure` in the error event.
- With the switch on, the field's own notices, the continuity banner and the transcript's note on a lost turn are not drawn.

**Tests:** `CardProblemTests`, `CardProblemViewTests`, one test in each adapter's suite.

### Pull request 7: motion and accessibility

- `CardMotion` holds every time and spring. `CardReveal` shows part of a row at its full layout; `ClosingRows` keeps a row that has gone until it has closed, since SwiftUI takes a removed view out of the layout at once.
- The card and the field are a safe-area inset of the transcript, so the conversation keeps its distance from the card in every frame. `RequestsRoom` measures the column and the field, which do not change as the card moves.
- `WorkspaceModel.settling`: the turn that has just ended keeps its card, still, for half a second (`CardProblem.heldTurn`). `TranscriptFolds.unfolded(card:)` folds its messages with the card, and not under a reader who has scrolled back.
- After an answer the reader goes to the next request or to the field; a problem is announced once.

**Tests:** `ClosingRowsTests`, `CardMotionTests` (frames followed in a hosted thread).

## Pull request 8: on for everyone

The switch, the Mac's header, badge, turn note, running line, docked cards and floating question card go in one change.

- `ThreadsView`: no header, ••• menu, badge, continuity banner or docked list on the Mac. The title stays as the window's name.
- `ComposerView`: no notices, turn note, second button or question chip on the Mac.
- Delete had only the ••• menu and the row's menu, so the palette gets it, and asks in the window it was run in.
- `CardRoom` replaces `RequestsRoom`; `DockedScroll.swift` keeps what the iPhone and iPad use.
- `WorkspaceModel.drawsThreadCard` and `ThreadCardSwitch` go, with the tests of the switch, the header and the old room.
- A conversation that can only be read says so in the card and offers nothing, whatever its last turn left open.
- The smoke journeys (`Tests/macOSSmoke`) read the card, the line and the palette.
