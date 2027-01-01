# Chat Transcript Step 2: Small Fixes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The iPhone's privacy manifest declares the `UserDefaults` it uses, every packaged or uploaded build's debug symbols are kept, and no endless SwiftUI animation is left in the sources.

**Architecture:** Two rules are held by tests that read the sources (`SourceScan`, a small helper): no `repeatForever`, and a manifest entry for each required-reason API the iPhone's code reaches. The symbols are one shell function, `keep_symbols`, in `Scripts/package-dist.sh`, called by both release scripts and tested in bats with a stand-in `dwarfdump`.

**Tech Stack:** Swift 6, Swift Testing, POSIX sh, bats 1.14, shellcheck 0.11.

**Spec:** `docs/superpowers/specs/2026-12-31-chat-transcript-defects-and-evidence-design.md`: Order step 2; section C, "Separate small fixes" (the first three); section F, "Storage" and F4, which rely on this.

## Global Constraints

- One branch, one pull request. It uses nothing from step 1 and can land before or after it. Step 3 (F1) needs Task 2 on `main` first.
- **Not here:** "CI timing JSON", the fourth item under "Separate small fixes", is step 1's in the Order table.
- Each test is seen to fail first. Swift: `./Scripts/test-swift.sh --filter '<Suites>'`, one heavy run at a time. Shell: `bats Scripts/tests/package-dist.bats`.
- Before each commit: `swift format lint --strict --recursive Sources Tests Apps Package.swift` for Swift; `shellcheck Scripts/package-dist.sh Scripts/tests/stubs/*` for shell. Stage files by name. End each message with `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.
- `Scripts/package-dist.sh` is POSIX sh, and its bats tests run on CI's Linux: no `ditto`, no `xcrun`, no GNU-only flags.
- Never run `Scripts/package.sh` or `Scripts/upload-ios.sh` as part of this plan: the first replaces and registers the owner's app, the second uploads. Task 3 has a check that needs neither.
- Exact values from the spec: `NSPrivacyAccessedAPICategoryUserDefaults`, reason `CA92.1`; `~/.b4app/symbols/<flavour>-<UTC time>/`; `B4APP_SYMBOLS_DIR` overrides the folder; the newest five are kept per flavour (the owner's question 8, at its default).
- No change to `Scripts/ci_scope.py`: `Apps/` and `Sources/` already run the `apple` job, which has the Swift tests, any other `Scripts/` path runs every job, and bats runs in the lint job always.

## What the code says where the spec is short

- **SwiftPM writes the dSYMs itself.** `swift build -c release` leaves `b4app-coordinator.dSYM` and `agent-workspace.dSYM` beside the binaries, and `xcodebuild` leaves `Agent Workspace.app.dSYM` in the products folder. Checked with `dwarfdump --uuid` on this Mac's earlier Release builds: they match the packaged binaries, also after signing. No `dsymutil` step.
- **The app is universal, the coordinator and CLI are arm64 only.** Compare sets of UUIDs with their architecture, not one UUID.
- **The spec's 195 MB is low.** The newest prod Mac set here is about 278 MB (app 200, CLI 41, coordinator 37), and the iPhone's about 81 MB. Five of each is about 1.8 GB per flavour. The pull request says so, since it bears on question 8.
- **The iPhone's sets are named `<flavour>-ios-<UTC time>`** (this plan's call). The spec gives no name; under the Mac's, five uploads would push out every Mac build.
- **`MirrorHost.swift:224` is not the only use.** `QRScannerView.swift:24` (Debug) and `LocalPreferences.swift:15` are in the iPhone's code too. `CA92.1` covers both: they are the app's own defaults. `WindowChrome.swift:123` is the Mac's alone (`#if os(macOS)`), and the scan does not read `#if`, so it counts too. That changes nothing today, since `UserDefaults` is the only category reached and the iPhone reaches it itself.
- **The widget needs no manifest of its own.** The widget binary in an archive of 2026-12-20 refers to no `UserDefaults` class (`nm -u`).
- **`Regex`'s `\b` is a trap here.** Swift's default word boundary sees `UserDefaults.standard` as one word, so `\bUserDefaults\b` misses the very line the spec cites, and a `Regex` over every source line took over a minute in a debug build. `SourceScan` uses `NSRegularExpression`, which does neither.

