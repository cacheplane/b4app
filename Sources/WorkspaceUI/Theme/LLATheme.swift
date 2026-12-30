import SwiftUI

#if canImport(AppKit)
  import AppKit
#elseif canImport(UIKit)
  import UIKit
#endif

/// LiveLoveApp tokens (design: `docs/superpowers/specs/2026-10-31-lla-visual-system-design.md`).
/// Views compose these; no literal colours, radii, or font names live outside this folder.
public enum LLA {
  /// One moment's colours of the horizon's light, as sRGB hex: its line, and the line's bright spot.
  nonisolated struct SkyTones: Sendable, Equatable {
    var line: UInt32
    var light: UInt32

    var lineColor: SwiftUI.Color { Dynamic(light: line, dark: line).color }
    var lightColor: SwiftUI.Color { Dynamic(light: light, dark: light).color }

    /// For the light around the line, whose bright spot is nearer the line's own colour.
    var soft: SkyTones {
      SkyTones(line: line, light: mixed(with: SkyTones(line: light, light: light), by: 0.35).line)
    }

    /// For the light appearance, whose bright spot is a deeper one.
    var onWhite: SkyTones {
      SkyTones(line: line, light: mixed(with: SkyTones(line: 0, light: 0), by: 0.08).line)
    }

    func mixed(with other: SkyTones, by share: Double) -> SkyTones {
      func mix(_ from: UInt32, _ to: UInt32) -> UInt32 {
        [16, 8, 0].reduce(0) { mixed, shift in
          let (a, b) = (Double(from >> shift & 0xFF), Double(to >> shift & 0xFF))
          return mixed | UInt32((a + (b - a) * share).rounded()) << UInt32(shift)
        }
      }
      return SkyTones(line: mix(line, other.line), light: mix(light, other.light))
    }
  }

  /// A light/dark pair of sRGB hex values that resolves with the window's appearance.
  /// Nonisolated on purpose: AppKit and UIKit resolve a dynamic provider on whatever thread is
  /// drawing or snapshotting, and a main-actor closure trapped there (SIGTRAP in the iOS scene
  /// snapshot, found 2026-10-31 during the M8a click-through).
  public nonisolated struct Dynamic: Sendable, Equatable {
    public var light: UInt32
    public var dark: UInt32

    public init(light: UInt32, dark: UInt32) {
      self.light = light
      self.dark = dark
    }

    public var color: SwiftUI.Color {
      #if canImport(AppKit)
        return SwiftUI.Color(nsColor: nsColor)
      #else
        let light = self.light
        let dark = self.dark
        return SwiftUI.Color(
          uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
          })
      #endif
    }

