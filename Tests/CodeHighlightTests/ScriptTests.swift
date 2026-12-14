import CodeHighlight
import Testing

struct ScriptTests {
  @Test func shellVariablesInsideDoubleQuotes() {
    #expect(
      roles(#"export B4APP_DATA_DIR="$TMPDIR/b4"  # c"#, .shell) == [
        "export:keyword", #"":string"#, "$TMPDIR:type", #"/b4":string"#, "# c:comment",
      ])
  }

  @Test func shellSingleQuotesHoldNoVariables() {
    #expect(roles("echo '$HOME'", .shell) == ["'$HOME':string"])
  }

  @Test func shellLoopWords() {
    #expect(
      roles("for i in 1 2; do sleep 2; done", .shell) == [
        "for:keyword", "in:keyword", "1:number", "2:number", "do:keyword", "2:number", "done:keyword",
      ])
  }

  @Test func aHashInsideAWordIsNotAComment() {
    #expect(roles("git log a#b ${X:-1}", .shell) == ["${X:-1}:type"])
  }

  @Test func commandsArePlain() {
    #expect(roles("swift test --filter SyncTests", .shell) == [])
  }

  @Test func aHeredocIsAStringUntilItsWord() {
    let open = end("cat <<EOF", .shell)
    #expect(open != .start)
    #expect(roles("hello $X", .shell, from: open) == ["hello :string", "$X:type"])
    #expect(end("hello $X", .shell, from: open) == open)
    #expect(roles("EOF", .shell, from: open) == [])
    #expect(end("EOF", .shell, from: open) == .start)
    let quoted = end("cat <<'EOF'", .shell)
    #expect(roles("hello $X", .shell, from: quoted) == ["hello $X:string"])
  }

  @Test func pythonBasics() {
    #expect(
      roles("def f(x): return None  # c", .python) == [
        "def:keyword", "return:keyword", "None:number", "# c:comment",
      ])
    #expect(roles("class Box(Base):", .python) == ["class:keyword", "Box:type", "Base:type"])
  }

  @Test func pythonTripleQuotesCarry() {
    let open = end(#"s = """a"#, .python)
    #expect(open != .start)
    #expect(roles(#"b""""#, .python, from: open) == [#"b""":string"#])
    #expect(end(#"b""""#, .python, from: open) == .start)
    #expect(roles(#"print(f"{x}")"#, .python) == [#"f"{x}":string"#])
  }

  @Test func yamlKeysValuesAndComments() {
    #expect(roles("retries: 3  # c", .yaml) == ["retries:type", "3:number", "# c:comment"])
    #expect(roles(#"name: "b4app""#, .yaml) == ["name:type", #""b4app":string"#])
    #expect(roles("- on: true", .yaml) == ["on:type", "true:number"])
    #expect(roles("plain: some words", .yaml) == ["plain:type"])
    #expect(roles("---", .yaml) == [])
  }

  /// With Windows line endings each line keeps its `\r`; the heredoc's word still ends it.
  @Test func aHeredocClosesOnACRLFLine() {
    let open = end("cat <<EOF\r", .shell)
    #expect(open != .start)
    #expect(end("EOF\r", .shell, from: open) == .start)
  }

  /// `<<` followed by a number is a shift, not a heredoc.
  @Test func anArithmeticShiftIsNotAHeredoc() {
    #expect(end("echo $((1 << 4))", .shell) == .start)
    #expect(end("x=$((a <<2))", .shell) == .start)
  }
  /// `${` with no `}` on its line is not a variable: nothing after it takes a variable's colour.
  @Test func anUnclosedBraceVariableStaysPlain() {
    #expect(roles("echo ${HOME and more", .shell) == [])
    #expect(roles(#"echo "${X and more""#, .shell) == [#""${X and more":string"#])
  }

  /// An apostrophe inside a plain value opens no quote, so a comment after it is still one.
  @Test func anApostropheInAPlainValueHidesNoComment() {
    #expect(roles("note: it's here  # c", .yaml) == ["note:type", "# c:comment"])
    #expect(roles(#"say: "a # b"  # c"#, .yaml) == ["say:type", #""a # b":string"#, "# c:comment"])
  }

  /// A combining mark continues a shell variable's name.
  @Test func aCombiningMarkContinuesAVariable() {
    #expect(roles("echo $cafe\u{301}", .shell) == ["$cafe\u{301}:type"])
  }
}