## Review Focus

1. A stale dSYM from an earlier build sits beside a new binary, or both sides print no UUID at all: packaging stops, and nothing is kept as if it matched. Task 3.
2. The disk fills while symbols are copied: no half set is left, and no older set was removed for it. Task 3.
3. The sixth build of a flavour is packaged: only that flavour's oldest Mac set goes, never the iPhone's, another flavour's, or a folder the owner put there. Task 3.
4. A new module or a new API (file dates, uptime) enters the iPhone's code by an import: the manifest test covers it with no list to update. Task 2.
5. A source scan that silently reads nothing passes for ever: each scan has a control that must be found. Tasks 1, 2.

---

### Task 1: No endless SwiftUI animation

**Files:**
- Create: `Tests/WorkspaceUITests/SourceScan.swift`, `Tests/WorkspaceUITests/EndlessMotionTests.swift`
- Modify: `Sources/WorkspaceUI/Theme/LLAControls.swift:175-203` (`LLAStateDot`), `AGENTS.md` (Layout, the sentence on `Theme/LayerMotion.swift`)

**Interfaces:**
- Consumes: nothing.
- Produces, for Task 2 and for steps 8 and 12, whose source checks use `code(in:)`:

```swift
/// The apps' own sources as text, for the tests that hold a rule over all of them.
enum SourceScan {
  static let root: URL   // the checkout, from #filePath as GlyphTests finds it
  /// Every Swift file under a directory of the checkout, by its path from the root. Comment lines ("//") are emptied, not removed.
  static func code(in directory: String) throws -> [String: String]
  /// Each match's whole text, then its groups. `NSRegularExpression` with `.anchorsMatchLines`, not `Regex`.
  static func matches(of pattern: String, in text: String) throws -> [[String]]
}
```

- [ ] **Step 1: Write `SourceScan` and the failing test**

`SourceScan`'s comment says why it is not `Regex` (see "What the code says").

```swift
@Suite struct EndlessMotionTests {
  /// A repeating SwiftUI animation draws the whole window for every frame (D-419). Motion that goes on for
  /// as long as something does is Core Animation's: `LayerMotion`, `BreathingLight`.
  @Test func nothingRepeatsForeverInSwiftUI() throws {
    func files(naming word: String) throws -> [String] {
      try ["Sources", "Apps"].flatMap { directory in
        try SourceScan.code(in: directory)
          .filter { try !SourceScan.matches(of: word, in: $0.value).isEmpty }.map(\.key)
      }.sorted()
    }
    #expect(try files(naming: "repeatForever") == [])
    // The control: the scan reads the files where such motion belongs.
    #expect(
      try files(naming: "CABasicAnimation") == [
        "Sources/WorkspaceUI/Theme/BreathingLight.swift", "Sources/WorkspaceUI/Theme/LayerMotion.swift",
      ])
  }
}
```

- [ ] **Step 2: Run it and see it fail**

Run: `./Scripts/test-swift.sh --filter 'EndlessMotionTests'`
Expected: FAIL, `["Sources/WorkspaceUI/Theme/LLAControls.swift"] == []`. The control passes.

- [ ] **Step 3: Make `LLAStateDot`'s ring still**

Delete `pulse`, `reduceMotion` and the `.onAppear`. The ring for `.running` and `.stopping` stays, at opacity `0.3`, line 1.5, 14 by 14. The type's comment says the ring is still. The three callers (`TranscriptView.swift:489`, `RuntimeRequestView.swift:61`, `AsyncQuestionCard.swift:20`) pass `.unknown` or `.waiting` and look as before.

- [ ] **Step 4: Run it and see it pass**

Run: `./Scripts/test-swift.sh --filter 'EndlessMotionTests|GlyphTests'`
Expected: PASS.

- [ ] **Step 5: Say it in AGENTS.md, lint, commit**

After "Theme/LayerMotion.swift … (D-419)", add that `EndlessMotionTests` fails on `repeatForever` in `Sources` or `Apps`, and that `SourceScan` is the helper for a rule over the sources.

