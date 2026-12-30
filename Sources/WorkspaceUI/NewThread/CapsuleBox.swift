import CoreGraphics

/// Where an open capsule's box stands.
enum CapsuleBox {
  static let width: CGFloat = 350

  /// Down from its capsule's top (`top` is the capsules' middle). Where it would not fit on the page it moves up, as far
  /// as the words over it; then its rows scroll.
  static func frame(content: CGFloat, top: CGFloat, page: CGSize, contentBottom: CGFloat) -> CGRect {
    let floor = page.height - LLA.Space.l
    let ceiling = contentBottom + LLA.Space.l
    let y = max(min(top - CapsuleRow.height / 2, floor - content), ceiling)
    let width = min(width, page.width - LLA.Space.xl * 2)
    return CGRect(
      x: (page.width - width) / 2, y: y, width: width, height: max(min(content, floor - y), 0))
  }
}

/// The row the capsules stand in.
enum CapsuleRow {
  static let height: CGFloat = 30
  static let gap: CGFloat = 8
}
