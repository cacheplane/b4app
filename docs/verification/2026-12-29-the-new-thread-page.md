## 2026-12-29: The new-thread page

- **Tests:** `NewThreadGreetingTests`, `NewThreadStageTests`, `HorizonGatherTests`, and the new ones in `NewThreadHorizonTests`, `ComposerChoicesRowTests` and `ComposerRowPlacementTests`, each seen to fail first. On the iPhone Simulator, `testTheOptionsComeIntoTheField` and `testChoosingAFolderDoesNotRewind` in `GlassComposerTests`, and `testTheGreetingIsTheTitle` in `ErrorNoticeTests`.
- **The movement on the iPhone,** from a recording of the Simulator read frame by frame: the light runs down, the options come in, and a tap outside takes both back with the keyboard.
- **Full runs:** the Mac suite in its three parts, 4,803 tests, all passing but two on a machine under heavy load (`noResume`, a reader that did not start in time, and `anOptionTakesNoPressBeforeItHasCome`, whose press came too early; the second now presses until the option takes it). Both pass on their own, the second also three times at once. The four iPhone suites the page touches, 44 tests, all passing.
- **A fresh review** found nothing critical and two important things, both fixed with a test seen to fail first: an option could be pressed before it could be seen, and the options came at rest while the phone was only connecting.
- **Seen running:** the Mac in light and dark (a test app on made-up data), the iPhone and iPad Simulators: at rest, started, and back.
- **Not checked:** a real iPhone, VoiceOver by hand, and what the light costs while it moves.
