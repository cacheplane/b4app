# Chat transcript: the twelve plans in order

Spec: `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`. One plan is one branch and one pull request, landed in this order, each from a freshly fetched `origin/main`. Files are `2026-12-31-chat-transcript-<file>.md` in this folder. Nothing here has been built or run.

| Step | File | What it lands | Needs | Its decision |
|---|---|---|---|---|
| 1 | `01-evidence-counter-and-growth-tests` | `RenderWork`, the seeded workload, growth tests, count budgets, the timing numbers kept by CI | none | New; extends D-252's timing suite |
| 2 | `02-small-fixes` | Privacy manifest entry, kept debug symbols, no `repeatForever`, `SourceScan` | none | Amends D-051; extends D-419 |
| 3 | `03-fault-counters-and-diagnostics` | Fault counters in use, "On this device" in Diagnostics | 2 | New; amends none |
| 4 | `04-a1-window` | A reader's rows and an opened line stay; a jump has an outcome | 1 | Amends D-255, D-237, D-334, D-233 |
| 5 | `05-a2-connection` | Events go on after a gap; one repair at a time | 3 | Extends D-080; amends D-269 |
| 6 | `06-a3-read-position` | Reads carry their position; `LiveRows`, the one merge rule | 1, 3, 5 | Amends D-426 |
| 7 | `07-a4-live-b4-replies` | No "Partial reply." under a B4 reply that still grows | none | Extends D-316 |
| 8 | `08-signposts` | Marks for Instruments, with no content | 2; after 1 to 7 | New; extends step 1's |
| 9 | `09-c-evidence-text-and-shared-order` | No evidence text for closed rows; one order for transcript and card | 1, 4, 8 | Extends D-393; D-255 unchanged |
| 10 | `10-c-reveal-pace-and-settled-documents` | Reveal by elapsed time, only where seen; settled documents kept across threads | 1; after 9 | Amends D-252 |
| 11 | `11-counts-for-c1-c3` | A verdict on each of three suspected costs, and no fix | 1, 4; after 10 | New; amends none |
| 12 | `12-stall-meter-and-slow` | Stall meter, `/slow`, spans for opens and turns | 1, 2, 3; after 11 | New; extends step 3's |

Step 3 lands before 4 to 7, so there are numbers from before the fixes. Decision numbers are taken when each pull request opens.

**Since the plans were read at `3dd6359d`,** #529 (D-425) landed on `main`. No step raises the SwiftPM cache key, and line numbers in `ci.yml` have moved: find places by name.

## By hand, in no plan

- **Census** of real thread sizes: spec B, item 6. Needs decision 1.
- **Release floor trace** of one reveal tick: B, item 7. Needs decision 10.
- **MetricKit trial** for a week: F4. Needs decision 7.

Some plans also hold a step by hand. Ask the owner before step 10's live reply (real inference) and step 12's control in Release (takes the Mac's screen).

## For the owner

Numbered as in the spec. None blocks a step; where a default is given, the plans build it.

1. May the census run, once for each flavour in use?
2. Should B4 replies get the paced reveal (D.13)? It amends D-252, needs steps 6 and 7, and has no plan.
3. Live command output in the Mac's card: show it, or stop sending it into `detail`? No plan.
4. Numbers on in every flavour, `hosted` included? Default: yes (step 3).
5. README line 3. Default: left as it is.
6. The name `/slow`, and a Mac shortcut? Default: that name, no shortcut (step 12).
7. May the MetricKit trial run on your Mac and iPhone?
8. How many builds' symbols to keep? Default: the newest five per flavour (step 2). Measured for the plan: about 278 MB a Mac build and 81 MB an iPhone build, not the spec's 195 MB.
9. A visible notice when a jump cannot reach its step? Default: VoiceOver only (step 4).
10. When may the Release trace take the screen?

Two numbers to check: 300 rows held for a reader (step 4, a choice) and 2 MB of settled documents (step 10, a guess).

Also in no plan: the spec's section D (held for the owner) and section E (only if the numbers ask for it).
