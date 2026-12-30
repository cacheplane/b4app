#if os(iOS)
  import SwiftUI

  /// The phone's draft editor, for `ComposerField` and `GlassComposer`.
  struct ComposerEditor: View {
    @Binding var text: String
    let placeholder: String
    var focused: FocusState<Bool>.Binding
    /// See `ComposerField.onSlashKey`.
    let onSlashKey: ((SlashKey) -> Bool)?
    /// See `ComposerField.onReturn`.
    let onReturn: () -> Void
    /// What VoiceOver's "Hide keyboard" does, offered while the draft has the cursor; nil offers none.
    var hideKeyboard: (() -> Void)?
    @Environment(\.showComposerOptions) private var showOptions

    /// A vertical text field: it grows a line at a time to three, then scrolls, with no inner inset,
    /// so its text sits exactly at the padding above. The on-screen Return adds a line. A hardware
    /// keyboard's Return submits the field instead, which SwiftUI follows by ending editing; the
    /// field picks the `/` completion while they show, or else asks the caller to send, and takes focus
    /// back, so Return with nothing to send leaves the caret where it was (D-220). A Return shortcut on
    /// the round control would take the key first, but only while the control is on, and before an
    /// input method could commit a candidate with it. `onKeyPress` takes the arrows and Escape and never
    /// Return: it sees a hardware Return before the submit, which comes all the same when the key is
    /// handled, so one press would pick twice.
    var body: some View {
      TextField(
        "", text: $text,
        prompt: Text(placeholder).foregroundStyle(LLA.Color.muted), axis: .vertical
      )
      .textFieldStyle(.plain)
      .font(LLAFont.composer)
      .foregroundStyle(LLA.Color.ink)
      .lineLimit(1...3)
      .onSubmit {
        if onSlashKey?(.choose) != true { onReturn() }
        focused.wrappedValue = true
      }
      .focused(focused)
      .onKeyPress(keys: [.upArrow, .downArrow, .escape]) { press in
        guard let onSlashKey, let key = SlashKey(press) else { return .ignored }
        return onSlashKey(key) ? .handled : .ignored
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityLabel(placeholder)
      .accessibilityActions {
        if focused.wrappedValue, let hideKeyboard { Button("Hide keyboard", action: hideKeyboard) }
        if let showOptions { Button("Show options", action: showOptions) }
      }
      .accessibilityIdentifier("composer")
    }
  }
#endif
