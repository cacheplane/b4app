import CoreText
import SwiftUI

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

/// Hanken Grotesk (400, 500, 600) and JetBrains Mono (variable), bundled under the SIL Open Font License
/// and registered with CoreText once per process. When a face is missing the system font stands in.
public enum LLAFonts {
  public static let sansRegular = "HankenGrotesk-Regular"
  public static let sansMedium = "HankenGrotesk-Medium"
  public static let sansSemiBold = "HankenGrotesk-SemiBold"
  public static let monoRegular = "JetBrainsMono-Regular"
  public static let monoSemiBold = "JetBrainsMono-SemiBold"

  private static var state: Bool?

  /// Registers the bundled fonts. Idempotent; returns true when every required face resolves.
  @discardableResult public static func register() -> Bool {
    if let state { return state }
    let ok = register(bundle: .module)
    state = ok
    return ok
  }

  /// Registers every `Fonts/*.ttf` in `bundle`; false when the bundle holds none or a face is unusable.
  static func register(bundle: Bundle) -> Bool {
    let urls = bundle.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? []
    for url in urls {
      var error: Unmanaged<CFError>?
      // A second registration of the same file reports "already registered"; that is success.
      _ = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
    }
    return !urls.isEmpty && [sansRegular, sansMedium, sansSemiBold, monoRegular].allSatisfy(isAvailable)
  }

  /// True when CoreText resolves `postScriptName` to itself rather than a fallback face.
  public static func isAvailable(_ postScriptName: String) -> Bool {
    let font = CTFontCreateWithName(postScriptName as CFString, 12, nil)
    return (CTFontCopyPostScriptName(font) as String) == postScriptName
  }
}

#if os(iOS)
  /// Navigation-bar titles in Hanken Grotesk SemiBold rather than SF Pro, so a pushed title, a
  /// sheet's title, and Settings' large title carry the same face as the rest of the app (D-036). Set
  /// on the appearance proxy, which leaves the bar's own background and glass alone, and set again
  /// whenever the text size changes: the proxy reaches the bars made from then on, and the bars
  /// already on screen are given the new faces directly (D-060).
  @MainActor enum LLANavigationBar {
    private static var observing = false

    /// Sets the faces for the current text size and follows its changes. Idempotent.
    static func apply() {
      guard LLAFonts.register() else { return }
      update()
      guard !observing else { return }
      observing = true
      NotificationCenter.default.addObserver(
        forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main
      ) { _ in
        MainActor.assumeIsolated { update() }
      }
    }

    private static func update() {
      guard let faces = faces(for: UIApplication.shared.preferredContentSizeCategory) else { return }
      let proxy = UINavigationBar.appearance()
      proxy.titleTextAttributes = faces.inline
      proxy.largeTitleTextAttributes = faces.large
      for bar in openBars() {
        bar.titleTextAttributes = faces.inline
        bar.largeTitleTextAttributes = faces.large
      }
    }

    /// The title attributes for a text size. The inline title stops growing at the largest
    /// non-accessibility size, as a bar's title does, since the bar's height is fixed; the large
    /// title, which has its own row, keeps growing.
    static func faces(
      for category: UIContentSizeCategory
    )
      -> (inline: [NSAttributedString.Key: Any], large: [NSAttributedString.Key: Any])?
    {
      guard let inline = UIFont(name: LLAFonts.sansSemiBold, size: 17),
        let large = UIFont(name: LLAFonts.sansSemiBold, size: 34)
      else { return nil }
      // Explicit traits: without them `scaledFont(for:)` measures against whatever trait collection
      // is current, which outside a view's layout is the default size.
      let inlineTraits = UITraitCollection(preferredContentSizeCategory: min(category, .extraExtraExtraLarge))
      let largeTraits = UITraitCollection(preferredContentSizeCategory: category)
      let ink = UIColor {
        UIColor(hex: $0.userInterfaceStyle == .dark ? LLA.Palette.ink.dark : LLA.Palette.ink.light)
      }
      return (
        [
          .font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: inline, compatibleWith: inlineTraits),
          .foregroundColor: ink,
        ],
        [
          .font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: large, compatibleWith: largeTraits),
          .foregroundColor: ink, .kern: -0.6,
        ]
      )
    }

    private static func openBars() -> [UINavigationBar] {
      UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap(\.windows)
        .flatMap(bars(in:))
    }

    private static func bars(in view: UIView) -> [UINavigationBar] {
      if let bar = view as? UINavigationBar { return [bar] }
      return view.subviews.flatMap(bars(in:))
    }
  }
