import XCTest

/// The share of `image`'s pixels dark enough to be text on the light fixture.
///
/// UIKit can expose an obscured large title to accessibility even when none of its text is drawn.
/// Check the title's own screenshot too; geometry and `exists` alone missed the home-screen bug.
@MainActor func foregroundFraction(_ image: UIImage) -> Double {
  guard let image = image.cgImage else { return 0 }
  var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
  let rendered = pixels.withUnsafeMutableBytes { buffer in
    guard
      let context = CGContext(
        data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return false }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return true
  }
  guard rendered else { return 0 }
  let count = stride(from: 0, to: pixels.count, by: 4).filter { index in
    let rgb = pixels[index...index + 2]
    return rgb.allSatisfy { $0 < 80 }
  }.count
  return Double(count) / Double(image.width * image.height)
}
