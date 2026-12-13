# Syntax colouring for code in replies: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Colour the code in a reply's fenced blocks with the Accent family palette, while streaming and after, on the Mac and the phone.

**Architecture:** A new Foundation-only module, `CodeHighlight`, tokenizes one line at a time from the state the previous line ended in and returns role spans; a small cache (`CodeColouring`) keeps completed lines so a streaming block only re-tokenizes its last line. `WorkspaceUI`'s `CodeFence` turns the spans into an `AttributedString` with six new palette colours.

**Tech Stack:** Swift 6.2, SwiftUI, Swift Testing; no new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-12-code-colouring-design.md`

## Global Constraints

- `CodeHighlight` imports Foundation only, links on iOS, and has no SwiftUI; `WorkspaceUI` is its only user (same rules as `StreamingMarkdown`).
- No third-party package, JavaScript engine or C grammar.
- Colours, the same in light and dark: keyword #7F98E0, type #A3B5EA, string #D9C08A, number #E0A07A, comment #8E8E93, plain = `codeFg` #ECECEC (unchanged).
- No bold, no italic; the card (background, label, Copy, font, padding, sideways scroll) is unchanged.
- The drawn characters, Copy, selection and VoiceOver get exactly the fence's text.
- Languages and fence words (first word of the info string, case-insensitive): swift; shell = `bash sh zsh shell console`; json = `json jsonc`; typescript = `ts tsx typescript js jsx javascript mjs`; python = `py python`; rust = `rs rust`; yaml = `yaml yml`. Anything else, or no word: plain, as today.
- Only reply fences (`CodeFence`). `StepOutputBlock`, step input and diffs stay plain.
- Where a construct is not covered, draw it plain rather than guess.
- `swift format lint --strict` clean; decision file and milestones per AGENTS.md.

## Review Focus

1. Non-ASCII text (emoji, CJK, combining marks) before a token: the colour must land on the token's characters, not shifted. Pinned in Task 1 (offsets) and Task 5 (`attributed`).
2. CRLF line endings: `\r` stays in the text and nothing is shifted or dropped. Pinned in Task 5.
3. An unclosed single-line string (Swift/TS/Python/Rust `"abc` with no closing quote): it colours to the end of that line only; the next line starts fresh. Pinned in Task 2.
4. A block whose earlier text changes between pushes (not only appended): the cache must recolour from the first changed line. Pinned in Task 4.
5. One very long line (minified JSON) and a very long block: cost grows linearly. Pinned in Task 6.

---

### Task 1: The `CodeHighlight` module, its types and the language words

