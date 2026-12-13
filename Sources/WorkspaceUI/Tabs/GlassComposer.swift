#if os(iOS)
  import SwiftUI

  /// The iPhone's composer (D-287): one glass cluster of a 44 pt ＋ and a capsule holding the draft and
  /// its round control. The ＋ opens a menu of what the picker row under the field held (the place,
  /// the permission, the runtime · model), so the row is gone on a compact width. The glass is the
  /// system's own; Reduce Transparency makes it opaque.
  ///
  /// The caller owns what the text means and supplies the menu's items and the trailing control, sized
  /// as `ComposerField`'s are. `onSwipe` is for paging between tabs from the capsule (not wired yet).
  struct GlassComposer<Trailing: View, Menu: View>: View {
    @Binding var text: String
    let placeholder: String
    var focused: FocusState<Bool>.Binding
    let onSlashKey: ((SlashKey) -> Bool)?
    let onReturn: () -> Void
    let onSwipe: (ThreadTabs.Side) -> Void
    /// Turns the draft and its control off while the menu stays live (the phone's Mac unreachable).
    let fieldDisabled: Bool
    let menu: Menu
    let trailing: Trailing
    @Namespace private var glass
    /// Grows the line and the ＋ with Dynamic Type, as `ComposerField` grows its line.
    @ScaledMetric(relativeTo: .callout) private var growth: CGFloat = 1
    /// One line of draft text, measured, so the first line sits centred in the 44 pt line.
    @State private var lineHeight: CGFloat = 20

    init(
      text: Binding<String>, placeholder: String, focused: FocusState<Bool>.Binding,
      onSlashKey: ((SlashKey) -> Bool)?, onReturn: @escaping () -> Void,
      onSwipe: @escaping (ThreadTabs.Side) -> Void, fieldDisabled: Bool = false,
      @ViewBuilder menu: () -> Menu, @ViewBuilder trailing: () -> Trailing
    ) {
      _text = text
      self.placeholder = placeholder
      self.focused = focused
      self.onSlashKey = onSlashKey
      self.onReturn = onReturn
      self.onSwipe = onSwipe
      self.fieldDisabled = fieldDisabled
      self.menu = menu()
      self.trailing = trailing()
    }

    private var scale: CGFloat { ComposerField<EmptyView>.scale(growth) }
    /// 44 pt at the default text size.
    private var lineSize: CGFloat { ComposerField<EmptyView>.line * scale }
    private var insetSize: CGFloat { ComposerField<EmptyView>.inset * scale }
    private var textTop: CGFloat { max((lineSize - lineHeight) / 2, insetSize) }

    var body: some View {
      GlassEffectContainer(spacing: LLA.Space.s) {
        HStack(alignment: .bottom, spacing: LLA.Space.s) {
          plus
          capsule
        }
      }
      .background(alignment: .topLeading) {
        Text("Ag").font(LLAFont.composer)
          .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { lineHeight = $0 }
          .hidden()
          .accessibilityHidden(true)
      }
    }

    private var plus: some View {
      SwiftUI.Menu {
        menu
      } label: {
        Label("Options", systemImage: "plus")
          .labelStyle(.iconOnly)
          .font(.system(size: 17 * scale, weight: .semibold))
          .foregroundStyle(LLA.Color.ink)
          .frame(width: lineSize, height: lineSize)
          .contentShape(Circle())
      }
      .menuIndicator(.hidden)
      .buttonStyle(.glass)
      .buttonBorderShape(.circle)
      .glassEffectID("plus", in: glass)
      .accessibilityIdentifier("composer-plus")
    }

    /// The draft on the leading side, the control at the trailing end, both at the line's bottom so
    /// the control stays by the last line as the draft grows.
    private var capsule: some View {
      HStack(alignment: .bottom, spacing: LLA.Space.s) {
        ComposerEditor(
          text: $text, placeholder: placeholder, focused: focused, onSlashKey: onSlashKey, onReturn: onReturn
        )
        .padding(.leading, ComposerField<EmptyView>.textLeading - insetSize)
        .padding(.vertical, textTop - insetSize)
        trailing
      }
      .padding(insetSize)
      .frame(minHeight: lineSize)
      .disabled(fieldDisabled)
      .glassEffect(.regular.interactive(), in: .rect(cornerRadius: lineSize / 2))
      .glassEffectID("capsule", in: glass)
    }
  }

  /// The phone's draft editor, for `ComposerField` and `GlassComposer`.
  struct ComposerEditor: View {
    @Binding var text: String
    let placeholder: String
    var focused: FocusState<Bool>.Binding
    /// See `ComposerField.onSlashKey`.
    let onSlashKey: ((SlashKey) -> Bool)?
    /// See `ComposerField.onReturn`.
    let onReturn: () -> Void

    /// A vertical text field: it grows a line at a time to three, then scrolls, with no inner inset,
    /// so its text sits exactly at the padding above. The on-screen Return adds a line. A hardware
    /// keyboard's Return submits the field instead, which SwiftUI follows by ending editing; the
    /// field picks the `/` completion while they show, or else asks the caller to send, and takes focus
    /// back, so Return with nothing to send leaves the caret where it was (D-220). A Return shortcut on
    /// the round control would take the key first, but only while the control is on, and before an
    /// input method could commit a candidate with it. (`onKeyPress` never sees a hardware Return
    /// before the submit; the arrows and Escape reach it.)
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
      .onKeyPress(keys: [.upArrow, .downArrow, .escape, .return]) { press in
        guard let onSlashKey, let key = SlashKey(press) else { return .ignored }
        return onSlashKey(key) ? .handled : .ignored
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityLabel(placeholder)
      .accessibilityIdentifier("composer")
    }
  }
#endif
