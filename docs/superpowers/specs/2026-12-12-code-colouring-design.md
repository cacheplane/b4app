# Syntax colouring for code in replies: design

Status: approved by the owner on 2026-12-12 (look, approach and scope chosen in conversation; mockups in the visual companion).

## Intent

A fenced code block in a reply (`CodeFence`, D-236) is drawn in one colour. The hill climb's defect 17 and D-252's "Not done" list name the gap: no syntax colouring. Code an agent writes should be as easy to scan in b4app as in any editor or in the other agent apps, on the Mac and the phone, and the colours should belong to the app's own palette and feel native next to iOS 26 rather than look like a borrowed editor theme.

## Goals

- Colour the code in a reply's fenced blocks, while the reply streams and after it ends, on macOS and iOS.
- Use the "Accent family" look the owner picked: a few hues in the app's blue range and one warm tone, on the existing dark code card.
- Keep streaming cheap: a long block must not be re-coloured from the top on every push.

## Non-goals

- Step output, step input and diffs (`StepOutputBlock`) stay plain. Diffs belong to the separate "diff view" item in D-252. Owner's call: replies only.
- No change to the card: background, language label, Copy, font, size, padding and sideways scrolling stay as D-236 drew them.
- No theme setting, no per-user colours, no light code card.
- Inline code spans in prose stay as they are.

## Anti-goals

- Never alter the text: Copy, selection and VoiceOver get exactly the characters they get today.
- Never let colouring make the transcript slower to stream than it is today in a way a reader can notice.
- No third-party highlighter, JavaScript engine or C grammar in either app.

## Approaches considered

1. **highlight.js wrappers (Highlightr, HighlightSwift).** About 190 languages and ready themes, but ships JavaScriptCore work and a large script in both apps, re-colours the whole block on each run, and its themes would need mapping to our palette.
2. **Splash.** Small and Swift, but Swift-only and not maintained.
3. **Tree-sitter (SwiftTreeSitter plus grammars).** The most accurate and incremental, but a C grammar per language to build and ship: the heaviest build and size cost.
4. **Our own line-based highlighter (chosen).** A Foundation-only tokenizer, built the way `StreamingMarkdown` was (D-252): no dependency, colours straight from our palette, and a line that has ended is coloured once. It is less exact than a real parser on unusual code; that is acceptable for reading.

## The look (decided)

Six roles, each a new `LLA.Palette` / `LLA.Color` token next to `codeBg` and `codeFg`, the same value in light and dark (the card is dark in both). Contrast measured against `codeBg` light #0D0D0D / dark #161617:

| Role | What gets it | Colour | Contrast |
|---|---|---|---|
| keyword | language keywords (`let`, `func`, `export`, `for`, `do`, `const`, `return`, ...) | #7F98E0 (the dark-mode accent) | 6.9 / 6.4 |
| type | type names, shell variables (`$TMPDIR`, `${X}`), JSON keys | #A3B5EA (accent hover) | 9.6 / 8.9 |
| string | string literals, including their quotes | #D9C08A | 11.0 / 10.2 |
| number | numbers and `true` / `false` / `nil` / `null` / `None` | #E0A07A | 8.8 / 8.2 |
| comment | comments | #8E8E93 (iOS system grey; the first mockup's #6E6E73 was 3.8:1 and was raised) | 6.0 / 5.6 |
| plain | everything else | `codeFg` #ECECEC, unchanged | 16.5 / 15.3 |

Weight and style do not change (no bold, no italic; the bundled mono is used as today). Colour is decoration only; nothing is conveyed by colour alone.

## Languages

Swift; shell (`bash`, `sh`, `zsh`, `shell`, `console`); JSON (`json`, `jsonc`); TypeScript and JavaScript (`ts`, `tsx`, `typescript`, `js`, `jsx`, `javascript`, `mjs`); Python (`py`, `python`); Rust (`rs`, `rust`); YAML (`yaml`, `yml`). The fence's info word is matched case-insensitively. Any other language, or a fence with none, is drawn plain exactly as today.

## How it works (decided parts)

- **A new Foundation-only module** (working name `CodeHighlight`) that links on iOS, used only by `WorkspaceUI`, like `StreamingMarkdown`. It has no SwiftUI: it returns, per line, the ranges of each role and the state the line ends in (inside a block comment, a multi-line string, a heredoc, or none).
- **Line by line, with carried state.** A line is tokenized from the state the previous line ended in, so a multi-line comment or string stays coloured across lines.
- **Streaming.** A block's completed lines (those ended by a newline) are kept with their result and end state and are not tokenized again while their text and starting state are unchanged; only the line still arriving is tokenized on each push. When the reply ends nothing is recoloured unless the text changed.
- **Drawing.** `CodeFence` builds its one `Text` from an `AttributedString` with foreground colours on the ranges, so selection, sideways scrolling, Copy and accessibility behave as now. The cache lives with the view the way `StepOutputBlock`'s `Memo` does.

## Left to the builder

- Module and type names, the keyword lists per language, and the exact tokenizing rules (e.g. Swift raw strings and `#"..."#`, Python triple quotes, shell heredocs, TypeScript template literals with `${}`; treat what does not fit as plain rather than guess).
- Whether the per-line cache keys on line index plus text or on a prefix of the block.
- Tests: the tokenizer per language (each role, carried state across lines, unknown language plain, text unchanged), the streaming cache (a completed line is not re-tokenized; growing the last line recolours only it), and a `CodeFence` test that the drawn characters equal the code. A timing check alongside `ParserTimingTests` (gated by `B4APP_TIMING`) that colouring a block grows linearly with its length.
- A decision record (number from `Scripts/docs-index.sh --next` at PR time), `docs/milestones.md`, and before/after captures on the Mac and the phone.
