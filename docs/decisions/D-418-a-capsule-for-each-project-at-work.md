## 2026-12-29 (the projects' capsules)

- **D-418 A capsule for each project at work rests on the new-thread horizon (amends D-412).** The owner chose them from running mockups on 2026-12-29. The design is in `docs/superpowers/specs/2026-12-29-new-thread-page-design.md` ("Capsules").
  - **Which:** the Mac and an iPad at full width show one for each project with a thread working or with a card, by the thread list's own rules (`ProjectCapsules`); none on the iPhone, none with no work, and no total. Those that do not fit are in one, "+3". A project that needs the owner comes first, with the list's mark in place of its ring.
  - **Held still:** under the pointer, or while one is open, no capsule comes, goes, or changes place or width, and what finishes then is said only afterwards (`CapsuleShelf`): the row is centred, so any of these would move the others. An open one's rows keep their places too: one that ends says "Finished", and one that comes is last.
  - **Open:** a press opens one to its agents, and a row opens its thread. Nothing is approved there. A press outside only closes it; one in the field also starts writing; Esc closes it before it rests the page.
  - **Never a command or a path.** A step's own name is often its command or its path, and an agent's description can hold one, so a row says the kind of work ("Running a command", "Changing files"), not the popover's words.
  - **What moves at rest** is each ring's faint arc, one turn in six seconds, where D-412 had nothing move by itself. Core Animation turns it (`TurningArc`), since SwiftUI's own repeating animation has the main thread draw the window for each frame. It stands still under Reduce Motion and when the window is not in front.
  - **Reads:** a row on screen of a working thread reads its step as the list's popover does, so `beginPeek` has a second caller on the Mac.
  - **Turned down by the owner:** sparks, strands, a breathing light, a tide, and one capsule for the total.
