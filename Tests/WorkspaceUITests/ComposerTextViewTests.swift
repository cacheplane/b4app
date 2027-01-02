import AppKit
import SwiftUI
import Testing

@testable import WorkspaceUI

/// D-219: what each Return does in the composer.
struct ComposerKeyTests {
  private func action(
    _ selector: String, shift: Bool = false, command: Bool = false, returnKey: Bool = true,
    composing: Bool = false
  ) -> ComposerKey {
    ComposerKey.action(
      for: selector, shift: shift, command: command, returnKey: returnKey, composing: composing)
  }

  @Test func returnSendsAndTheModifiedReturnsAddALine() {
    #expect(action("insertNewline:") == .send)
    #expect(action("insertNewline:", shift: true) == .newline)
    #expect(action("insertNewlineIgnoringFieldEditor:") == .newline)
    #expect(action("insertLineBreak:") == .newline)
    #expect(action("noop:", command: true) == .send)
    // Command with another key, or a key AppKit binds to nothing, stays the system's.
    #expect(action("noop:", command: true, returnKey: false) == .system)
    #expect(action("noop:") == .system)
    #expect(action("insertTab:") == .system)
    #expect(action("deleteBackward:") == .system)
  }

  @Test func everyKeyIsTheInputMethodsWhileItComposes() {
    for selector in ["insertNewline:", "insertNewlineIgnoringFieldEditor:", "insertLineBreak:", "noop:"] {
      #expect(action(selector, command: true, composing: true) == .system)
      #expect(action(selector, shift: true, composing: true) == .system)
    }
  }
}

/// The Mac's editor hosted in a window, as the composer draws it.
@Suite(.serialized) @MainActor struct ComposerTextViewTests {
  @Observable final class Draft {
    var text = ""
    var returns = 0
    /// The `/` completions are showing: they take the keys offered to them, which are kept here.
    var completions = false
    var slashKeys: [SlashKey] = []
  }

  struct Harness: View {
    @Bindable var draft: Draft
    @FocusState private var focused: Bool

    var body: some View {
      ComposerField(
        text: $draft.text, placeholder: "Message Codex", focused: $focused,
        onSlashKey: { key in
          guard draft.completions else { return false }
          draft.slashKeys.append(key)
          return true
        },
        onReturn: { draft.returns += 1 }
      ) {
        Circle().fill(LLA.Color.ink).frame(width: ComposerField<EmptyView>.control)
      }
      .frame(width: 560)
      .padding(20)
      .onAppear { focused = true }
    }
  }

  private func host(_ draft: Draft) -> SnapshotWindow<some View> {
    SnapshotWindow(
      rootView: Harness(draft: draft).background(LLA.Color.bg).frame(
        width: 600, height: 400, alignment: .topLeading),
      untitled: true, size: CGSize(width: 600, height: 400))
  }

  private func settle(_ window: SnapshotWindow<some View>) async {
    for _ in 0..<6 {
      window.host.layoutSubtreeIfNeeded()
      try? await Task.sleep(for: .milliseconds(30))
    }
  }

  private func editor(in view: NSView) -> ComposerNSTextView? {
    if let found = view as? ComposerNSTextView { return found }
    for child in view.subviews { if let found = editor(in: child) { return found } }
    return nil
  }

