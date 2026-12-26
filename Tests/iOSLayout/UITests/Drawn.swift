import XCTest

/// The share of `image`'s pixels dark enough to be text on the light fixture.
///
/// UIKit can expose an obscured large title to accessibility even when none of its text is drawn.
/// Check the title's own screenshot too; geometry and `exists` alone missed the home-screen bug.
///
/// `shade` is what a pixel is darker than. The default takes the ink only; `mutedShade` takes the muted
/// colour of notes and values (0x5D) too, and none of the card's own greys.
@MainActor func foregroundFraction(_ image: UIImage, darkerThan shade: UInt8 = 80) -> Double {
  guard let image = image.cgImage, let pixels = rgbaPixels(image) else { return 0 }
  let count = stride(from: 0, to: pixels.count, by: 4).filter { index in
    let rgb = pixels[index...index + 2]
    return rgb.allSatisfy { $0 < shade }
  }.count
  return Double(count) / Double(image.width * image.height)
}

let mutedShade: UInt8 = 160

/// The share of `image`'s pixels as red as the light fixture's words of a failure.
@MainActor func redFraction(_ image: UIImage) -> Double {
  guard let image = image.cgImage, let pixels = rgbaPixels(image) else { return 0 }
  let count = stride(from: 0, to: pixels.count, by: 4).filter { index in
    pixels[index] > 100 && pixels[index + 1] < 100 && pixels[index + 2] < 100
  }.count
  return Double(count) / Double(image.width * image.height)
}

/// Where a light card is drawn inside `rect`, in points: the white in it, with the one-pixel hairline
/// around that. A list gives a row's only element the whole row's frame, so a card's own is read here.
@MainActor func drawnCard(_ screenshot: XCUIScreenshot, in rect: CGRect) -> CGRect {
  let part = cropped(screenshot, to: rect)
  guard let image = part.cgImage, let pixels = rgbaPixels(image) else { return .null }
  var box = CGRect.null
  for y in 0..<image.height {
    let row = y * image.width * 4
    func isWhite(_ x: Int) -> Bool { pixels[(row + x * 4)...(row + x * 4 + 2)].allSatisfy { $0 >= 252 } }
    guard let first = (0..<image.width).first(where: isWhite),
      let last = (0..<image.width).last(where: isWhite)
    else { continue }
    box = box.union(CGRect(x: first, y: y, width: last - first + 1, height: 1))
  }
  guard !box.isNull else { return .null }
  return box.insetBy(dx: -1, dy: -1)
    .applying(CGAffineTransform(scaleX: 1 / part.scale, y: 1 / part.scale))
    .offsetBy(dx: rect.minX, dy: rect.minY)
}

/// The first stretch of bare page down `rect` with something drawn on both sides of it, in points: from
/// the bottom of a light card to the top of what follows. Nil when they touch or overlap. Drawn is a
/// card's white and dark text; a card's soft shadow is page.
@MainActor func drawnGap(_ screenshot: XCUIScreenshot, in rect: CGRect) -> ClosedRange<CGFloat>? {
  let part = cropped(screenshot, to: rect)
  guard let image = part.cgImage, let pixels = rgbaPixels(image) else { return nil }
  let drawn = (0..<image.height).map { y in
    stride(from: y * image.width * 4, to: (y + 1) * image.width * 4, by: 4).contains { index in
      let rgb = pixels[index...index + 2]
      return rgb.allSatisfy { $0 >= 252 } || rgb.allSatisfy { $0 < 128 }
    }
  }
  guard let top = drawn.firstIndex(of: true), let start = drawn[top...].firstIndex(of: false),
    let end = drawn[start...].firstIndex(of: true)
  else { return nil }
  return rect.minY + CGFloat(start) / part.scale...rect.minY + CGFloat(end) / part.scale
}

/// The share of the pixels inside `rect`, in points, that are plainly different in two screenshots.
@MainActor func drawnDifference(_ one: XCUIScreenshot, _ other: XCUIScreenshot, in rect: CGRect) -> Double {
  guard let one = cropped(one, to: rect).cgImage, let other = cropped(other, to: rect).cgImage,
    let first = rgbaPixels(one), let second = rgbaPixels(other), first.count == second.count
  else { return 1 }
  let count = stride(from: 0, to: first.count, by: 4).filter { index in
    (index...index + 2).contains { abs(Int(first[$0]) - Int(second[$0])) > 40 }
  }.count
  return Double(count) / Double(first.count / 4)
}

/// `image` as rows of red, green, blue and alpha bytes.
private func rgbaPixels(_ image: CGImage) -> [UInt8]? {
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
  return rendered ? pixels : nil
}

/// The part of a screenshot of the whole screen inside `rect`, in points.
@MainActor func cropped(_ screenshot: XCUIScreenshot, to rect: CGRect) -> UIImage {
  let image = screenshot.image
  let pixels = rect.applying(CGAffineTransform(scaleX: image.scale, y: image.scale)).integral
  guard let part = image.cgImage?.cropping(to: pixels) else { return UIImage() }
  return UIImage(cgImage: part, scale: image.scale, orientation: .up)
}