    #if canImport(AppKit)
      /// The pair as an AppKit colour, for the AppKit views the app hosts (the Mac composer, D-219).
      public var nsColor: NSColor {
        let light = self.light
        let dark = self.dark
        return NSColor(name: nil) { appearance in
          let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
          return NSColor(hex: isDark ? dark : light)
        }
      }
    #endif
  }

  public nonisolated enum Palette {
    public static let bg = Dynamic(light: 0xFFFFFF, dark: 0x0D0D0D)
    public static let surface = Dynamic(light: 0xF7F7F8, dark: 0x161617)
    public static let surfaceRaised = Dynamic(light: 0xECECEE, dark: 0x202022)
    public static let ink = Dynamic(light: 0x0D0D0D, dark: 0xECECEC)
    public static let muted = Dynamic(light: 0x5D5D5D, dark: 0x9C9C9C)
    /// The thread row's status line: a step lighter than `muted`, 4.5:1 on `surface` and `bg`.
    public static let subtle = Dynamic(light: 0x6F6F73, dark: 0x86868A)
    public static let rule = Dynamic(light: 0xE8E8E8, dark: 0x262628)
    public static let accent = Dynamic(light: 0x002FA7, dark: 0x7F98E0)
    public static let accentHover = Dynamic(light: 0x00247F, dark: 0xA3B5EA)
    public static let danger = Dynamic(light: 0x962E1F, dark: 0xE07A6A)
    /// The working mark's arc: the same lime in both modes.
    public static let working = Dynamic(light: 0xB4CE37, dark: 0xB4CE37)
    /// The running accessory glyph's tint: the lime is 1.66:1 on the light surface, so light mode is darker.
    public static let workingGlyph = Dynamic(light: 0x5F7A10, dark: 0xB4CE37)
    /// The edge of a card that waits for the owner, and of one that failed: the line, and the brighter light on
    /// its top edge. Nothing else is drawn in them.
    public static let edgeAsksLine = Dynamic(light: 0x1746CF, dark: 0x3F66F6)
    public static let edgeAsksHighlight = Dynamic(light: 0x6F93FF, dark: 0xC4D4FF)
    public static let edgeFailedLine = Dynamic(light: 0xB8371D, dark: 0xE04C31)
    public static let edgeFailedHighlight = Dynamic(light: 0xFF9670, dark: 0xFFC9B0)
    /// A project's capsule on the new-thread page: over a material, or by itself where nothing shows through.
    static let capsule = Dynamic(light: 0xFFFFFF, dark: 0x222225)
    public static let codeBg = Dynamic(light: 0x0D0D0D, dark: 0x161617)
    public static let codeFg = Dynamic(light: 0xECECEC, dark: 0xECECEC)
    /// Code's colours (the Accent family): the card is dark in both modes, so each is one colour. Each
    /// clears 4.5:1 on both `codeBg` values.
    public static let codeKeyword = Dynamic(light: 0x7F98E0, dark: 0x7F98E0)
    public static let codeType = Dynamic(light: 0xA3B5EA, dark: 0xA3B5EA)
    public static let codeString = Dynamic(light: 0xD9C08A, dark: 0xD9C08A)
    public static let codeNumber = Dynamic(light: 0xE0A07A, dark: 0xE0A07A)
    public static let codeComment = Dynamic(light: 0x8E8E93, dark: 0x8E8E93)
    public static let selection = Dynamic(light: 0xD9E0F5, dark: 0x1F2A4D)
    /// Supplementary marks (the runtime logos on thread rows); below the graphics floor on purpose.
    public static let ghost = Dynamic(light: 0xB8B8BC, dark: 0x5A5A5E)
    /// The light behind an empty new thread through a day (D-413), kept off the cards' blue and red.
    static let skyNight = SkyTones(line: 0x5A55B8, light: 0xB9B4F2)
    static let skyDawn = SkyTones(line: 0x8A5BB0, light: 0xF0B6D6)
    static let skySunrise = SkyTones(line: 0xE88A4A, light: 0xFFE0B0)
    /// Between a sunrise or a sunset and what is before and after: straight there they pass the red of a failure.
    static let skyRose = SkyTones(line: 0xE9ACB8, light: 0xFFE2D6)
    static let skyGold = SkyTones(line: 0xD9B26A, light: 0xFFF1D2)
    static let skyDay = SkyTones(line: 0x8FB6CF, light: 0xF2F8FB)
    static let skySunset = SkyTones(line: 0xD9628F, light: 0xFFC48A)
    static let skyDusk = SkyTones(line: 0x7E54B8, light: 0xE6A9DA)
  }

  public enum Color {
    public static let bg = Palette.bg.color
    public static let surface = Palette.surface.color
    public static let surfaceRaised = Palette.surfaceRaised.color
    public static let ink = Palette.ink.color
    public static let muted = Palette.muted.color
    /// The thread row's status line.
    public static let subtle = Palette.subtle.color
    public static let rule = Palette.rule.color
    public static let accent = Palette.accent.color
    public static let accentHover = Palette.accentHover.color
    public static let danger = Palette.danger.color
    public static let working = Palette.working.color
    /// The running accessory glyph.
    public static let workingGlyph = Palette.workingGlyph.color
    static let capsule = Palette.capsule.color
    public static let codeBg = Palette.codeBg.color
    public static let codeFg = Palette.codeFg.color
    public static let codeKeyword = Palette.codeKeyword.color
    public static let codeType = Palette.codeType.color
    public static let codeString = Palette.codeString.color
    public static let codeNumber = Palette.codeNumber.color
    public static let codeComment = Palette.codeComment.color
    public static let selection = Palette.selection.color
    public static let ghost = Palette.ghost.color
  }

  public enum Radius {
    public static let input: CGFloat = 8
    public static let card: CGFloat = 16
    /// Floating menus (the profile menu).
    public static let menu: CGFloat = 12
    public static let pill: CGFloat = 999
    /// A background task's tile.
    public static let tile: CGFloat = 20
  }

  public nonisolated enum Space {
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 40
  }

  public nonisolated enum Metrics {
    #if os(macOS)
      public static let control: CGFloat = 30
      /// The least height of a tappable row. The Mac draws rows at their content height.
      public static let row: CGFloat = 0
      /// Side margin of a page, the transcript, and the composer.
      public static let margin: CGFloat = Space.xl
    #else
      /// Apple's minimum hit target on iPhone, 44 by 44 pt (HIG, Accessibility; D-060).
      public static let control: CGFloat = 44
      public static let row: CGFloat = 44
      /// The iPhone's system layout margin, 16 pt, so pages line up with lists and the navigation bar.
      public static let margin: CGFloat = Space.l
    #endif
    /// The Mac sidebar column's width until it is resized.
    public static let sidebarWidth = WindowColumns.leftDefault
    /// The box a thread's state mark is drawn in, at the default text size (`ThreadMark`).
    public static let mark: CGFloat = 12
    /// A background task tile's least side, the gap between tiles, and the padding inside one.
    public static let tileMin: CGFloat = 128
    public static let tileGap: CGFloat = 8
    public static let tilePadding: CGFloat = 12
    /// The task badge's danger dot, and the space between its ring and count.
    public static let badgeDot: CGFloat = 6
    public static let badgeGap: CGFloat = 4
    #if os(macOS)
      /// The tile's Stop circle.
      public static let tileStop: CGFloat = 24
    #else
      public static let tileStop: CGFloat = 30
    #endif
    /// The Mac's side columns: the margin everything in one sits on (`margin` is the middle's), the rule on
    /// a side's inner edge, and the drag area over that rule.
    public static let sideMargin: CGFloat = 12
    public static let panelRule: CGFloat = 1
    public static let panelHandle: CGFloat = 8
    /// A tiny mark's box: the phone's tab strip draws its marks in it.
    public static let markTiny: CGFloat = 8
    /// Reading column for transcripts and long copy.
    public static let column: CGFloat = 720
    /// The smallest window the macOS app allows; the thread detail must fit inside it at any
    /// content (`DetailMinimumSizeTests`).
    public static let minimumWindow = WindowColumns.minimumWindow
    /// The most height the pending-request area takes before it scrolls, so a long command or
    /// several requests never push the composer off the window or collapse the split view.
    public static let requestsMaxHeight: CGFloat = 240
    /// Expanded diagnostic text scrolls within this height instead of enlarging the app window.
    public static let diagnosticsMaxHeight: CGFloat = 120
  }

  /// WCAG 2 contrast ratio between two sRGB hex colours; the theme tests pin the palette with it.
  public nonisolated static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
    let la = luminance(a)
    let lb = luminance(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
  }

  nonisolated static func luminance(_ hex: UInt32) -> Double {
    func channel(_ value: UInt32) -> Double {
      let c = Double(value & 0xFF) / 255
      return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channel(hex >> 16) + 0.7152 * channel(hex >> 8) + 0.0722 * channel(hex)
  }
}

#if canImport(AppKit)
  extension NSColor {
    nonisolated convenience init(hex: UInt32) {
      self.init(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
  }
#else
  extension UIColor {
    nonisolated convenience init(hex: UInt32) {
      self.init(
        red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
  }
#endif
