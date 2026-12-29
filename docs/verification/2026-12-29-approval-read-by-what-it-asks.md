## 2026-12-29: An approval is read by what it asks

Checked on a Mac running macOS 26.5. No iPhone, live provider or hub was involved, and neither app was launched. The rule is hosted on the Mac with the real cards; the iPhone's layout ran in the harness on one Simulator.

**What was wrong.** D-381 lets the scroll over the message field pass a request that was read. A request was read once its card was whole in view or filled it. A heading of several lines fills it, so a new error shorter than the room, or another change, could bring the request's buttons into view though its command had never been. The buttons were live a second later.

**The fault, shown.** The same source without the one line that uses the new measure (`read.formIntersection(asked)`), which decides as main does: 27 tests, 4 of them failing with 11 issues.

| Test | Without the line | With it |
| --- | --- | --- |
| `aHeadingThatFillsTheViewIsNotWhatItAsks`: the real cards in a view of 40 pt that shows a heading only, then a short error. A command, a path, a reason, a tool, a question, a prompt | the scroll goes to its end in all six | it stays at the heading |
| The same, after what it asks was scrolled into view and back | goes to the error | the same |
| `aLongCommandIsReadByTheViewful`: a view of 100 pt with a heading and the start of a long command, at the largest text setting | goes to the error | stays |
| The same at the standard setting, and at the largest with the view full of the command | goes to the error | the same |
| `whatItAskedStaysSeen`: the heading alone; with a part of it; in two rooms that never show it | past it to the error | back to the request's top |
| The same: seen and scrolled back, the room shrinks to 77 pt, the text grows | goes to the error | the same |
| `noButtonsComeWithoutTheirWordsOrUnderAFingerOnAnothers`: 320,000 random changes, now a quarter of the walks with headings taller than the room | buttons without their words after every kind of change | none |

`whatItAsksIsInView` pins the measure to the point: longer than the view, shorter, at both kinds of text size, and in a list that hides it.

**The keyboard and a question's field.** With the whole question marked, its field included, less room, as the keyboard leaves, took a list that stood past the heading back to it: `theKeyboardLeavesTheListWhereItIs` failed with one question and with two. With only the header, the words and the options marked it still failed with two, since what is asked then reaches to the second question, which had not been in view. It passes now that less room alone moves nothing (`lessRoomMovesNothing`, which failed too; more room still goes to the top). `aQuestionsFieldIsNotWhatItAsks` failed before the marks and passes with them. These hold the offset of the list, not that the field is in view. On a small phone at the largest text the keyboard can also put all the parts into one scroll, which starts at its top, as before this change.

**Through the iPhone's two scrolls** (`whatItsOwnListShowedWasSeen`, at the largest text setting): the command is scrolled into view and back in the approvals' own list, then a short error puts everything into the one scroll around it. That scroll goes to the error; without the scrolling it stops at the approval's top. It passed at once, on the source as it was.

**The heading's height**, measured once with the iPhone's face and sizes in the width a card leaves it, by a test that is not kept:

| Text size | 375 pt phone | 402 pt phone |
| --- | --- | --- |
| Default, 17 pt | 22 pt | 22 pt |
| xLarge, 19 pt | 50 pt, two lines | 25 pt |
| xxLarge, 21 pt | 54 pt | 54 pt |
| xxxLarge, 23 pt | 60 pt | 60 pt |

With 40 pt of margins and spacing, a command begins 62 pt down at the default size and 90 to 100 pt down where the heading wraps. The least room of the requests' list is 77 pt, so there the command is out of view at a standard size too.

**Unit suites.** `DockedAnswerHoldTests`, `DockedRuleTests`, `RecoveryNoticeTests` and `DetailMinimumSizeTests`: 43 tests in 4 suites passed.

**On the Simulator** (iPhone 17 Pro, iOS 26.5): all of `ErrorNoticeTests`, 15 passed and none skipped, in one run on the final source and one before the change for the keyboard. They are unchanged, and hold the default and the largest text: an approval at the largest size with an error from its end, the next of two approvals, an approval over a question, a line that goes, an error under three requests, and nothing moving where there is room. In the picture of the approval at the largest size, on the 667 pt phone with the keyboard up, the room is about 100 pt and shows the first line of the heading and nothing else.

**Not shown on the iPhone's own layout.** The fault was shown by the rule and with the real cards hosted on the Mac, not in the harness: there the error at the largest size is taller than the 100 pt room, so the scroll goes to it with no button in view, before and after. No layout UI test was added, since the hosted ones show the fault.

**By reading only.** The thread list's cards and the Mac's thread card hold no memory of what was read, so a heading cannot satisfy it there. An iPad's thread has the same scroll.

**Not checked:** a real iPhone or iPad, VoiceOver by ear, a fast fling at the largest size, the iPhone's own keyboard opening at a question's field, and the full suites.