#endif

/// The type scale. Sizes are points; Dynamic Type scales them on iOS through `relativeTo`.
public enum LLAFont {
  private static let heavy: Set<Font.Weight> = [.semibold, .bold, .heavy, .black]

  /// A line's height over its size, in the bundled faces (their ascent and descent).
  static let sansLine: CGFloat = 1.303
  static let monoLine: CGFloat = 1.32

  public static func sans(
    _ size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body
  )
    -> Font
  {
    guard let face = sansFace(weight: weight, boldText: boldText, registered: LLAFonts.register()) else {
      return .system(size: size, weight: weight)
    }
    return .custom(face, size: size, relativeTo: style)
  }

  /// The bundled face for a weight, or nil when registration failed and the system font stands in.
  /// Medium has its own face; the heavy weights, and every weight under Bold Text, take semibold.
  static func sansFace(weight: Font.Weight, boldText: Bool, registered: Bool) -> String? {
    guard registered else { return nil }
    if heavy.contains(weight) || boldText { return LLAFonts.sansSemiBold }
    return weight == .medium ? LLAFonts.sansMedium : LLAFonts.sansRegular
  }

  /// Bold Text is the app's to honour with a custom face (HIG, Typography): regular text takes the
  /// semibold face while it is on. Turning it on redraws the views, which read this again.
  static var boldText: Bool {
    #if os(iOS)
      UIAccessibility.isBoldTextEnabled
    #else
      false
    #endif
  }

  /// A size that Dynamic Type leaves alone, for text inside a shape that already scales (a monogram
  /// in an avatar or a runtime mark); scaling both would double the growth.
  public static func sans(fixed size: CGFloat, weight: Font.Weight = .regular) -> Font {
    guard let face = sansFace(weight: weight, boldText: false, registered: LLAFonts.register()) else {
      return .system(size: size, weight: weight)
    }
    return .custom(face, fixedSize: size)
  }

  public static func mono(
    _ size: CGFloat, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body
  )
    -> Font
  {
    guard let face = monoFace(weight: weight) else {
      return .system(size: size, weight: weight, design: .monospaced)
    }
    return .custom(face, size: size, relativeTo: style)
  }

  /// The bundled mono face for a weight, or nil when registration failed and the system font stands in.
  private static func monoFace(weight: Font.Weight) -> String? {
    guard LLAFonts.register() else { return nil }
    return (heavy.contains(weight) || boldText) && LLAFonts.isAvailable(LLAFonts.monoSemiBold)
      ? LLAFonts.monoSemiBold : LLAFonts.monoRegular
  }

  /// The width of one column, any printable ASCII character, in the face `mono(_:)` uses, drawn at `size`.
  static func monoAdvance(_ size: CGFloat) -> CGFloat {
    let font: CTFont
    if let face = monoFace(weight: .regular) {
      font = CTFontCreateWithName(face as CFString, size, nil)
    } else {
      #if os(iOS)
        font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular) as CTFont
      #else
        font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular) as CTFont
      #endif
    }
    var character = UniChar(UInt8(ascii: "0"))
    var glyph = CGGlyph()
    CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
    return CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
  }

  public static var display: Font { sans(scale.display, weight: .semibold, relativeTo: .title) }
  public static var title: Font { sans(scale.title, weight: .semibold, relativeTo: .title3) }
  public static var body: Font { sans(scale.body) }
  public static var bodyStrong: Font { sans(scale.body, weight: .semibold) }
  public static var small: Font { sans(scale.small, relativeTo: .subheadline) }
  public static var smallStrong: Font { sans(scale.small, weight: .semibold, relativeTo: .subheadline) }
  public static var caption: Font { sans(scale.caption, relativeTo: .caption) }
  public static var code: Font { mono(scale.code, relativeTo: .callout) }
  public static var codeSmall: Font { mono(scale.codeSmall, relativeTo: .footnote) }
  /// Sidebar, menu, and search rows: dense on the Mac, the size of a system list row on the phone.
  public static var row: Font { sans(scale.row, relativeTo: scale.rowStyle) }
  public static var rowMedium: Font { sans(scale.row, weight: .medium, relativeTo: scale.rowStyle) }
  public static var rowStrong: Font { sans(scale.row, weight: .semibold, relativeTo: scale.rowStyle) }
  /// A background task tile's clock, outcome, command and URL.
  public static var tileTime: Font { mono(24, weight: .semibold, relativeTo: .title2) }
  public static var tileOutcome: Font { sans(17, weight: .semibold, relativeTo: .headline) }
  public static var tileCommand: Font { mono(11, relativeTo: .caption2) }
  public static var tileURL: Font { mono(11, relativeTo: .caption2) }
  /// The task badge's running count.
  public static var badgeCount: Font { mono(11, weight: .semibold, relativeTo: .caption2) }
  /// A row's accessories (the background tasks' marker).
  static var rowAccessory: Font {
    let metrics = ThreadAccessoryMetrics.current
    return mono(metrics.text, relativeTo: metrics.style)
  }

  /// The composer's draft text: body on the Mac, a step under body on the phone (16 pt, `.callout`),
  /// so a draft reads lighter than the replies above it (D-061).
  public static var composer: Font { sans(scale.composer, relativeTo: scale.composerStyle) }
  #if os(macOS)
    /// The composer's face as an AppKit font, for the Mac's `NSTextView` editor (D-219); the Mac has
    /// no Dynamic Type, so it is the fixed composer size.
    static var composerNSFont: NSFont {
      let size = scale.composer
      if LLAFonts.register(), let font = NSFont(name: LLAFonts.sansRegular, size: size) { return font }
      return .systemFont(ofSize: size)
    }
  #endif
  /// Pill button titles.
  public static var button: Font { sans(scale.button, weight: .semibold, relativeTo: scale.buttonStyle) }

  /// The scale this platform draws with.
  public static var scale: LLATypeScale {
    #if os(iOS)
      .phone
    #else
      .mac
    #endif
  }
}

