## 2026-12-30: The redesign's open items

- **Processor time** of a debug build of the Mac test app on made-up threads, window in front, over 12 s, as a share of one core: the thread list with agents at work, 42.2% before and 0.2% after; one card waiting, 24.0% before and 0.0% after; a thread open whose own card asks, 0.0%; the same with the list hidden, 0.1%.
- **On the iPhone Simulator,** a new thread with each notice, at the largest text size, and on its side, where the light was cut beside the camera; and the thread list's lit cards. On an iPad Simulator, a new thread at rest.
- **With the real Codex** (`codexFromTheFieldToTheLine`): the turn went from the field to its line in 1 min 42 s. That model made no plan, so it had no step times to check: those of Codex are tested on recorded turns only.
- **Each change** was made against a test seen to fail first, but for four that only add cover (a card changing its tone where it is, the list's drawing order, an answer pressed right after a step finishes, and plans of deleted and of two earlier turns). The order's test was seen to fail with the order taken out.
- **Not checked:** VoiceOver by hand, and a real iPhone.
