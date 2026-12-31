## 2026-12-30: A changed type recompiles every target that reaches it

**The fault.** Pull request 527 gave `RequestOptions` a field. On GitHub (run 52882339389) the build restored from main compiled nothing in `WorkspaceMirrorTests`, which uses it, and the test process ended with signal 11. Here the same old objects crashed twice in two runs, and passed twice once recompiled.

**In a small package** (Swift 6.3.3), with a type in `Lib` held by a type in `Mid`, and `Far` and `App` that use `Mid`:

| `App` depends on | `Far` depends on | After the type gains a field |
| --- | --- | --- |
| `Mid`, `Far` | `Mid` | only `Lib` and `Mid` compile; signal 11 |
| `Mid`, `Far`, `Lib` | `Mid` | `App` compiles too, `Far` does not; signal 11 |
| all beneath it | all beneath it | all that use the type compile; right answers |

`Far` never imports `Lib`. `App`'s `main.swift`, which holds no such value, was not compiled again in the last case, so SwiftPM still picks the files.

**In this package,** the mirror, client and sync suites after each build, 530 tests:

| Step | `WorkspaceMirrorTests` compiled again | Tests |
| --- | --- | --- |
| The field removed, over a build made with the old `Package.swift` | yes | passed |
| The field added | yes | passed |
| The field removed | yes | passed |
| Nothing changed | no, nor any other module of ours | not run |

The first step is what a pull request meets in CI: a build from before this change, then new sources. So the key's version need not change for it.

**The check** failed 19 of 32 targets with the old `Package.swift` and none with the new one.
