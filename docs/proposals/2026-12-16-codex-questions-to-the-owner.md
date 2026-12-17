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

## Decided

The owner chose option (e), a question card for Codex's async questions, and dropped (a) to (c): no Plan mode for Codex threads and no under-development feature flag. The app now requires Codex 0.178.0. The decision is [D-317](../decisions/D-317-codex-async-questions-need-the-owner.md), the design is `docs/superpowers/specs/2026-12-16-codex-async-questions-design.md`, and the live checks are in `docs/verification/2026-12-16-codex-async-questions-live.md`. The background and probes above are kept as the record they were drawn from.
