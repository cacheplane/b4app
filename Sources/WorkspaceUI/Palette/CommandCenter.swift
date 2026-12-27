#if os(macOS)
  import AppKit
  import SwiftUI

  /// Where the search is on screen, for the palette that opens over it. The shell owns one and hands it to
  /// both.
  @MainActor final class CommandCenterAnchor {
    /// The view behind the button, while it is in a window.
    weak var view: NSView?

    /// The button's frame, while it is showing.
    var frameOnScreen: CGRect? {
      guard let view, let window = view.window else { return nil }
      return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
  }

  /// Behind the search, as large as it: tells `anchor` where it is.
  struct CommandCenterAnchorReader: NSViewRepresentable {
    let anchor: CommandCenterAnchor

    func makeNSView(context: Context) -> NSView { Reader() }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }

    private final class Reader: NSView {
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
  }

  /// The palette at rest, in the middle column's top row (`TopRow.searchWidth`): the palette's own top row,
  /// drawn flat. The same height, corners, edge, glyph, and prompt as the open palette's field row, so that
  /// opening the palette over it changes nothing but the shadow and the list beneath; in a middle too narrow
  /// for the prompt this is narrower than the palette and has a shorter one. It is a button,
  /// not a field: a click (or ⌘K) opens the palette, whose field is drawn where this was. Where the
  /// open palette says "esc", this names the key that opens it.
  struct CommandCenterButton: View {
    @Bindable var model: WorkspaceModel

    static let height = MacPalette.fieldHeight

    var body: some View {
      Button {
        model.presentPalette(.find)
      } label: {
        // The open palette's field row (`MacPalette.input`), piece for piece, but for the prompt, which
        // is a shorter one where the whole does not fit.
        HStack(spacing: LLA.Space.s) {
          GlyphImage(.search, role: .inline).font(LLAFont.body).foregroundStyle(LLA.Color.muted)
          ViewThatFits(in: .horizontal) {
            Text(PaletteModel.findPrompt)
            Text(PaletteModel.shortFindPrompt)
          }
          .font(LLAFont.body)
          .foregroundStyle(Color(nsColor: .placeholderTextColor))
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          KeyCaps(label: CommandCatalog.definition(.find).shortcutLabel ?? "")
            // The prompt is cut before the key is.
            .fixedSize()
        }
        .padding(.horizontal, LLA.Space.l)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .background(LLA.Color.bg, in: MacPalette.shape)
        .overlay(
          MacPalette.shape.strokeBorder(LLA.Color.rule)
        )
        .contentShape(MacPalette.shape)
      }
      // AppKit's own button: a plain one is the hosting view's to answer for, which lets a press where the
      // title bar would be move the window.
      .buttonStyle(.borderless)
      .help("Search threads, or type > for commands")
      .accessibilityLabel("Search or run a command")
      .accessibilityIdentifier("command-center")
    }
  }
#endif