```bash
git add Tests/WorkspaceUITests/SourceScan.swift Tests/WorkspaceUITests/EndlessMotionTests.swift Sources/WorkspaceUI/Theme/LLAControls.swift AGENTS.md
git commit -m "Keep the state dot's ring still and forbid endless SwiftUI animation"
```

### Task 2: The privacy manifest says what the iPhone uses

**Files:**
- Create: `Tests/WorkspaceUITests/PrivacyManifestTests.swift`
- Modify: `Apps/iOS/B4App/PrivacyInfo.xcprivacy` (the comment, and `NSPrivacyAccessedAPITypes`), `docs/milestones.md:980` (the "iPhone privacy manifest" row's evidence)

**Interfaces:**
- Consumes: `SourceScan.root`, `SourceScan.code(in:)`, `SourceScan.matches(of:in:)` from Task 1.
- Produces: the manifest's `UserDefaults` entry, which step 3 (F1's `inUse` key) needs; and a test that steps 3 and 12 must keep green. F2's `SuspendingClock` and `clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)` need no entry; `systemUptime` or `mach_absolute_time` would.

- [ ] **Step 1: Write the failing test**

```swift
@Suite struct PrivacyManifestTests {
  /// Apple's required-reason categories and the names that reach them.
  private static let categories: [String: String] = [
    "NSPrivacyAccessedAPICategoryUserDefaults": #"\bUserDefaults\b|@AppStorage\b"#,
    "NSPrivacyAccessedAPICategoryFileTimestamp":
      #"\b(creationDate|modificationDate|fileModificationDate|contentModificationDate|creationDateKey|contentModificationDateKey)\b|\bf?getattrlist(at|bulk)?\(|\b[fl]?stat(at)?\("#,
    "NSPrivacyAccessedAPICategorySystemBootTime": #"\bsystemUptime\b|\bmach_absolute_time\b"#,
    "NSPrivacyAccessedAPICategoryDiskSpace":
      #"\bvolume(Available|Total)Capacity|\bsystem(Free)?Size\b|\bf?statv?fs\("#,
    "NSPrivacyAccessedAPICategoryActiveKeyboards": #"\bactiveInputModes\b"#,
  ]

  private static func reached(by code: String) throws -> Set<String> {
    Set(try categories.filter { try !SourceScan.matches(of: $0.value, in: code).isEmpty }.keys)
  }

  /// The iPhone's two targets and every module of ours they import, directly or through another. `#if` is not
  /// read, so a Mac-only use in a shared module counts as the iPhone's: check who uses it before adding an entry.
  private static func phoneSources() throws -> [String: [String: String]]   // directory: its code

  @Test func theScanFollowsImportsAndStopsAtTheMac() throws {
    #expect(
      Set(try Self.phoneSources().keys) == [
        "Apps/iOS/B4App", "Apps/iOSWidget", "Sources/CodeHighlight", "Sources/StreamingMarkdown",
        "Sources/WorkspaceClient", "Sources/WorkspaceMirror", "Sources/WorkspaceProtocol",
        "Sources/WorkspaceSecrets", "Sources/WorkspaceSync", "Sources/WorkspaceUI",
      ])
  }

  /// The control: each category is recognised, and what needs no reason is not.
  @Test(arguments: [
    ("UserDefaults.standard", "NSPrivacyAccessedAPICategoryUserDefaults"),
    ("values.contentModificationDate", "NSPrivacyAccessedAPICategoryFileTimestamp"),
    ("fstatat(fd, name, &info, 0)", "NSPrivacyAccessedAPICategoryFileTimestamp"),
    ("ProcessInfo.processInfo.systemUptime", "NSPrivacyAccessedAPICategorySystemBootTime"),
    ("values.volumeAvailableCapacityForImportantUsage", "NSPrivacyAccessedAPICategoryDiskSpace"),
    ("fstatfs(fd, &volume)", "NSPrivacyAccessedAPICategoryDiskSpace"),
    ("UITextInputMode.activeInputModes", "NSPrivacyAccessedAPICategoryActiveKeyboards"),
    ("ContinuousClock.now", nil),
    ("clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)", nil),
    (#"@SceneStorage("collapsedEnvironments")"#, nil),
  ] as [(String, String?)])
  func eachCategoryIsRecognised(code: String, category: String?) throws {
    #expect(try Self.reached(by: code) == Set([category].compactMap { $0 }))
  }

  /// One entry for each API the iPhone's code reaches, and none for one it no longer does.
  @Test func theManifestDeclaresEachAPIThePhoneReaches() throws {
    let file = SourceScan.root.appendingPathComponent("Apps/iOS/B4App/PrivacyInfo.xcprivacy")
    let manifest = try #require(
      try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
    let entries = try #require(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
    var reasons: [String: [String]] = [:]
    for entry in entries {
      let type = try #require(entry["NSPrivacyAccessedAPIType"] as? String)
      reasons[type] = try #require(entry["NSPrivacyAccessedAPITypeReasons"] as? [String])
    }
    let reached = try Self.phoneSources().values.flatMap(\.values).reduce(into: Set<String>()) {
      $0.formUnion(try Self.reached(by: $1))
    }
    #expect(Set(reasons.keys) == reached)
    #expect(reasons == ["NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"]])
  }
}
```

`phoneSources()` starts from the two `Apps/` directories and follows `^\s*(?:@\w+(?:\([^)]*\))?\s+)?(?:public\s+)?import\s+(\w+)` wherever `Sources/<name>` exists.

- [ ] **Step 2: Run it and see it fail**

Run: `./Scripts/test-swift.sh --filter 'PrivacyManifestTests'`
Expected: only `theManifestDeclaresEachAPIThePhoneReaches` FAILS: `[]` is not `["NSPrivacyAccessedAPICategoryUserDefaults"]`.

- [ ] **Step 3: Add the entry and correct the comment**

```xml
  <key>NSPrivacyAccessedAPITypes</key>
  <array>
    <dict>
      <key>NSPrivacyAccessedAPIType</key>
      <string>NSPrivacyAccessedAPICategoryUserDefaults</string>
      <key>NSPrivacyAccessedAPITypeReasons</key>
      <array>
        <string>CA92.1</string>
      </array>
    </dict>
  </array>
