## 2026-12-24: A turn's several prompts

Checked on a Mac with 10 cores, in this branch's worktree on ad97aa57, while other sessions kept it very busy (load averages of 550 to 940). The decision is D-352. The tests ran against fixtures and a local PostgreSQL; no live provider, hub or iPhone was involved.

**The tests failed first.** On the code of ad97aa57 (with only the payload's accessor and an empty note added so the tests compile) all six new tests of the Mac's model failed, as did one of the two new ones for the phone, the thread's card on the phone, and the coordinator's prompt batch. The Mac's card stayed on the first prompt, and presses that should have sent nothing sent four more answers. The second new phone test, that the row's mark changes nothing for an answer given on that phone, passed before and after.

| Command | Result |
| --- | --- |
| `./Scripts/docs-index.sh --check` | passed |
| `swift format lint --strict` over the changed Swift files | nothing printed |
| `swift build --build-tests` | Build complete |
| CI's storage and coordinator tests | 885 tests in 114 suites passed |
| CI's discovery tests | 57 tests in 7 suites passed |
| CI's other tests | 3030 tests in 290 suites passed |
| CI's timing tests | 13 tests in 2 suites passed |
| `xcodebuild build -scheme B4App-iOS` for the Simulator, unsigned | succeeded |
| `xcodebuild build -scheme B4App-macOS`, unsigned | succeeded |

The filters and variables are those of the "Test" step of `.github/workflows/ci.yml`. The first and third groups ran at the same time in two processes on one PostgreSQL cluster; the other two ran alone.

**Not checked:** a real B4 turn that asks several things at once; the card, the popover and the thread's new words on screen, on the Mac or the phone; the Simulator's layout tests.
