#if os(iOS)
  import SwiftUI

  /// The iPhone's composer (D-288): a glass capsule holding the draft and its round control, and in a
  /// thread a 44 pt glass ＋ beside it, whose menu holds the thread's place, permission and model. A new
  /// thread has no ＋: its choices are the capsule's `footer`, a line under the draft beside the control
  /// (`ComposerChoicesRow`), and the capsule takes the whole width. The glass is the system's own; Reduce Transparency makes it opaque.
  ///
  /// The caller owns what the text means and supplies the menu's items and the trailing control, sized
  /// as `ComposerField`'s are. A sideways swipe on the capsule while the draft is not being written
  /// calls `onSwipe` with the side of the tab to go to (`ThreadTabs.Side.swiped`), as Safari's bar
  /// does; while it is being written a drag there moves the caret or the selection instead.
  struct GlassComposer<Trailing: View, Menu: View, Footer: View>: View {
    @Binding var text: String
    let placeholder: String
    var focused: FocusState<Bool>.Binding
    let onSlashKey: ((SlashKey) -> Bool)?
    let onReturn: () -> Void
    let onSwipe: (ThreadTabs.Side) -> Void
    /// Turns the draft and its control off while the menu stays live (the phone's Mac unreachable).
    let fieldDisabled: Bool
    /// Something over the field may need its room: a long draft then shows only the lines its share of a small
    /// room holds, and scrolls.
    let sharesRoom: Bool
    /// See `ComposerEditor.hideKeyboard`.
    let hideKeyboard: (() -> Void)?
    /// The ＋'s items; nil draws no ＋.
    let menu: Menu?
    /// Under the draft; nil has none. The capsule grows by it, and shrinks back, as `footerShown` changes.
    let footer: Footer?
    let footerShown: Bool
    let trailing: Trailing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glass
    /// Grows the line and the ＋ with Dynamic Type, as `ComposerField` grows its line.
    @ScaledMetric(relativeTo: .callout) private var growth: CGFloat = 1
    /// One line of draft text, measured, so the first line sits centred in the 44 pt line.
    @State private var lineHeight: CGFloat = 20

    init(
      text: Binding<String>, placeholder: String, focused: FocusState<Bool>.Binding,
      onSlashKey: ((SlashKey) -> Bool)?, onReturn: @escaping () -> Void,
      onSwipe: @escaping (ThreadTabs.Side) -> Void, fieldDisabled: Bool = false, sharesRoom: Bool = false,
      @ViewBuilder menu: () -> Menu, @ViewBuilder trailing: () -> Trailing
    ) where Footer == EmptyView {
      self.init(
        text: text, placeholder: placeholder, focused: focused, onSlashKey: onSlashKey, onReturn: onReturn,
        onSwipe: onSwipe, fieldDisabled: fieldDisabled, sharesRoom: sharesRoom, hideKeyboard: nil,
        menu: menu(), footer: nil, footerShown: false, trailing: trailing())
    }

    private init(
      text: Binding<String>, placeholder: String, focused: FocusState<Bool>.Binding,
      onSlashKey: ((SlashKey) -> Bool)?, onReturn: @escaping () -> Void,
      onSwipe: @escaping (ThreadTabs.Side) -> Void, fieldDisabled: Bool, sharesRoom: Bool,
      hideKeyboard: (() -> Void)?, menu: Menu?, footer: Footer?, footerShown: Bool, trailing: Trailing
    ) {
      _text = text
      self.placeholder = placeholder
      self.focused = focused
      self.onSlashKey = onSlashKey
      self.onReturn = onReturn
      self.onSwipe = onSwipe
      self.fieldDisabled = fieldDisabled
      self.sharesRoom = sharesRoom
      self.hideKeyboard = hideKeyboard
      self.menu = menu
      self.footer = footer
      self.footerShown = footerShown
      self.trailing = trailing
    }

    private var scale: CGFloat { ComposerField<EmptyView>.scale(growth) }
    /// 44 pt at the default text size.
    private var lineSize: CGFloat { ComposerField<EmptyView>.line * scale }
    private var insetSize: CGFloat { ComposerField<EmptyView>.inset * scale }
    private var textTop: CGFloat { max((lineSize - lineHeight) / 2, insetSize) }

    var body: some View {
      GlassEffectContainer(spacing: LLA.Space.s) {
        if let menu {
          ComposerLine(control: .leading, spacing: LLA.Space.s, sharesRoom: sharesRoom) {
            plus(menu)
            capsule
          }
        } else {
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

    private func plus(_ menu: Menu) -> some View {
      SwiftUI.Menu {
        menu
      } label: {
        GlyphImage(.add, role: .controlOnFill(17 * scale)).accessibilityLabel("Options")
          .foregroundStyle(LLA.Color.ink)
          .frame(width: lineSize, height: lineSize)
          .contentShape(Circle())
      }
      .menuIndicator(.hidden)
      // Glass on the 44 pt circle itself: `.buttonStyle(.glass)` padded it to 58 pt, taller than the
      // capsule beside it.
      .buttonStyle(.plain)
      .glassEffect(.regular.interactive(), in: .circle)
      .glassEffectID("plus", in: glass)
      .accessibilityIdentifier("composer-plus")
    }

    private var editor: some View {
      ComposerEditor(
        text: $text, placeholder: placeholder, focused: focused, onSlashKey: onSlashKey, onReturn: onReturn,
        hideKeyboard: hideKeyboard
      )
      .padding(.leading, ComposerField<EmptyView>.textLeading - insetSize)
      .padding(.vertical, textTop - insetSize)
    }

    /// The draft on the leading side, the control at the trailing end, both at the line's bottom so
    /// the control stays by the last line as the draft grows.
    private var capsule: some View {
      ComposerLine(
        control: .trailing, spacing: LLA.Space.s, sharesRoom: sharesRoom, least: lineSize - 2 * insetSize
      ) {
        if let footer {
          FootedLines(share: footerShown ? 1 : 0, least: lineSize - 2 * insetSize) {
            editor
            footer.padding(
              .leading,
              max(ComposerField<EmptyView>.textLeading - insetSize - ChoiceLabel.horizontalInset(.phone), 0))
          }
          .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: footerShown)
        } else {
          editor
        }
        trailing
      }
      .padding(insetSize)
      .disabled(fieldDisabled)
      .glassEffect(.regular.interactive(), in: .rect(cornerRadius: lineSize / 2))
      .glassEffectID("capsule", in: glass)
      .simultaneousGesture(
        DragGesture(minimumDistance: 24).onEnded { value in
          if let side = ThreadTabs.Side.swiped(value.translation) { onSwipe(side) }
        },
        isEnabled: !focused.wrappedValue
      )
    }
  }

  extension GlassComposer where Menu == EmptyView {
    /// With no ＋: the capsule is the whole width, and holds the choices.
    init(
      text: Binding<String>, placeholder: String, focused: FocusState<Bool>.Binding,
      onSlashKey: ((SlashKey) -> Bool)?, onReturn: @escaping () -> Void,
      onSwipe: @escaping (ThreadTabs.Side) -> Void, sharesRoom: Bool = false,
      hideKeyboard: (() -> Void)? = nil, footerShown: Bool, @ViewBuilder footer: () -> Footer,
      @ViewBuilder trailing: () -> Trailing
    ) {
      self.init(
        text: text, placeholder: placeholder, focused: focused, onSlashKey: onSlashKey, onReturn: onReturn,
        onSwipe: onSwipe, fieldDisabled: false, sharesRoom: sharesRoom, hideKeyboard: hideKeyboard, menu: nil,
        footer: footer(), footerShown: footerShown, trailing: trailing())
    }
  }

  /// Both rows have one fixed control group and one flexible child. Give
  /// the multiline editor its actual width instead of repeatedly measuring
  /// its text at the minimum and maximum widths of two nested stacks. The
  /// height it is offered reaches the editor only while it shares its room.
  private struct ComposerLine: Layout {
    let control: HorizontalEdge
    let spacing: CGFloat
    let sharesRoom: Bool
    /// Not a `frame(minHeight:)` around it: offered less than it needs, that is shorter than what it holds.
    var least: CGFloat = 0
    private var flexible: Int { control == .leading ? 1 : 0 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      let fixed = subviews[1 - flexible].sizeThatFits(.unspecified)
      let reserved = fixed.width + spacing
      let width = proposal.width.flatMap { $0.isFinite ? max(0, $0 - reserved) : nil }
      let content = subviews[flexible].sizeThatFits(
        ProposedViewSize(width: width, height: sharesRoom ? proposal.height : nil))
      return CGSize(
        width: reserved + (width ?? content.width), height: max(fixed.height, content.height, least))
    }

    func placeSubviews(
      in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
      let control = subviews[1 - flexible]
      let width = max(0, bounds.width - spacing - control.sizeThatFits(.unspecified).width)
      let left = CGPoint(x: bounds.minX, y: bounds.maxY)
      let right = CGPoint(x: bounds.maxX, y: bounds.maxY)
      control.place(
        at: flexible == 0 ? right : left, anchor: flexible == 0 ? .bottomTrailing : .bottomLeading,
        proposal: .unspecified)
      subviews[flexible].place(
        at: flexible == 0 ? left : right, anchor: flexible == 0 ? .bottomLeading : .bottomTrailing,
        proposal: ProposedViewSize(width: width, height: sharesRoom ? bounds.height : nil))
    }
  }

  /// The draft over a line that comes and goes: `share` is how much of the line's height the two have. The line
  /// keeps its place under the draft and draws itself in and out. Room that runs short is the draft's to give, down to
  /// `least`, one line of it.
  private struct FootedLines: Layout {
    var share: CGFloat
    let least: CGFloat
    var animatableData: CGFloat {
      get { share }
      set { share = newValue }
    }

    private func foot(_ subviews: Subviews, _ width: CGFloat?) -> CGFloat {
      guard subviews.count > 1 else { return 0 }
      return subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil)).height * share
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      let foot = foot(subviews, proposal.width)
      let draft = subviews[0].sizeThatFits(
        ProposedViewSize(width: proposal.width, height: proposal.height.map { max($0 - foot, least) }))
      return CGSize(width: proposal.width ?? draft.width, height: max(draft.height, least) + foot)
    }

    func placeSubviews(
      in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
      let draft = max(bounds.height - foot(subviews, bounds.width), least)
      subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: draft))
      guard subviews.count > 1 else { return }
      subviews[1].place(
        at: CGPoint(x: bounds.minX, y: bounds.minY + draft),
        proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
  }

  /// During a tab handoff the draft still belongs to the departing thread.
  /// Keep the glass in place without an editor, menu, actions or draft binding.
  struct LoadingComposer: View {
    let placeholder: String
    @ScaledMetric(relativeTo: .callout) private var growth: CGFloat = 1

    var body: some View {
      let scale = ComposerField<EmptyView>.scale(growth)
      let line = ComposerView.line * scale
      GlassEffectContainer(spacing: LLA.Space.s) {
        HStack(spacing: LLA.Space.s) {
          GlyphImage(.add, role: .controlOnFill(17 * scale))
            .foregroundStyle(LLA.Color.ink)
            .frame(width: line, height: line)
            .glassEffect(.regular, in: .circle)
          HStack(spacing: LLA.Space.s) {
            Text(placeholder).font(LLAFont.composer).foregroundStyle(LLA.Color.muted).lineLimit(1)
            Spacer(minLength: 0)
            ComposerCircleStyle.face(
              Image(systemName: Glyph.send.symbol), diameter: ComposerView.control * scale,
              glyph: 15 * scale, enabled: false)
          }
          .padding(.leading, ComposerView.textLeading)
          .padding(.trailing, ComposerField<EmptyView>.inset * scale)
          .frame(height: line)
          .glassEffect(.regular, in: .capsule)
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }
#endif
