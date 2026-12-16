# Proposal: letting an app Codex thread ask the owner a question

Status: **draft, for the owner's decision.** No decision number is taken and nothing is built. Once an option is picked, it becomes a `docs/decisions/D-NNN-<slug>.md` in the pull request that builds it (`Scripts/docs-index.sh --next` at that time).

Revised 2026-12-16 against current Codex: 0.178.0 (npm `latest`) and 0.180.0-alpha.2 (npm `alpha`). The first draft used only the installed 0.166.0. [What changed](#what-changed-from-the-0166-draft) is listed first.

## What changed from the 0.166 draft

- **Codex asks through another tool now.** The ChatGPT desktop app's Codex asks with `request_user_input_async`, not `request_user_input`. The owner's own rollouts (`~/.codex/sessions`, read only) hold 73 such calls with originator "Codex Desktop", from bundled Codex 0.167.0-alpha.3.2, 0.169.0-alpha.11.1, 0.177.4 and 0.178.0-alpha.5. None of them is a blocking `request_user_input`.
- **The async tool doesn't wait.** It "returns immediately without ending the turn or waiting for a reply". The question reaches an app-server client as an `agentMessage` item with `delivery: "async"`, `phase: "final_answer"`, a structured `questions` list, and the same questions as markdown in `text`. The answer is an ordinary user message, sent with `turn/steer` while the turn runs or as a new turn after it.
- **The async tool is offered in every mode, with no flag.** On 0.178 and 0.180-alpha, `request_user_input_async` was offered in Default and Plan mode alike, and the blocking `request_user_input` was not offered at all, Plan mode included. `default_mode_request_user_input` is still "under development" and off, and turning it on changed nothing (0 questions in 4 runs).
- **Plan mode still asks, every time.** In Plan mode Codex asked in 10 of 10 runs across versions and models, always through the async tool.
- **Default mode asks only on the owner's model, and only sometimes.** Default mode asked in 2 of 7 runs on the owner's configured model, `gpt-6.3-astra`. Both were on the task that can't be answered without the owner. It asked in none of 14 runs on `gpt-6.2-sol` (nor 2 on `gpt-6.2-astra`).
- **The blocking request's schema hasn't changed.** `ToolRequestUserInputParams` and `ToolRequestUserInputResponse` are identical in 0.166.0, 0.178.0 and 0.180.0-alpha.2, so the adapter's mapping still holds. Codex just no longer sends it in these runs.
- **New recommendation.** Option (b), the flag, is now moot. A new option (e), a card for Codex's async questions, is the core of the recommendation. Moving the app to the current Codex is part of it.

## The problem

`CodexAdapter` maps Codex's blocking `item/tool/requestUserInput` to a `user_question` runtime request, and the question card answers it on both devices. The 0.166.0 live check (`docs/verification/2026-12-16-runtime-requests-and-a-codex-no-folder-start-live.md`) showed that path works, but only with `default_mode_request_user_input` forced on. The app never sets a collaboration mode.

Current Codex asks differently, through `request_user_input_async` (above).
- **What already works.** The app already stores the question: `SessionService.environmentItem` keeps the whole Codex item as the display item's payload, so `questions` and `delivery` reach the Mac's store, the hub and the phone. The transcript draws it as an ordinary message with the questions in markdown, and the owner can answer by typing a message.
- **What's missing.** There is no card with options to tap. Nothing tells the owner a question is open while the turn runs. And Codex waits only about 30 seconds (probes: a `sleep` item, then it goes on with a stated assumption) before carrying on.

## What current Codex offers

Sources: `codex app-server generate-json-schema --experimental` from each version, `codex features list`, the tool definitions and instructions in rollouts, and the live probes below.

- **`request_user_input_async`.** The tool definition (0.178): "Ask the user one or more questions during ongoing work… The tool returns immediately without ending the turn or waiting for a reply; any reply arrives asynchronously as a new user message… The UI always allows a free-text answer… A preselected option is not submitted automatically."
  - **Arguments:** `{ questions: [{ title, options?: [string] }] }`. The first option is the recommended one and is preselected; there is no "Other" in the list, and free text is always allowed.
  - **Instructions to the model:** it should give "a reasonable opportunity to reply – for example, 30 seconds for a simple multi-choice question" before going on with a stated assumption. Where an answer is required, it should "keep the question pending and do not proceed with dependent work".
- **The async question on the wire.**
  - `ThreadItem` `agentMessage` gains `delivery` (`AgentMessageDelivery`: `"async"`) and `questions` (`AsyncUserInputQuestion`: `{ title, options: [string] | null }`, `additionalProperties: false`).
  - Both fields are already in 0.166.0's schema. Only their use is new.
  - `ThreadActiveFlag` has `waitingOnUserInput`, unchanged since 0.166.
- **`request_user_input` (blocking).** The schema is unchanged. Its description still says "only available in Plan mode", but 0.178 and 0.180-alpha didn't offer it in Plan mode either in these runs.
- **Collaboration modes.** These are unchanged from the first draft: `turn/start.collaborationMode` (experimental, `settings.model` required), `collaborationMode/list`, `thread/settings/updated` and `thread/resume` report the effective mode, and Plan mode is sticky until the client sends `default`. In Plan mode the plan arrives as a `plan` item.
- **Feature flags (0.178.0 and 0.180.0-alpha.2).**
  - `collaboration_modes`: removed / true, i.e. graduated.
  - `default_mode_request_user_input`: under development, false.
  - `send_message_to_user_async`: under development, false.
  - `defer_async_user_messaging`: stable, true (new since 0.166).
  - The async tool was offered with all of these at their defaults. What decides that it is offered isn't visible from the client; it may depend on the model or server-side configuration.

### Live probes (2026-12-16)

**Setup.**
- Codex 0.178.0 and 0.180.0-alpha.2 were installed with npm into a scratch prefix under `$TMPDIR`. The system `codex` (0.166.0), the desktop app and `~/.codex/config.toml` weren't touched.
- `CODEX_HOME` was a scratch folder whose only link to the owner's is a symlink to `auth.json`. The owner's `auth.json` was unchanged afterwards (same hash and mtime).
- A throwaway JSON-RPC client started threads in empty scratch folders, with Auto-style policy (`on-request`, workspace-write).
- When an async question arrived, the client answered with `turn/steer` within about 5 seconds, giving each question's first option, except in the "no answer" runs.

**The two tasks.**
- **Open:** "Add a small greeting script to this folder. I haven't decided the language or what it should print."
- **Ambiguous:** "Add the license file this project needs. Use the license our company requires." This can't be answered from an empty folder.

**Results.** "Asked" means async questions; a blocking request was sent in none of the 34 runs.

| Codex | Model | Mode | Open task: asked | Ambiguous task: asked |
|---|---|---|---|---|
| 0.178.0 | gpt-6.2-sol | Default | 0 of 2 | 0 of 2 (asked in words in the final answer) |
| 0.178.0 | gpt-6.2-sol | Default + `default_mode_request_user_input` | 0 of 2 | 0 of 2 |
| 0.178.0 | gpt-6.2-sol | Default + `send_message_to_user_async` | 0 of 2 | 0 of 2 |
| 0.178.0 | gpt-6.2-sol | Plan | 3 of 3 | 3 of 3 |
| 0.180.0-alpha.2 | gpt-6.2-sol | Default | 0 of 1 | 0 of 1 |
| 0.180.0-alpha.2 | gpt-6.2-sol | Plan | 1 of 1 | 1 of 1 |
| 0.178.0 | gpt-6.2-astra | Default | 0 of 1 | 0 of 1 |
| 0.178.0 | gpt-6.3-astra (the owner's configured model) | Default | 0 of 3 | 2 of 4 |
| 0.178.0 | gpt-6.3-astra | Plan | 2 of 2 | – |
| 0.166.0 | gpt-6.3-astra | Default | – | 0 of 1 (asked in words) |

What the runs showed:
- **What a question looks like.** Every question was one `agentMessage` with `delivery: async` and `phase: final_answer`.
  - Open-task questions had options, for example "POSIX shell (recommended)" and "Python 3", then "Hello, world! (recommended)" and "Hello there!".
  - Ambiguous-task questions were free text (`options: null`).
- **An answered question.** The steered answer was taken within the same turn: a `userMessage` item, then the work. A Plan-mode turn then ended with a `plan` item, and a Default-mode turn on astra wrote the file.
- **An unanswered question** (2 runs, Plan mode, no steer). Codex logged a `sleep` item (about 30 s) and then finished.
  - **Open task:** it ended with a plan built on its own default ("Default to Python 3 and the standard greeting").
  - **Ambiguous task:** it ended asking again in words in its final answer.
  - **Both:** the turn completed (43 s) and didn't wait for the owner.
- **Basic compatibility.** The client used `initialize` with `experimentalApi`, `thread/start`, `turn/start` with and without `collaborationMode`, and `turn/steer`, the same calls the adapter makes. All worked on 0.178.0 and 0.180.0-alpha.2.
- **What this doesn't prove.** One to four runs per cell show a tendency, not a rate.

### What the app does with an async question today

- **Adapter.** `CodexEvents` turns `item/started` / `item/completed` of an `agentMessage` into `messageStarted` / `messageCompleted` with the whole item as payload, so `questions` and `delivery` are kept. Nothing reads them.
- **Coordinator.** `SessionService.environmentItem` stores the payload unchanged. It reaches the hub and the phone as any message does.
- **Transcript.** `DenseTranscript` draws a `final_answer` message, and every `final_answer` before the last, so the question appears in words (its `text` lists the questions and options as markdown).
  - In Plan mode the `plan` item that follows is folded into the activity line. That is the same gap the first draft found, and any Plan-mode option still has to fix it.
- **Attention.** No runtime request is opened, so there is no `approve` / `reply` state, no `request:<id>` notification and no badge while the turn runs. The row shows `working`.
  - If the turn ends on the question, the thread is `reply` and notifies, as for any answer.
  - Given Codex's 30-second window, a notification during the turn would rarely help anyway.
- **Answering.** The owner can type an answer. During the turn it steers (D-277), after it a new turn starts; both already work on both devices and through the relay.
- **What breaks.** Nothing crashes or is lost. The question's structure (options, the preselected first one) is not shown as a card, and there is nothing to tap.

The blocking path (`item/tool/requestUserInput` → `user_question`) still matches the current schema byte for byte, and its card is unchanged. It just isn't reached.

## Moving the app to current Codex

`docs/compatibility.md` pins Codex 0.166.0 (adapter minimum 0.166.0, schema generated from that binary, "regenerate the schema and re-run `B4APP_LIVE_CODEX=1 swift test --filter CodexLive` after every upgrade").

**Schema diff, 0.166.0 → 0.178.0 and 0.180.0-alpha.2:**
- No client request, server request or notification the adapter uses was removed.
- 0.178 adds 25 client requests and 14 notifications. Its one removed server request, `currentTime/read`, is one the adapter never handles.
- `TurnStartParams` is unchanged.
- `ThreadStartParams` only gains fields.

**Steps.**
- Upgrade the owner's Homebrew cask, or the machine's `codex`. The adapter runs whatever `codex` it finds, so this is the owner's install, not a repo change.
- Regenerate the schema and update `CodexProtocol`'s header comment and `docs/compatibility.md`, with a gate record.
- Run the opt-in live suites against the new binary: `CodexLive`, `CodexRequestsLive`, `CodexBackgroundTaskLive` and the coordinator's `NoFolderLiveTests`.
- Raise the adapter's minimum only if the chosen option needs something newer than 0.166.

**Risks.**
- New item types reach the transcript as generic steps. `sleep` was seen; others may follow.
- Codex's model-driven tool set changes underneath the app without a version change: 0.166.0 run here with a fresh `CODEX_HOME` also listed `request_user_input_async`.

**Note.** The earlier gate record says the owner's configured model is refused for a ChatGPT account. `gpt-6.3-astra` (the model in `~/.codex/config.toml`) ran on this account on 0.166.0 and 0.178.0 today.

## The options

### (a) A "Plan mode" choice for Codex threads, like Claude Code's

Unchanged in mechanism from the first draft. `CodexPermission.plan` ("Plan mode") sends the Read only policy plus `collaborationMode: plan` with the thread's model, and leaving it sends `default`. The adapter follows the mode Codex reports (as D-313 does for Claude Code), and the transcript draws the `plan` item as the turn's answer. No schema, sync or relay change.

**What's new on current Codex:**
- Plan mode's questions come as async questions, not as the blocking card. Without (e) they show as words, and Codex waits only about 30 seconds before planning on its own defaults.
- So (a) alone gives "Codex asks, then plans", but the owner must be watching and type the answer.

**Testing.** As in the first draft:
- `fake-codex.py` grows a Plan-mode scene, but its question is now an async `agentMessage`.
- `CodexRequestsLiveTests` gains a Plan-mode turn that asks, is answered by steer, ends with a plan and writes nothing.

**Size:** medium.

### (b) Turn `default_mode_request_user_input` on for app-started processes

**Moot on current Codex.** The flag is still "under development". With it on, 0.178.0 offered no blocking tool and asked nothing in 4 runs. On 0.166.0 it worked only for a prompt that told Codex to ask.

Not recommended in any combination. Listed for completeness.

### (c) Both

Superseded: (b) adds nothing. The useful pairing is now (a) with (e).

### (d) Leave it

**Code:** none, though moving to current Codex is still advisable on its own.

**What the owner sees on current Codex:**
- Async questions appear in words in the transcript, and Codex often goes on after about 30 seconds.
- The owner answers by typing.
- Plan mode is not available from the app.
- Claude Code threads keep their card and Plan mode, so the runtimes differ.

### (e) New: a question card for Codex's async questions

**Code.**
- **The rule.** A message item with `delivery == "async"` and a non-empty `questions` list draws as a question card instead of a plain message. This is one reading rule in `WorkspaceUI`, in the transcript projection or a small `AsyncQuestion` value parsed from the payload; the adapter and coordinator already keep the fields.
- **The card.**
  - One block per question: its `title`, its `options` as choices with the first preselected (as Codex's tool promises the UI does), and free text always available.
  - One Send that turns the answers into a user message, for example "Which language…? POSIX shell" per question.
  - The message goes through the existing `turn.send`. That is a steer while the turn runs (D-277) and a new turn after it. No new runtime request kind, no new relay method, no new synced field.
- **When it's answered.** The card reads as answered once a later user message exists in the thread. The answer stays in the transcript as the owner's message, so nothing needs to be stored on the card.
- **Its text.** The item's `text` is the fallback for an older client.
- **Attention.**
  - The first cut changes none: the thread is `working` while the turn runs and `reply` if it ends on the question.
  - A later step could read `waitingOnUserInput` (`ThreadActiveFlag`, in `thread/status/changed`) for a row state while Codex holds a question it marked required.
  - No push for a 30-second window.
- **Fixtures and the upgrade.** `fake-codex.py` emits an async question item and accepts the steered answer. The upgrade above (regenerated schema, compatibility row, live suites) is part of this option.

**What the owner sees.** In any mode, when Codex asks, the question shows as a card with its options, the recommended one preselected, plus a box for their own words.
- **During the turn:** tapping Send answers within it, and Codex carries on with the answer.
- **After the turn:** if they miss the window, Codex has gone on with its stated assumption, and the card still answers as a follow-up message (a new turn). This is how the desktop app's own Codex behaves.

**Risks.**
- **The model decides when to ask.** On `gpt-6.2-sol` Default mode never asked; on the owner's `gpt-6.3-astra` it asked on half of the ambiguous runs. Outside Plan mode, the card will be occasional.
- **The window is Codex's.** About 30 seconds before it assumes is too short for the phone in a pocket. That's inherent to the async tool; Plan mode, (a), is the deliberate route.
- **The `delivery` / `questions` fields are undocumented beyond the schema** and could change; the card falls back to the message text.
- **The first option is preselected,** so a hurried Send answers with Codex's recommendation. That's the tool's stated contract.

**Testing.**
- **Fixture:**
  - The projection reads an async question and its answered state.
  - The card's composed message.
  - An adapter scene in `fake-codex.py`.
  - A coordinator check that the payload reaches the store unchanged.
- **Live, opt-in:** a `CodexRequestsLiveTests` case on the current binary where an async question is answered by steer within the turn, then a gate record.
- **By hand:** the card on the Mac and the phone.

**Size:** small to medium, plus the upgrade checks.

## Recommendation

**Do (e) with the move to current Codex first. Then do (a), Plan mode, as its own change. Drop (b).**

- **(e) follows Codex.** Current Codex asks through the async tool in every mode, as the desktop app's Codex does, and the app already stores and syncs everything the card needs. (e) is a reading rule and a card that answers with the message path that already exists. It needs no new request kind and no experimental client API, and it helps in Default mode with the owner's own model.
- **(a) is the deliberate way to get questions.** Plan mode asked in 10 of 10 runs, and it gives the same "stays in plan until you pick another mode" behaviour the owner has on Claude Code (D-313). It needs the plan item drawn as the answer anyway, and it's worth much more once (e) makes its questions tappable. So it goes second, or in the same change if the owner prefers one step.
- **(b) is moot.** The flag has no effect on current Codex.

## Questions for the owner

1. Which option or pairing: (e) then (a) (recommended), (e) and (a) together, (e) only, (a) only, or (d)?
2. For the upgrade: move the Mac's `codex` to the 0.178.0 stable release, or follow the alpha the desktop app tracks?
3. For (a): Plan mode on the Read only sandbox (recommended), or a separate Plan toggle beside the permission (a new synced field)?
4. For (e): should a thread whose Codex holds a required question (`waitingOnUserInput`) get its own row state and notification, or is the card enough?