/// Point sizes for each role at the default text size. The Mac keeps D-036's desktop scale; the phone
/// starts each role at the size of the iOS text style it scales with (body 17, subheadline 15,
/// caption 12, title3 20, title 28; Apple's Typography specifications), so a custom face reads like
/// the system's and Dynamic Type moves it in step (D-060).
public struct LLATypeScale: Sendable, Equatable {
  public var display: CGFloat
  public var title: CGFloat
  public var body: CGFloat
  public var small: CGFloat
  public var caption: CGFloat
  public var code: CGFloat
  public var codeSmall: CGFloat
  public var button: CGFloat
  public var buttonStyle: Font.TextStyle
  public var row: CGFloat
  public var rowStyle: Font.TextStyle
  public var composer: CGFloat
  public var composerStyle: Font.TextStyle

  public static let mac = LLATypeScale(
    display: 26, title: 19, body: 15, small: 13, caption: 12, code: 13, codeSmall: 12, button: 13,
    buttonStyle: .subheadline, row: 13, rowStyle: .subheadline,
    composer: 15, composerStyle: .body)
  /// Mono runs a point or two under its sans neighbour: JetBrains Mono is wider and taller per point.
  public static let phone = LLATypeScale(
    display: 28, title: 20, body: 17, small: 15, caption: 12, code: 15, codeSmall: 13, button: 17,
    buttonStyle: .body, row: 17, rowStyle: .body,
    composer: 16, composerStyle: .callout)

  /// Every size, for checks against a floor.
  public var all: [CGFloat] {
    [display, title, body, small, caption, code, codeSmall, button, row, composer]
  }
}

extension View {
  /// Thread and sheet titles: 26/600 with the site's tight tracking.
  public func llaDisplay() -> some View {
    font(LLAFont.display).tracking(-0.5).foregroundStyle(LLA.Color.ink)
  }
  /// Section heads: 19/600.
  public func llaTitle() -> some View { font(LLAFont.title).tracking(-0.2).foregroundStyle(LLA.Color.ink) }
  public func llaBody() -> some View { font(LLAFont.body).foregroundStyle(LLA.Color.ink) }
  public func llaMuted() -> some View { font(LLAFont.body).foregroundStyle(LLA.Color.muted) }
  public func llaSmall() -> some View { font(LLAFont.small).foregroundStyle(LLA.Color.ink) }
  public func llaSmallMuted() -> some View { font(LLAFont.small).foregroundStyle(LLA.Color.muted) }
  public func llaCaption() -> some View { font(LLAFont.caption).foregroundStyle(LLA.Color.muted) }
  public func llaCode() -> some View { font(LLAFont.code).foregroundStyle(LLA.Color.ink) }
  public func llaCodeMuted() -> some View { font(LLAFont.codeSmall).foregroundStyle(LLA.Color.muted) }
}