```

In the comment, replace from "No required-reason API in the iOS-linked modules" to the end with: `UserDefaults` holds the app's own small choices on this device (CA92.1); no other required-reason API is used; `PrivacyManifestTests` reads the sources and fails until an API used there has its entry here (D-051, D-NNN). Leave the text on collected data as it is.

- [ ] **Step 4: Run it and see it pass**

Run: `plutil -lint Apps/iOS/B4App/PrivacyInfo.xcprivacy && ./Scripts/test-swift.sh --filter 'PrivacyManifestTests'`
Expected: `OK`, then PASS.

- [ ] **Step 5: Milestone row, lint, commit**

The row's evidence gains `PrivacyManifestTests`; its status stays "Implemented only" until a build with the entry passes App Store Connect.

```bash
git add Tests/WorkspaceUITests/PrivacyManifestTests.swift Apps/iOS/B4App/PrivacyInfo.xcprivacy docs/milestones.md
git commit -m "Declare the iPhone's UserDefaults in its privacy manifest"
```

### Task 3: A packaged Mac build keeps its symbols

**Files:**
- Create: `Scripts/tests/stubs/dwarfdump` (executable, bash)
- Modify: `Scripts/package-dist.sh` (`keep_symbols`), `Scripts/package.sh:389-390` (the call, between signing and "==> Zipping"; its header), `Scripts/tests/package-dist.bats`, `README.md` ("Install (packaged app)", after the signing paragraph), `AGENTS.md` (Commands, the flavours line)

**Interfaces:**
- Consumes: nothing.
- Produces, for Task 4 and for F4's readable stacks:

```sh
# keep_symbols <set> <binary> <dSYM> [<binary> <dSYM>]…: copy a build's dSYMs to
# ${B4APP_SYMBOLS_DIR:-~/.b4app/symbols}/<set>-<UTC time>/, and keep the newest five of <set>. Fails, keeping
# nothing, when a dSYM is missing or its UUIDs are not its binary's.
```

- [ ] **Step 1: Write the stub and the failing tests**

The stub takes exactly `--uuid <path>`. A stand-in binary is a text file with one `AAAA (arm64)` per line; the stub prints each non-empty line as `UUID: AAAA (arm64) <file>`, reads `Contents/Resources/DWARF/*` for a dSYM, and exits 1 for a path that is not there.

Add to `setup()`:

```bash
  PATH="$BATS_TEST_DIRNAME/stubs:$PATH"
  export B4APP_SYMBOLS_DIR="$BATS_TEST_TMPDIR/symbols"
```

And after the existing tests (no bare `[[ … ]]`: under this Mac's bash 3.2 a false one that is not a test's last line does not fail it):

```bash
# binary <path> <uuid line>…: a stand-in executable, whose lines the stub dwarfdump prints as UUIDs.
binary() { mkdir -p "$(dirname "$1")" && printf '%s\n' "${@:2}" > "$1"; }
# pair <name> <uuid line>…: build/<name> and build/<name>.dSYM with the same UUIDs.
pair() {
  binary "$BATS_TEST_TMPDIR/build/$1" "${@:2}"
  binary "$BATS_TEST_TMPDIR/build/$1.dSYM/Contents/Resources/DWARF/$1" "${@:2}"
}
kept() { (cd "$B4APP_SYMBOLS_DIR" 2>/dev/null && find . -mindepth 1 -maxdepth 1 | sed 's|^\./||' | LC_ALL=C sort); }

@test "a build's symbols are kept together under its flavour and the UTC time" {
  pair "Agent Workspace" "AAAA (arm64)"
  pair agent-workspace "BBBB (arm64)"
  cd "$BATS_TEST_TMPDIR/build"
  run keep_symbols prod "Agent Workspace" "Agent Workspace.dSYM" agent-workspace agent-workspace.dSYM
  [ "$status" -eq 0 ]
  kept | grep -Eqx 'prod-[0-9]{8}T[0-9]{6}Z'
  [ "$(kept | wc -l)" -eq 1 ]
  [ "$(cat "$B4APP_SYMBOLS_DIR/$(kept)/Agent Workspace.dSYM/Contents/Resources/DWARF/Agent Workspace")" = "AAAA (arm64)" ]
  [ -d "$B4APP_SYMBOLS_DIR/$(kept)/agent-workspace.dSYM" ]
}

@test "symbols of another build stop the packaging and nothing is kept" {
  pair app "AAAA (arm64)"
  pair cli "BBBB (arm64)"
  cd "$BATS_TEST_TMPDIR/build"
  binary cli "CCCC (arm64)"
  run keep_symbols prod app app.dSYM cli cli.dSYM
  [ "$status" -eq 1 ]
  grep -qF "cli.dSYM" <<< "$output"
  [ -z "$(kept)" ]
}

@test "a universal binary matches in either order, and not with one architecture missing" {
  pair app "AAAA (arm64)" "BBBB (x86_64)"
  cd "$BATS_TEST_TMPDIR/build"
  binary app "BBBB (x86_64)" "AAAA (arm64)"
  run keep_symbols prod app app.dSYM
  [ "$status" -eq 0 ]
  binary app.dSYM/Contents/Resources/DWARF/app "AAAA (arm64)"
  run keep_symbols beta app app.dSYM
  [ "$status" -eq 1 ]
}

@test "missing symbols, or a pair with no UUID, are a failure and not a match" {
  pair app "AAAA (arm64)"
  pair bare ""
  cd "$BATS_TEST_TMPDIR/build"
  run keep_symbols prod app gone.dSYM
  [ "$status" -eq 1 ]
  run keep_symbols prod bare bare.dSYM
  [ "$status" -eq 1 ]
  [ -z "$(kept)" ]
}

@test "the newest five of a flavour stay and nothing else is touched" {
  pair app "AAAA (arm64)"
  for day in 1 2 3 4 5 6; do mkdir -p "$B4APP_SYMBOLS_DIR/prod-2026010${day}T000000Z"; done
  mkdir -p "$B4APP_SYMBOLS_DIR/prod-ios-20250101T000000Z" "$B4APP_SYMBOLS_DIR/beta-20250101T000000Z" \
    "$B4APP_SYMBOLS_DIR/prod-notes"
  cd "$BATS_TEST_TMPDIR/build"
  run keep_symbols prod app app.dSYM
  [ "$status" -eq 0 ]
  [ "$(kept | grep -c '^prod-[0-9]')" -eq 5 ]
  [ ! -e "$B4APP_SYMBOLS_DIR/prod-20260102T000000Z" ]
  [ -d "$B4APP_SYMBOLS_DIR/prod-20260103T000000Z" ]
  [ -d "$B4APP_SYMBOLS_DIR/prod-ios-20250101T000000Z" ]
  [ -d "$B4APP_SYMBOLS_DIR/beta-20250101T000000Z" ]
  [ -d "$B4APP_SYMBOLS_DIR/prod-notes" ]
}

@test "a copy that fails leaves no half set and removes no old one" {
  pair app "AAAA (arm64)"
  for day in 1 2 3 4 5; do mkdir -p "$B4APP_SYMBOLS_DIR/prod-2026010${day}T000000Z"; done
  cd "$BATS_TEST_TMPDIR/build"
  cp() { return 1; }
  run keep_symbols prod app app.dSYM
  [ "$status" -eq 1 ]
  [ "$(kept | wc -l)" -eq 5 ]
}

@test "symbols go to ~/.b4app/symbols unless told otherwise" {
  pair app "AAAA (arm64)"
  cd "$BATS_TEST_TMPDIR/build"
  unset B4APP_SYMBOLS_DIR
  HOME="$BATS_TEST_TMPDIR/home" run keep_symbols beta app app.dSYM
  [ "$status" -eq 0 ]
  [ "$(find "$BATS_TEST_TMPDIR/home/.b4app/symbols" -name app.dSYM | wc -l)" -eq 1 ]
}

# call <script>: the script's own keep_symbols command, run with stand-in variables and only printed.
call() {
  sed -n '/^keep_symbols /,/[^\\]$/p' "$BATS_TEST_DIRNAME/../$1" > "$BATS_TEST_TMPDIR/call.sh"
  [ -s "$BATS_TEST_TMPDIR/call.sh" ]
  # shellcheck disable=SC1091,SC2034
  (
    keep_symbols() { printf '%s\n' "$@"; }
    FLAVOR=beta APP=app WRAPPER=wrapper BIN=bin DERIVED=derived XCODE_CONFIG=Release-Beta
    ARCHIVE=archive OUT=out
    . "$BATS_TEST_TMPDIR/call.sh"
  )
}
line() { grep -n -m1 -F -- "$2" "$BATS_TEST_DIRNAME/../$1" | cut -d: -f1; }

@test "package.sh keeps the app's, the coordinator's and the CLI's symbols before it zips" {
  [ "$(call package.sh)" = "beta
app/Contents/MacOS/Agent Workspace
derived/Build/Products/Release-Beta/Agent Workspace.app.dSYM
wrapper/Contents/MacOS/b4app-coordinator
bin/b4app-coordinator.dSYM
app/Contents/Helpers/agent-workspace
bin/agent-workspace.dSYM" ]
  [ "$(line package.sh 'keep_symbols "$FLAVOR"')" -lt "$(line package.sh 'echo "==> Zipping"')" ]
}
```

- [ ] **Step 2: Run them and see them fail**

Run: `chmod +x Scripts/tests/stubs/dwarfdump && bats Scripts/tests/package-dist.bats`
Expected: the three old tests pass and the eight new ones fail. The refusals ask for status 1, not just any failure, so that a missing `keep_symbols` (127) does not pass for one.

- [ ] **Step 3: Implement `keep_symbols` in `Scripts/package-dist.sh`**

- The body is a subshell, `keep_symbols() ( … )`, so none of its names reach the sourcing script. Each failure is an explicit `exit 1`, since `set -e` is off inside `run`.
- UUIDs: the second and third fields of `dwarfdump --uuid`'s `UUID:` lines, sorted. An empty list never matches. The message names the dSYM and the binary.
- Time: `date -u +%Y%m%dT%H%M%SZ`. A set already at that name is an error, never merged into.
- Fill `<set>-<time>.partial`, removed by an `EXIT` trap, and rename it when every pair is in. Copy with `cp -R`. Remove old sets only after the rename, matching `<set>-[0-9]*Z`, newest by name.
- Print `Symbols: <folder>`.

- [ ] **Step 4: Call it from `Scripts/package.sh`, before `echo "==> Zipping"`**

Here the binaries are final, and a mismatch stops before anything goes to Apple. A build whose notarization then fails still counts among the five.

```sh
echo "==> Keeping the symbols"
keep_symbols "$FLAVOR" \
  "$APP/Contents/MacOS/Agent Workspace" "$DERIVED/Build/Products/$XCODE_CONFIG/Agent Workspace.app.dSYM" \
  "$WRAPPER/Contents/MacOS/b4app-coordinator" "$BIN/b4app-coordinator.dSYM" \
  "$APP/Contents/Helpers/agent-workspace" "$BIN/agent-workspace.dSYM"
```

- [ ] **Step 5: Run the tests and see them pass**

Run: `bats Scripts/tests && shellcheck Scripts/package-dist.sh Scripts/tests/stubs/*`
Expected: all pass, no output from shellcheck.

- [ ] **Step 6: Check it once with the real tools, packaging nothing**

```bash
swift build -c release --product agent-workspace
BIN=$(swift build -c release --show-bin-path); export B4APP_SYMBOLS_DIR=$(mktemp -d)
sh -euc '. ./Scripts/package-dist.sh; keep_symbols try "$1/agent-workspace" "$1/agent-workspace.dSYM"' sh "$BIN"
D=$(echo "$B4APP_SYMBOLS_DIR"/try-*/agent-workspace.dSYM/Contents/Resources/DWARF/agent-workspace)
atos -o "$D" -arch arm64 "$(nm "$D" | awk '/SessionService/ && / t /{print $1; exit}')"
rm -rf "$B4APP_SYMBOLS_DIR"
```

Expected: a function of `SessionService` with a Swift file and line. A name with no file means the dSYM is hollow: stop, since the UUID check cannot see that.

- [ ] **Step 7: Say where they are, commit**

`package.sh`'s header, `README.md` and the flavours line of `AGENTS.md`: the folder, `B4APP_SYMBOLS_DIR`, five per flavour, about 280 MB each. The README also gives the `atos -o <dSYM's DWARF file> -arch arm64 -l <load address> <address>` line that reads a stack.

