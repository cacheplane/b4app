#if os(macOS)
  import AppKit
  import SwiftUI

  @testable import WorkspaceUI

  /// Test helper. Renders a view with `ImageRenderer` at 4x in a colour scheme and reads its pixels.
  @MainActor enum SidebarPixels {
    /// A colour as 8-bit sRGB components.
    struct RGB: Equatable, CustomStringConvertible {
      var red: Int
      var green: Int
      var blue: Int

      init(red: Int, green: Int, blue: Int) {
        self.red = red
        self.green = green
        self.blue = blue
      }

      /// The palette pair's value in `scheme`.
      init(_ pair: LLA.Dynamic, _ scheme: ColorScheme) {
        let hex = scheme == .dark ? pair.dark : pair.light
        self.init(red: Int(hex >> 16 & 0xFF), green: Int(hex >> 8 & 0xFF), blue: Int(hex & 0xFF))
      }

      var description: String { String(format: "#%02X%02X%02X", red, green, blue) }

      /// The largest difference in any one component.
      func distance(to other: RGB) -> Int {
        max(abs(red - other.red), abs(green - other.green), abs(blue - other.blue))
      }
    }

    static let scale: CGFloat = 4

    private static func bitmap<V: View>(_ view: V, scheme: ColorScheme) -> NSBitmapImageRep? {
      let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
      renderer.scale = scale
      guard let image = renderer.cgImage else { return nil }
      return NSBitmapImageRep(cgImage: image)
    }

    /// One rendered view that several assertions can sample without rendering it again.
    /// A capture belongs to the caller and is never reused across calls or view changes.
    @MainActor struct Capture {
      private let rep: NSBitmapImageRep?

      init<V: View>(of view: V, scheme: ColorScheme) {
        rep = bitmap(view, scheme: scheme)
      }

      func rgb(at point: CGPoint) -> RGB? {
        guard let colour = rep?.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)),
          colour.alphaComponent > 0.99
        else { return nil }
        return SidebarPixels.rgb(colour)
      }

      func colours(in rect: CGRect) -> [RGB] {
        guard let rep else { return [] }
        var colours: [RGB] = []
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
          for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
            if let colour = rep.colorAt(x: x, y: y) { colours.append(SidebarPixels.rgb(colour)) }
          }
        }
        return colours
      }

      func maxAlpha(in rect: CGRect) -> CGFloat {
        guard let rep else { return 0 }
        var most: CGFloat = 0
        for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
          for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            most = max(most, rep.colorAt(x: x, y: y)?.alphaComponent ?? 0)
          }
        }
        return most
      }

    }

    private static func rgb(_ colour: NSColor) -> RGB {
      RGB(
        red: Int((colour.redComponent * 255).rounded()), green: Int((colour.greenComponent * 255).rounded()),
        blue: Int((colour.blueComponent * 255).rounded()))
    }

    /// The opaque colour at `point`, in the view's own points from its top-left; nil where nothing
    /// opaque is drawn. The renderer draws in sRGB; `colorAt` tags the components as calibrated RGB
    /// without converting them, so they are read as they are.
    static func rgb<V: View>(of view: V, at point: CGPoint, scheme: ColorScheme) -> RGB? {
      Capture(of: view, scheme: scheme).rgb(at: point)
    }

    /// Every opaque pixel's colour.
    static func opaqueColours<V: View>(of view: V, scheme: ColorScheme) -> [RGB] {
      guard let rep = bitmap(view, scheme: scheme) else { return [] }
      var colours: [RGB] = []
      for x in 0..<rep.pixelsWide {
        for y in 0..<rep.pixelsHigh {
          guard let colour = rep.colorAt(x: x, y: y), colour.alphaComponent > 0.99 else { continue }
          colours.append(rgb(colour))
        }
      }
      return colours
    }

    /// Writes what the renderer draws, for a picture with blurs in it.
    static func write<V: View>(_ view: V, scheme: ColorScheme, to path: String) throws {
      try bitmap(view, scheme: scheme)?.representation(using: .png, properties: [:])?
        .write(to: URL(fileURLWithPath: path))
    }

    /// Every pixel's colour inside `rect`, in the view's own points, over a white page.
    static func colours<V: View>(of view: V, in rect: CGRect, scheme: ColorScheme) -> [RGB] {
      Capture(of: view.background(.white), scheme: scheme).colours(in: rect)
    }

    /// The most opaque pixel's alpha (0 to 1) inside `rect`, in the view's own points.
    static func maxAlpha<V: View>(of view: V, in rect: CGRect, scheme: ColorScheme = .light) -> CGFloat {
      Capture(of: view, scheme: scheme).maxAlpha(in: rect)
    }

    /// The columns inside `rect` that something is drawn in: the leading edge of the first and the
    /// trailing edge of the last whose colour differs from `rect`'s top-left pixel, in the view's own
    /// points to a quarter of one. Nil when nothing is drawn there.
    static func inkColumns<V: View>(
      of view: V, in rect: CGRect, scheme: ColorScheme = .light
    )
      -> ClosedRange<CGFloat>?
    {
      bitmap(view, scheme: scheme).flatMap { inkColumns(of: $0, in: rect, scale: scale) }
    }

    /// Whether an edge read from what is drawn is where the layout puts it, on a display with `display`
    /// pixels to a point: within one of its pixels, since a glyph is drawn on whole ones.
    static func isNear(_ value: CGFloat?, _ expected: CGFloat, display: CGFloat = 2) -> Bool {
      value.map { abs($0 - expected) <= 1 / display } ?? false
    }

    /// What a hosted view draws, for one the renderer cannot draw (a scroll view, AppKit's own buttons).
    private static func bitmap(of host: NSView) -> NSBitmapImageRep? {
      let size = host.bounds.size
      guard
        let rep = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
      else { return nil }
      rep.size = size
      host.cacheDisplay(in: host.bounds, to: rep)
      return rep
    }

    /// `inkColumns` of what a hosted view draws.
    static func inkColumns(of host: NSView, in rect: CGRect) -> ClosedRange<CGFloat>? {
      bitmap(of: host).flatMap { inkColumns(of: $0, in: rect, scale: scale) }
    }

    /// The colours a hosted view draws at `points`, in its own points from its top-left.
    static func rgb(of host: NSView, at points: [CGPoint]) -> [RGB?] {
      let rep = bitmap(of: host)
      return points.map { point in
        rep?.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)).map(rgb)
      }
    }

    /// The colours down one column of a hosted view, a pixel apart from its top. It draws no more than that column, so
    /// that a movement can be looked at often.
    static func column(of host: NSView, x: CGFloat) -> [RGB?] {
      let size = CGSize(width: 4, height: host.bounds.height)
      guard
        let rep = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
      else { return [] }
      rep.size = size
      host.cacheDisplay(in: CGRect(x: x - 2, y: 0, width: size.width, height: size.height), to: rep)
      return (0..<rep.pixelsHigh).map { rep.colorAt(x: Int(2 * scale), y: $0).map(rgb) }
    }

    /// The darkest colour a hosted view draws inside `rect`.
    static func darkest(of host: NSView, in rect: CGRect) -> RGB? {
      guard let rep = bitmap(of: host) else { return nil }
      var colours: [RGB] = []
      for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
          if let colour = rep.colorAt(x: x, y: y) { colours.append(rgb(colour)) }
        }
      }
      return colours.min { $0.red + $0.green + $0.blue < $1.red + $1.green + $1.blue }
    }

    /// How much of `rect` a hosted view draws ink on, in square points: what differs from `rect`'s top-left
    /// pixel, as in `inkColumns`.
    static func inkArea(of host: NSView, in rect: CGRect) -> CGFloat? {
      guard let rep = bitmap(of: host),
        let ground = rep.colorAt(x: Int(rect.minX * scale), y: Int(rect.minY * scale)).map(rgb)
      else { return nil }
      var pixels = 0
      for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
          if let colour = rep.colorAt(x: x, y: y), rgb(colour).distance(to: ground) > 32 { pixels += 1 }
        }
      }
      return CGFloat(pixels) / (scale * scale)
    }

    private static func inkColumns(
      of rep: NSBitmapImageRep, in rect: CGRect, scale: CGFloat
    ) -> ClosedRange<CGFloat>? {
      guard let ground = rep.colorAt(x: Int(rect.minX * scale), y: Int(rect.minY * scale)).map(rgb)
      else { return nil }
      let drawn = (Int(rect.minX * scale)..<Int(rect.maxX * scale)).filter { x in
        (Int(rect.minY * scale)..<Int(rect.maxY * scale)).contains { y in
          rep.colorAt(x: x, y: y).map { rgb($0).distance(to: ground) > 32 } ?? false
        }
      }
      guard let first = drawn.first, let last = drawn.last else { return nil }
      return CGFloat(first) / scale...CGFloat(last + 1) / scale
    }
  }
#endif