  /// With B4APP_SNAPSHOT_DIR, the window in both appearances, for looking over by eye.
  private func capture(_ window: SnapshotWindow<some View>, _ name: String) async throws {
    guard let directory = ProcessInfo.processInfo.environment["B4APP_SNAPSHOT_DIR"] else { return }
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      window.appearance = NSAppearance(named: appearance)
      try await window.capture(
        to: "\(directory)/\(name)-\(suffix).png", crop: CGSize(width: 600, height: 200))
    }
    window.appearance = nil
  }

  private var line: CGFloat { NSLayoutManager().defaultLineHeight(for: LLAFont.composerNSFont) }

  @Test func theFieldStopsAtThreeLinesAndScrollsWithTheCaretInView() async throws {
    let draft = Draft()
    let window = host(draft)
    defer { window.window.close() }
    await settle(window)
    let textView = try #require(editor(in: window.host))
    let scroll = try #require(textView.enclosingScrollView)
    #expect(abs(scroll.frame.height - line) < 1)
    let empty = window.host.fittingSize.height
    try await capture(window, "composerEmpty")

    // Twelve lines, typed as a person would: the field grows to three and no further.
    var threeLines: CGFloat = 0
    for index in 0..<12 {
      if index > 0 { textView.doCommand(by: #selector(NSTextView.insertNewlineIgnoringFieldEditor(_:))) }
      textView.insertText("line \(index + 1)", replacementRange: textView.selectedRange())
      if index == 0 {
        await settle(window)
        try await capture(window, "composerOneLine")
      }
      if index == 2 {
        await settle(window)
        #expect(abs(scroll.frame.height - line * 3) < 1)
        threeLines = window.host.fittingSize.height
      }
    }
    await settle(window)
    #expect(draft.text.split(separator: "\n").count == 12)
    #expect(abs(scroll.frame.height - line * 3) < 1)
    // The whole field is as tall as it was at three lines: the text never spills past its background.
    #expect(abs(window.host.fittingSize.height - threeLines) < 1)
    // The rest scrolls inside, and the last line, where the caret is, is in view.
    #expect(textView.frame.height > scroll.frame.height + line * 8)
    let visible = scroll.contentView.bounds
    #expect(visible.maxY >= textView.frame.height - 1)
    try await capture(window, "composerFull")

    // Blank lines too, the case that spilled out of the old field: Return-less newlines at the end.
    for _ in 0..<6 { textView.doCommand(by: #selector(NSTextView.insertNewlineIgnoringFieldEditor(_:))) }
    await settle(window)
    #expect(abs(scroll.frame.height - line * 3) < 1)
    #expect(scroll.contentView.bounds.maxY >= textView.frame.height - 1)

    // Clearing the draft, as a send does, brings it back to one line.
    draft.text = ""
    await settle(window)
    #expect(abs(scroll.frame.height - line) < 1)
    #expect(abs(window.host.fittingSize.height - empty) < 1)
  }

  @Test func returnGoesToTheCallerAndTheModifiedReturnsAddALine() async throws {
    let draft = Draft()
    let window = host(draft)
    defer { window.window.close() }
    await settle(window)
    let textView = try #require(editor(in: window.host))
    #expect(window.window.firstResponder === textView)

    textView.insertText("hello", replacementRange: textView.selectedRange())
    textView.doCommand(by: #selector(NSTextView.insertNewline(_:)))
    #expect(draft.returns == 1)
    #expect(draft.text == "hello")

    textView.doCommand(by: #selector(NSTextView.insertNewlineIgnoringFieldEditor(_:)))
    textView.doCommand(by: #selector(NSTextView.insertLineBreak(_:)))
    #expect(draft.returns == 1)
    // A plain line feed both times, never the U+2028 separator Control-Return would insert.
    #expect(draft.text == "hello\n\n")
  }

  /// While the `/` completions show, the arrows, Escape and Return are theirs: Return picks a row
  /// and never sends, and the arrows never move the caret. Without them every key is the editor's.
  @Test func theSlashCompletionsTakeTheirKeysBeforeTheEditorOrASend() async throws {
    let draft = Draft()
    let window = host(draft)
    defer { window.window.close() }
    await settle(window)
    let textView = try #require(editor(in: window.host))
    textView.insertText("/co", replacementRange: textView.selectedRange())

    draft.completions = true
    textView.doCommand(by: #selector(NSTextView.moveUp(_:)))
    textView.doCommand(by: #selector(NSTextView.moveDown(_:)))
    textView.doCommand(by: #selector(NSTextView.cancelOperation(_:)))
    textView.doCommand(by: #selector(NSTextView.insertNewline(_:)))
    #expect(draft.slashKeys == [.up, .down, .escape, .choose])
    #expect(draft.returns == 0)
    #expect(draft.text == "/co")
    #expect(textView.selectedRange().location == 3)
    // Option-Return is a new line whatever is showing.
    textView.doCommand(by: #selector(NSTextView.insertNewlineIgnoringFieldEditor(_:)))
    #expect(draft.text == "/co\n")
    #expect(draft.slashKeys.count == 4)

    draft.completions = false
    draft.slashKeys = []
    textView.doCommand(by: #selector(NSTextView.moveUp(_:)))
    textView.doCommand(by: #selector(NSTextView.insertNewline(_:)))
    #expect(draft.slashKeys.isEmpty)
    #expect(draft.returns == 1)
    #expect(textView.selectedRange().location == 0)
  }

  /// Real key events, as the window delivers them: the text system (and any input method) turns
  /// each into its command, and the delegate reads Shift from the event.
  @Test func realReturnKeysSendOrAddALine() async throws {
    let draft = Draft()
    let window = host(draft)
    defer { window.window.close() }
    await settle(window)
    let textView = try #require(editor(in: window.host))
    textView.insertText("hi", replacementRange: textView.selectedRange())

    func press(_ flags: NSEvent.ModifierFlags, keyCode: UInt16 = 36) throws {
      let event = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
          windowNumber: window.window.windowNumber, context: nil, characters: "\r",
          charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: keyCode))
      textView.keyDown(with: event)
    }

    try press([])
    #expect(draft.returns == 1 && draft.text == "hi")
    try press(.shift)
    try press(.option)
    try press(.control)
    #expect(draft.returns == 1 && draft.text == "hi\n\n\n")
    try press(.command)
    try press([], keyCode: 76)  // The keypad's Enter.
    #expect(draft.returns == 3 && draft.text == "hi\n\n\n")
  }

  @Test func theReturnThatCommitsAnInputMethodsCandidateNeverSends() async throws {
    let draft = Draft()
    let window = host(draft)
    defer { window.window.close() }
    await settle(window)
    let textView = try #require(editor(in: window.host))

    textView.setMarkedText(
      "にほんご", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(textView.hasMarkedText())
    let delegate = try #require(textView.delegate)
    let handled = delegate.textView?(textView, doCommandBy: #selector(NSTextView.insertNewline(_:)))
    #expect(handled == false)
    #expect(draft.returns == 0)
  }

  #if DEBUG
    /// A draft of `characters`: one paragraph, or a line break every 80 characters.
    private func long(_ characters: Int, lines: Bool) -> String {
      String(
        (0..<characters).map { at -> Character in
          if lines, at % 80 == 79 { return "\n" }
          return at % 6 == 5 ? " " : "a"
        })
    }

    /// Lays the window out until ten passes in a row have measured nothing, so that a measure that comes late is
    /// counted for what caused it. False when that has not come in 30 s.
    private func rest(
      _ window: SnapshotWindow<some View>, _ coordinator: ComposerTextView.Coordinator
    ) async -> Bool {
      var last = coordinator.measured
      var passes = 0
      let end = ContinuousClock.now + .seconds(30)
      while passes < 10, ContinuousClock.now < end {
        window.host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(20))
        let now = coordinator.measured
        passes = now == last ? passes + 1 : 0
        last = now
      }
      return passes >= 10
    }

    /// c2: how often one key lays the whole draft out. The spec allows once; the budget holds what a key costs today.
    @Test(arguments: [1_024, 16_384], [false, true])
    func aKeyMeasuresTheDraftWithinItsBudget(_ size: Int, _ lines: Bool) async throws {
      let draft = Draft()
      draft.text = long(size, lines: lines)
      let window = host(draft)
      defer { window.window.close() }
      await settle(window)
      let textView = try #require(editor(in: window.host))
      let coordinator = try #require(textView.delegate as? ComposerTextView.Coordinator)
      try #require(textView.string.count == size)
      var rested = await rest(window, coordinator)
      let atFirst = coordinator.measured.calls
      var keys: [Int] = []
      var characters: [Int] = []
      for _ in 1...4 {
        let before = coordinator.measured
        textView.insertText("b", replacementRange: textView.selectedRange())
        let still = await rest(window, coordinator)
        rested = rested && still
        keys.append(coordinator.measured.calls - before.calls)
        characters.append(coordinator.measured.characters - before.characters)
      }
      let doubt = rested ? "" : "not judged (the field did not rest), "
      printCounts("c2 key \(size) lines \(lines): \(doubt)\(keys) measures of \(characters) characters")
      #expect(rested, "the field did not rest")
      #expect(atFirst > 0)
      let whole = keys.enumerated().map { $0.element * (size + $0.offset + 1) }
      #expect(characters == whole, "a measure was not of the whole draft")
      #expect(draft.text.count == size + 4)
      // A changed draft has to be measured.
      #expect(keys.allSatisfy { $0 >= 1 }, "\(keys)")
      let most = keys.max() ?? Int.max
      let budget = lines ? TranscriptBudget.keyPressMeasuresOfLines : TranscriptBudget.keyPressMeasures
      #expect(most <= budget, "\(keys) measures a key at \(size), lines \(lines)")
    }
  #endif
}