```bash
git add Scripts/package-dist.sh Scripts/package.sh Scripts/tests/package-dist.bats Scripts/tests/stubs/dwarfdump README.md AGENTS.md
git commit -m "Keep each packaged Mac build's symbols"
```

### Task 4: An uploaded iPhone build keeps its symbols

**Files:**
- Modify: `Scripts/upload-ios.sh:22` (source `package-dist.sh`), `:151` (the call, before "==> Uploading"; its header), `Scripts/package-dist.sh:2` (its header names `package.sh` as the only script that sources it), `Scripts/tests/package-dist.bats`, `README.md` ("TestFlight (iOS)"), `AGENTS.md` (the sentence Task 3 added)

**Interfaces:**
- Consumes: `keep_symbols` and the bats helpers `call` and `line` from Task 3.
- Produces: `<flavour>-ios-<UTC time>` sets, which F4 reads iPhone stacks with.

- [ ] **Step 1: Write the failing test**

```bash
@test "upload-ios.sh keeps the app's and the widget's symbols before it uploads" {
  [ "$(call upload-ios.sh)" = "beta-ios
out/ipa/Payload/Agent Workspace.app/Agent Workspace
archive/dSYMs/Agent Workspace.app.dSYM
out/ipa/Payload/Agent Workspace.app/PlugIns/B4App-iOSWidget.appex/B4App-iOSWidget
archive/dSYMs/B4App-iOSWidget.appex.dSYM" ]
  [ "$(line upload-ios.sh 'keep_symbols "$FLAVOR-ios"')" -lt "$(line upload-ios.sh 'altool --upload-app')" ]
  grep -qFx '. ./Scripts/package-dist.sh' "$BATS_TEST_DIRNAME/../upload-ios.sh"
}
```

