## 2027-01-01 (marks for a recording)

- **D-448 The transcript's work is marked for Instruments, by sizes and never by content.** `RenderWork` (D-432) counts the work of drawing a thread, in Debug only, and says nothing of when it ran or for how long. `TranscriptSignposts` puts `os_signpost` marks around two of the kinds it counts, the projection and the card, and around the opens, reads, events and reveals, which it does not count, on the Mac and the iPhone, in every build. The design is section B5 of `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`; what was and was not checked is in [the gate record](../verification/2027-01-01-transcript-signposts.md).
  - **One signposter.** `Sources/WorkspaceUI/TranscriptSignposts.swift` holds the apps' only `OSSignposter` (subsystem `com.cacheplane.b4app`, category `transcript`). `GlyphTests.theSignposterIsInOneFile` fails on one anywhere else in `Sources` or `Apps`.
  - **It cannot be given a text.** A mark takes a `StaticString` name, which is written in the source, `Int` values and an `EventKind`. D-035 says redaction is not proof that a text holds no secret, so there is nowhere to put one: no title, id, path, command or message. `TranscriptSignpostsTests.theWrapperTakesNoText` holds the wrapper to those types.
  - **The marks.** All are intervals but the last.

    | Name | Around | Values at its end |
    |---|---|---|
    | `open` | `WorkspaceModel.loadDetail`, until the thread is published | Items published |
    | `read` | The `thread.read` requests in `loadDetail` and `refetch`, but not a peek | Items in the answer |
    | `apply` | `WorkspaceModel.applyToDetail`, but not for a token of a reply; begins with the event's kind | None |
    | `project` | `TranscriptContent.window`: the entries built and then cut to the window | Items, then every entry built |
    | `card` | `WorkCard.of` in `ThreadCardView`, on the Mac only | Rows, or 0 with no card |
    | `reveal` | `MessageStream.reveal(upTo:)` | UTF-8 bytes revealed |
    | `turn-ended` | A moment, in `applyToDetail`: the open thread's `turn.finished` when it leaves no turn running | None |

  - **An interval that did not finish ends with no value:** an open that another overtook, a refused read, a lost link. Left open, it would run to the end of the recording.
  - **`read` ends before the merge of D-436 and D-444.** It says what the answer held and `open` what was shown, so the two can differ.
  - **They are called from outside the rules,** in the model, `MessageStream` and two views, never in `DenseTranscript.entries`, `WorkCard` or `StreamingMarkdown`. `GlyphTests.onlyTheModelTheRevealAndTwoViewsMakeMarks` lists the four files.
  - **They inform and never gate.** This extends D-432 (counts gate, time informs). No test reads a duration, and no speed is claimed here.
  - **The app neither sends nor stores the marks,** as D-437 says of its numbers. They go to the system's log, where whoever records the device can read the sizes and the event kinds, which are marked public.
  - **Three counts that differ by design.** `RenderWork` counts inside the rules, so it also counts a jump's projection and the card that the sidebar's error banner builds, which have no mark. D-437's `turns` counts every `turn.finished` of the open thread, and `turn-ended` leaves out one that ends while another turn runs.
  - **The tests hear a probe,** a Debug-only task local in the wrapper, since the system keeps no signpost that nobody is recording. It is written beside the call to the signposter and not by it.
  - **In Release by reading only.** The marks stand outside `#if DEBUG` and the probe inside it. No Release build has been made with them: CI builds the apps' code only in Debug.
  - **Deferred, and no condition for merging:** a Release build of `WorkspaceUI`, until the Mac is free, and a recording that shows the marks, which also needs the owner's yes, since it records the logs of every process for 60 s. Until then nobody has seen the marks in Instruments.
  - **Known limits.**
    - `project` is without the rows' layout, and `reveal` is text handed to the view, not a drawn frame. It is one per tick while text is paced. With Reduce Motion on, or with no transcript on screen (when no view takes the text), it is one per token received.
    - The category is an ordinary one, not one of those the system keeps off until a tool records (`DynamicTracing`), so the marks are made whether or not anyone is recording. What that costs was not measured.
    - Not marked: a peek (the iPhone's neighbours included), `reconcileThread`'s read, pages of history and the patch they make, the read behind a thread the iPhone prepares ahead, the merge itself, and a final text that replaces the received one.
    - No `apply` does not mean no event. `thread.updated`, background tasks, a runtime's own retry, a request event that is refused, and whatever comes before the thread is on screen have none. Events that a repair held (D-441) are marked when they are applied.
    - An `open` is not always a press. A refresh, a wake and some Stops load the open thread again. On the iPhone a prepared thread gives an `open` with no `read`, and one opened from outside gives an `open` for each try until it is found. The spans of the design's F3 are to tell these apart.
    - The iPhone's neighbour pages make `project` marks of their own, and nothing in a mark says which thread it is for.
    - The wrapper refuses a text and not a number: a caller could still pass a number that says too much. Only review holds that.
  - It amends no decision.
