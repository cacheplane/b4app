import AppKit
import SwiftUI

/// Test helper. Renders a view with `ImageRenderer` at 8x and reads one pixel's alpha.
@MainActor enum MarkPixels {
  /// The alpha (0 to 1) at `point`, given in the view's own points from its top-left. A view that
  /// renders no image reads as 0.
  static func alpha<V: View>(of view: V, at point: CGPoint) -> CGFloat {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 8
    guard let image = renderer.nsImage,
      let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff)
    else { return 0 }
    let x = Int((point.x * 8).rounded())
    let y = Int((point.y * 8).rounded())
    guard x >= 0, y >= 0, x < rep.pixelsWide, y < rep.pixelsHigh,
      let colour = rep.colorAt(x: x, y: y)
    else { return 0 }
    return colour.alphaComponent
  }
}