- [ ] **Step 2: Run it and see it fail**

Run: `bats Scripts/tests/package-dist.bats --filter 'upload-ios'`
Expected: FAIL at `call`: the script has no `keep_symbols` command.

- [ ] **Step 3: Source the file and make the call**

After the `cd`, `. ./Scripts/package-dist.sh`; that file's header now says both scripts source it. The call goes between the `B4APP_UPLOAD=0` exit and `echo "==> Uploading"`: a dry run ships nothing, so it must not push a shipped build's symbols out. The binaries compared are the exported ones, which are what testers get.

```sh
echo "==> Keeping the symbols"
keep_symbols "$FLAVOR-ios" \
  "$OUT/ipa/Payload/Agent Workspace.app/Agent Workspace" "$ARCHIVE/dSYMs/Agent Workspace.app.dSYM" \
  "$OUT/ipa/Payload/Agent Workspace.app/PlugIns/B4App-iOSWidget.appex/B4App-iOSWidget" "$ARCHIVE/dSYMs/B4App-iOSWidget.appex.dSYM"
```

- [ ] **Step 4: Run it and see it pass**

Run: `bats Scripts/tests && sh -n Scripts/upload-ios.sh && shellcheck -x Scripts/upload-ios.sh Scripts/package-dist.sh`
Expected: all pass, no output.