**Files:**
- Create: `Sources/CodeHighlight/CodeHighlight.swift` (types), `Sources/CodeHighlight/CodeLanguage.swift`
- Modify: `Package.swift` (library product, target with `swiftSettings: concurrency`, test target `CodeHighlightTests`, `WorkspaceUI` depends on it), `AGENTS.md` Layout (one line beside `StreamingMarkdown`'s)
- Test: `Tests/CodeHighlightTests/CodeLanguageTests.swift`, `Tests/CodeHighlightTests/Spans.swift` (test helper)

**Interfaces:**
- Produces:
  - `public enum CodeRole: Sendable, Hashable { case keyword, type, string, number, comment }`
  - `public struct CodeSpan: Sendable, Hashable { public var role: CodeRole; public var range: Range<Int> }` — `range` counts Unicode scalars from the start of the line.
  - `public struct LineState: Sendable, Hashable { public static let start: LineState }` — opaque; languages store what they carry (block comment, multi-line string and its delimiter, heredoc word).
  - `public struct LineResult: Sendable, Hashable { public var spans: [CodeSpan]; public var end: LineState }`
  - `public enum CodeLanguage: Sendable, Hashable { case swift, shell, json, typescript, python, rust, yaml; public init?(fenceInfo: String?) }`
  - `public enum CodeHighlighter { public static func line(_ text: Substring, language: CodeLanguage, from state: LineState) -> LineResult }` (per-language bodies arrive in Tasks 2–3; until then it returns no spans).
  - Test helper `func roles(_ line: String, _ language: CodeLanguage, from: LineState = .start) -> [(String, CodeRole)]` mapping each span to its text, in order.

- [ ] **Step 1: Write the failing tests** in `CodeLanguageTests`:
  - `theFenceWordPicksTheLanguage`: `CodeLanguage(fenceInfo: "bash") == .shell`, `"ZSH"` → `.shell`, `"tsx"` → `.typescript`, `"mjs"` → `.typescript`, `"yml"` → `.yaml`, `"rs"` → `.rust`, `"jsonc"` → `.json`, `"swift title=Package.swift"` → `.swift`.
  - `anUnknownOrMissingWordIsPlain`: `"haskell"`, `""`, `nil`, `"  "` → `nil`.
  - `spanOffsetsCountScalars`: a `CodeSpan(role: .string, range: 3..<6)` applied by the helper to `"é🙂 \"a\""` yields `"\"a\""` — the helper itself is the offset contract later tasks use.
- [ ] **Step 2: Run** `swift test --filter CodeLanguageTests` — Expected: FAIL (module missing).
- [ ] **Step 3: Implement** the types, `CodeLanguage.init?(fenceInfo:)` (first whitespace-separated word, lowercased, table above), the empty `CodeHighlighter.line`, the Package entries and the AGENTS.md line.
- [ ] **Step 4: Run** `swift test --filter CodeLanguageTests` — Expected: PASS. Also `swift build`.
- [ ] **Step 5: Commit** `feat(code): a CodeHighlight module and the fence words it knows`

### Task 2: Tokenizing the C-family languages (Swift, TypeScript/JavaScript, Rust, JSON)

**Files:**
- Create: `Sources/CodeHighlight/Lexer.swift` (shared scanner: identifiers, numbers, strings, comments over a scalar array), `Sources/CodeHighlight/Languages/CFamily.swift` (a `Rules` value per language: keywords, literals (`true false nil null undefined None`, per language), type rule, line comment, block comment, string delimiters, multi-line delimiters)
- Test: `Tests/CodeHighlightTests/CFamilyTests.swift`

**Interfaces:**
- Consumes: Task 1 types.
- Produces: `CodeHighlighter.line` handles `.swift`, `.typescript`, `.rust`, `.json`.

Rules: a type is an identifier that starts with an uppercase letter (Swift, TS, Rust), plus TS's `string number boolean any void unknown never object bigint symbol`; a JSON string followed by optional spaces and `:` is a type (key), any other JSON string is a string; numbers include hex, binary, octal, `_` separators, decimals and exponents; a string colours with its quotes and escapes and any interpolation inside it; a single-line string that does not close colours to the end of the line and the line ends in `.start`.

- [ ] **Step 1: Write the failing tests** (each asserts `roles(...)` equals exactly the list):
  - `swiftKeywordsTypesStringsAndComments`: `let package = Package(name: "b4app") // hi` → `[("let",.keyword),("Package",.type),("\"b4app\"",.string),("// hi",.comment)]`
  - `swiftNumbersAndLiterals`: `let n = 0x1F + 3.5e2 + 1_000, ok = true, none = nil` → `let`.keyword, `0x1F` `3.5e2` `1_000` `true` `nil` .number
  - `swiftInterpolationStaysInTheString`: `print("a \(x + 1) b")` → `[("\"a \\(x + 1) b\"",.string)]`
  - `swiftRawString`: `let r = #"say "hi""#` → `let`.keyword, `#"say "hi""#`.string
  - `aBlockCommentCarriesAcrossLines`: line `x /* a` ends in a non-start state with `("/* a",.comment)`; from that state `b */ let y` → `[("b */",.comment),("let",.keyword)]`
  - `aMultiLineStringCarriesAcrossLines`: Swift `let s = """` then `  body` (from its end state) → `[("  body",.string)]`, then `  """` → `[("  \"\"\"",.string)]` ending in `.start`
  - `anUnclosedStringEndsWithItsLine` (Review Focus 3): Swift `let s = "abc` → `("\"abc",.string)` and `end == .start`; the next line `let t = 1` → `let`.keyword, `1`.number
  - `typescriptTypesAndTemplates`: `const limit: number = 20;` → `const`.keyword, `number`.type, `20`.number; `` export function cut(text: string) { return `a ${text}`; } `` → `export` `function`.keyword, `string`.type, `return`.keyword, `` `a ${text}` ``.string; a template that opens and does not close carries to the next line.
  - `rustLifetimesAreNotStrings`: `fn f<'a>(s: &'a str) -> Option<char> { 'x' }` → `fn`.keyword, `Option`.type, `'x'`.string (the `'a` lifetimes plain); `let r = r#"a "q" b"#;` → `let`.keyword, `r#"a "q" b"#`.string
  - `jsonKeysAreTypes`: `{"retries": 3, "verbose": false, "hub": "x", "n": null}` → `"retries"`.type, `3`.number, `"verbose"`.type, `false`.number, `"hub"`.type, `"x"`.string, `"n"`.type, `null`.number
  - `jsoncComments`: `"a": 1 // why` → key, number, `// why`.comment
- [ ] **Step 2: Run** `swift test --filter CFamilyTests` — Expected: FAIL (no spans).
- [ ] **Step 3: Implement** the scanner and the four rule sets. Keyword lists: each language's reserved words (Swift: declarations, statements, `self Self super`, `async await throws try some any in`; TS/JS: ES2023 reserved plus `type interface enum readonly as from of`; Rust: strict and reserved keywords plus `self Self crate super`).
- [ ] **Step 4: Run** `swift test --filter CodeHighlightTests` — Expected: PASS.
- [ ] **Step 5: Commit** `feat(code): colour Swift, TypeScript, Rust and JSON lines`

### Task 3: Shell, Python and YAML

**Files:**
- Create: `Sources/CodeHighlight/Languages/Shell.swift`, `Python.swift`, `YAML.swift`
- Test: `Tests/CodeHighlightTests/ScriptTests.swift`

**Interfaces:**
- Consumes: Task 1 types, Task 2 scanner.
- Produces: `CodeHighlighter.line` handles `.shell`, `.python`, `.yaml`.

- [ ] **Step 1: Write the failing tests:**
  - `shellVariablesInsideDoubleQuotes`: `export B4APP_DATA_DIR="$TMPDIR/b4"  # c` → `[("export",.keyword),("\"",.string),("$TMPDIR",.type),("/b4\"",.string),("# c",.comment)]`
  - `shellSingleQuotesHoldNoVariables`: `echo '$HOME'` → `[("'$HOME'",.string)]`
  - `shellLoopWords`: `for i in 1 2; do sleep 2; done` → `for` `in`.keyword, `1` `2`.number, `do`.keyword, `2`.number, `done`.keyword
  - `aHashInsideAWordIsNotAComment`: `git log a#b ${X:-1}` → `[("${X:-1}",.type)]`
  - `commandsArePlain`: `swift test --filter SyncTests` → `[]`
  - `aHeredocIsAStringUntilItsWord`: `cat <<EOF` ends non-start; `hello $X` from it → `[("hello ",.string),("$X",.type)]`; `EOF` → `[]` ending `.start`; `<<'EOF'` bodies hold no variables.
  - `pythonBasics`: `def f(x): return None  # c` → `def` `return`.keyword, `None`.number, `# c`.comment; `class Box(Base):` → `class`.keyword, `Box` `Base`.type
  - `pythonTripleQuotesCarry`: `s = """a` ends non-start; `b"""` → `[("b\"\"\"",.string)]` ending `.start`; `f"{x}"` is one string.
  - `yamlKeysValuesAndComments`: `retries: 3  # c` → `[("retries",.type),("3",.number),("# c",.comment)]`; `name: "b4app"` → key, string; `- on: true` → `on`.type, `true`.number; `plain: some words` → `[("plain",.type)]`; `---` → `[]`
- [ ] **Step 2: Run** `swift test --filter ScriptTests` — Expected: FAIL.
- [ ] **Step 3: Implement.** Shell keywords: `if then else elif fi for while until do done case esac in function return export local readonly declare unset`. A `#` starts a comment only at the line start or after whitespace. Numbers only as whole words of digits.
- [ ] **Step 4: Run** `swift test --filter CodeHighlightTests` — Expected: PASS.
- [ ] **Step 5: Commit** `feat(code): colour shell, Python and YAML lines`

### Task 4: The streaming cache

**Files:**
- Create: `Sources/CodeHighlight/CodeColouring.swift`
- Test: `Tests/CodeHighlightTests/CodeColouringTests.swift`

**Interfaces:**
- Consumes: `CodeHighlighter.line`, `LineState`, `CodeSpan`.
- Produces: `public final class CodeColouring { public init(language: CodeLanguage); public func lines(of code: String) -> [[CodeSpan]]; public private(set) var tokenizedLines: Int }` — one span list per line of `code` split on `"\n"` (a trailing newline gives a last empty line); `tokenizedLines` counts calls to `CodeHighlighter.line`, for tests. Not `Sendable`; owned by one view.

Rule: keep the previous code's completed lines (text, start state, result). On a new `code`, reuse a completed line while its text and start state match; tokenize from the first line that differs, and always the last, unfinished line. Compare by UTF-8 prefix so an appended push costs O(new text), not a re-split of the block.

- [ ] **Step 1: Write the failing tests:**
  - `aGrowingBlockTokenizesOnlyItsNewLines`: push `"let a = 1\nlet b"` then `"let a = 1\nlet b = 2\nlet c"`; after the second call `tokenizedLines` grew by 2 (line 2 finished, line 3 new), and the result equals `CodeColouring(language: .swift).lines(of:)` on the final text from scratch.
  - `growingTheLastLineRetokenizesOnlyIt`: `"let a"` → `"let ab"` → `"let abc"`: each call adds exactly 1.
  - `anEarlierChangeRecoloursFromThere` (Review Focus 4): `"x /* a\nb */ let y\nlet z"` then the same with line 1 changed to `"x // a"`: line 2 is no longer a comment (`b`, `*/` plain, `let`.keyword) and the result equals a fresh colouring.
  - `aTrailingNewlineEndsTheLastLine`: `"let a\n"` → two lines, the second `[]`.
- [ ] **Step 2: Run** `swift test --filter CodeColouringTests` — Expected: FAIL.
- [ ] **Step 3: Implement** `CodeColouring`.
- [ ] **Step 4: Run** `swift test --filter CodeHighlightTests` — Expected: PASS.
- [ ] **Step 5: Commit** `feat(code): colour a streaming block one new line at a time`

### Task 5: The palette and `CodeFence`

**Files:**
- Modify: `Sources/WorkspaceUI/Theme/LLATheme.swift` (six `Palette` / `Color` entries), `Sources/WorkspaceUI/TranscriptView.swift:565` (`CodeFence`)
- Create: `Sources/WorkspaceUI/Markdown/CodeColours.swift`
- Test: `Tests/WorkspaceUITests/CodeColoursTests.swift`, extend `Tests/WorkspaceUITests/CodeFenceViewTests.swift`

**Interfaces:**
- Consumes: `CodeLanguage(fenceInfo:)`, `CodeColouring`, `CodeSpan`, `CodeRole`.
- Produces:
  - `LLA.Palette.codeKeyword` (0x7F98E0), `.codeType` (0xA3B5EA), `.codeString` (0xD9C08A), `.codeNumber` (0xE0A07A), `.codeComment` (0x8E8E93), each `Dynamic(light: x, dark: x)`, and matching `LLA.Color` entries.
  - `enum CodeColours { static func colour(_ role: CodeRole) -> Color; static func attributed(_ code: String, lines: [[CodeSpan]]) -> AttributedString }` — the whole text in `codeFg`, each span's scalars in its role's colour.
  - `CodeFence` keeps a `CodeColouring` in a `@State` memo class (like `StepOutputBlock.Memo`), created for `CodeLanguage(fenceInfo: language)`; with no language it draws `Text(code)` as today.

- [ ] **Step 1: Write the failing tests** in `CodeColoursTests`:
  - `theTextIsExactlyTheCode` (and Review Focus 1, 2): for `"é🙂 let x = \"a\"\r\nlet y"` with Swift lines from `CodeColouring`, `String(attributed.characters) == code`.
  - `aSpanAfterNonASCIIColoursItsOwnCharacters`: in the same text the run whose colour is `codeString` covers exactly `"\"a\""`, and the run coloured `codeKeyword` on line 1 covers `let`.
  - `theRolesUseThePalette`: `colour(.keyword) == LLA.Color.codeKeyword` … for all five.
  - In `CodeFenceViewTests`, `colourDoesNotChangeTheBlocksSize`: a Swift fence and the same fence with language `"text"` measure the same size at width 420.
- [ ] **Step 2: Run** `swift test --filter 'CodeColoursTests|CodeFenceViewTests'` — Expected: FAIL.
- [ ] **Step 3: Implement** the palette entries, `CodeColours`, and `CodeFence`'s colouring; equality and accessibility label unchanged.
- [ ] **Step 4: Run** `swift test --filter 'WorkspaceUITests'` — Expected: PASS. Then `xcodebuild build` for `B4App-macOS` and `B4App-iOS` (commands in AGENTS.md) — Expected: BUILD SUCCEEDED.
- [ ] **Step 5: Commit** `feat(ui): code in a reply is coloured (Accent family)`

### Task 6: Timing, captures and the record

**Files:**
- Create: `Tests/CodeHighlightTests/CodeColouringTimingTests.swift`, `docs/decisions/D-NNN-code-in-a-reply-is-coloured.md`, captures under `docs/screenshots/` (`transcript-code-coloured-mac.png`, `phone-code-coloured-dark.png`)
- Modify: `.github/workflows/ci.yml:197` (filter `'ParserTimingTests|CodeColouringTimingTests'`), `AGENTS.md` (the `B4APP_TIMING` line names the new suite), `docs/milestones.md`, `docs/research/2026-11-14-agent-chat-hill-climb.md` (defect 17's "Dealt with": syntax colouring done, with the decision number)

- [ ] **Step 1: Write the timing suite**, gated like `ParserTimingTests` (`.enabled(if: B4APP_TIMING)`, `.serialized`, thread CPU time, best of five at n and 16n, fail at `long >= short * 64`; copy its `threadTime` and JSON-writing helpers): `aLongBlockStreamedLineByLineIsLinear` (Swift, n = 500 lines of ~80 characters, one `lines(of:)` call per pushed line), `aLongBlockStreamedInPiecesIsLinear` (pieces of 7 characters), `oneLongLineIsLinear` (Review Focus 5: minified JSON of n = 2,000 key/value pairs on one line, coloured once).
- [ ] **Step 2: Run** `B4APP_TIMING=1 swift test --filter CodeColouringTimingTests` — Expected: PASS (ratios printed near 16). If a test fails, the cache or scanner is quadratic: fix the code, not the bound.
- [ ] **Step 3: Full checks:** `swift format lint --strict --recursive Sources Tests Apps Package.swift`; `swift test` (with `B4APP_TEST_POSTGRES_DIR` set, as AGENTS.md describes) — Expected: all pass.
- [ ] **Step 4: Captures.** Build and run the Local Mac app; in a Codex thread ask for a short Swift, bash and JSON example; capture the reply. Same on the iPhone Simulator in dark mode. Check each colour against the spec table by eye and that Copy still copies the exact text (`pbpaste` / `xcrun simctl pbpaste`).
- [ ] **Step 5: Decision and docs.** Take the number with `Scripts/docs-index.sh --next`; the entry records the look (table and contrast), the languages, the scope (replies only; diffs remain the diff view), the approach and the rejected libraries, and amends nothing. Update milestones and the hill climb table. `Scripts/docs-index.sh --check` — Expected: OK.
- [ ] **Step 6: Commit** `docs: code colouring timing, captures and D-NNN`
