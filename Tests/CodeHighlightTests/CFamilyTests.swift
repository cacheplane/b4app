import CodeHighlight
import Testing

struct CFamilyTests {
  @Test func swiftKeywordsTypesStringsAndComments() {
    #expect(
      roles(#"let package = Package(name: "b4app") // hi"#, .swift) == [
        "let:keyword", "Package:type", #""b4app":string"#, "// hi:comment",
      ])
  }

  @Test func swiftNumbersAndLiterals() {
    #expect(
      roles("let n = 0x1F + 3.5e2 + 1_000, ok = true, none = nil", .swift) == [
        "let:keyword", "0x1F:number", "3.5e2:number", "1_000:number", "true:number", "nil:number",
      ])
  }

  @Test func swiftInterpolationStaysInTheString() {
    #expect(roles(#"print("a \(x + 1) b")"#, .swift) == [#""a \(x + 1) b":string"#])
  }

  @Test func swiftRawString() {
    #expect(roles(##"let r = #"say "hi""#"##, .swift) == ["let:keyword", ##"#"say "hi""#:string"##])
  }

  @Test func aBlockCommentCarriesAcrossLines() {
    #expect(roles("x /* a", .swift) == ["/* a:comment"])
    let open = end("x /* a", .swift)
    #expect(open != .start)
    #expect(roles("b */ let y", .swift, from: open) == ["b */:comment", "let:keyword"])
    #expect(end("b */ let y", .swift, from: open) == .start)
  }

  @Test func aMultiLineStringCarriesAcrossLines() {
    let open = end(#"let s = """"#, .swift)
    #expect(roles(#"let s = """"#, .swift) == ["let:keyword", #"""":string"#])
    #expect(open != .start)
    #expect(roles("  body", .swift, from: open) == ["  body:string"])
    let still = end("  body", .swift, from: open)
    #expect(roles(#"  """"#, .swift, from: still) == [#"  """:string"#])
    #expect(end(#"  """"#, .swift, from: still) == .start)
  }

  /// A string that does not close colours to the end of its own line only.
  @Test func anUnclosedStringEndsWithItsLine() {
    #expect(roles(#"let s = "abc"#, .swift) == ["let:keyword", #""abc:string"#])
    #expect(end(#"let s = "abc"#, .swift) == .start)
    #expect(roles("let t = 1", .swift) == ["let:keyword", "1:number"])
    #expect(end(#"const s = "abc"#, .typescript) == .start)
    #expect(end(#"s = "abc"#, .python) == .start)
    #expect(end(#"let s = "abc"#, .rust) != .start, "Rust strings span lines")
  }

  @Test func typescriptTypesAndTemplates() {
    #expect(roles("const limit: number = 20;", .typescript) == ["const:keyword", "number:type", "20:number"])
    #expect(
      roles("export function cut(text: string) { return `a ${text}`; }", .typescript) == [
        "export:keyword", "function:keyword", "string:type", "return:keyword", "`a ${text}`:string",
      ])
    let open = end("const s = `a", .typescript)
    #expect(open != .start)
    #expect(roles("b` + 1", .typescript, from: open) == ["b`:string", "1:number"])
  }

  @Test func rustLifetimesAreNotStrings() {
    #expect(
      roles("fn f<'a>(s: &'a str) -> Option<char> { 'x' }", .rust) == [
        "fn:keyword", "Option:type", "'x':string",
      ])
    #expect(roles(##"let r = r#"a "q" b"#;"##, .rust) == ["let:keyword", ##"r#"a "q" b"#:string"##])
  }

  @Test func jsonKeysAreTypes() {
    #expect(
      roles(#"{"retries": 3, "verbose": false, "hub": "x", "n": null}"#, .json) == [
        #""retries":type"#, "3:number", #""verbose":type"#, "false:number", #""hub":type"#, #""x":string"#,
        #""n":type"#, "null:number",
      ])
  }

  @Test func jsoncComments() {
    #expect(roles(#""a": 1 // why"#, .json) == [#""a":type"#, "1:number", "// why:comment"])
  }
  /// A combining mark continues an identifier: `if` with a mark on it is no keyword, and a word is never
  /// cut before its mark.
  @Test func aCombiningMarkContinuesAnIdentifier() {
    #expect(roles("if\u{301} x", .swift) == [])
    #expect(roles("let Cafe\u{301} = 1", .swift) == ["let:keyword", "Cafe\u{301}:type", "1:number"])
  }
}