- [ ] **Step 5: README, AGENTS.md, commit**

One sentence in "TestFlight (iOS)", and the same added to Task 3's sentence in `AGENTS.md`: an upload keeps the app's and the widget's symbols under `~/.b4app/symbols/<flavour>-ios-<UTC time>/`, five per flavour, counted apart from the Mac's.

```bash
git add Scripts/upload-ios.sh Scripts/package-dist.sh Scripts/tests/package-dist.bats README.md AGENTS.md
git commit -m "Keep each uploaded iPhone build's symbols"
```

### Task 5: The record and the pull request

**Files:**
- Create: `docs/decisions/D-NNN-small-fixes-before-measuring.md`
- Modify: `Apps/iOS/B4App/PrivacyInfo.xcprivacy` (the number in the comment)

**Interfaces:**
- Consumes: Tasks 1 to 4.
- Produces: the decision steps 3 and F4 cite.

- [ ] **Step 1: Take the number and write the decision**

`Scripts/docs-index.sh --next` prints it; put it in the file name, the entry and the manifest's comment. The entry **amends D-051** and **extends D-419**, with one nested line each for:
- the manifest's entry, its reason, and the test that replaces D-051's check by hand;
- where symbols are kept, that a UUID mismatch stops the release, five per flavour with the Mac's and the iPhone's counted apart, and that the number is the default until the owner answers;
- no `repeatForever` in the apps' sources; `LLAStateDot`'s ring, which never ran, is still.

- [ ] **Step 2: Check everything**

Run: `Scripts/docs-index.sh --check && bats Scripts/tests && ./Scripts/test-swift.sh --filter 'EndlessMotionTests|PrivacyManifestTests|GlyphTests' && swift format lint --strict --recursive Sources Tests Apps Package.swift && ! grep -n 'D-NNN' Apps/iOS/B4App/PrivacyInfo.xcprivacy docs/decisions/D-*-small-fixes-before-measuring.md`
Expected: every command succeeds and the last prints nothing.

- [ ] **Step 3: Commit and open the pull request**

```bash
git add docs/decisions/D-*-small-fixes-before-measuring.md Apps/iOS/B4App/PrivacyInfo.xcprivacy
git commit -m "Record the privacy, symbols and motion fixes"
```

The description says what was not run: no app was packaged and nothing was uploaded, so the first real `package.sh` and `upload-ios.sh` prove the two calls. It asks the owner question 8 with the measured sizes (Mac about 278 MB, iPhone about 81 MB a build). End it with `🤖 Generated with [Claude Code](https://claude.com/claude-code)`.
