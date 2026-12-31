import SwiftUI

/// One item of a long-press menu that UIKit makes on iOS (`TouchMenuAnchor`).
struct TouchMenuItem {
  let title: String
  var glyph: Glyph? = nil
  var isEnabled = true
  let choose: @MainActor () -> Void
}

#if os(iOS)
  import UIKit

  /// Whether a picture of a view stands in its place for UIKit to lift (`TouchMenuArea`).
  @MainActor @Observable final class MenuLift {
    fileprivate(set) var isPictured = false
  }

  /// Draws nothing to be seen where the picture stands. It goes and comes at once, whatever else is moving.
  ///
  /// Not quite nothing: SwiftUI gives no touch to a view at opacity 0, and the picture, which takes none
  /// either, stands for about a second after the menu looks closed. A tap on a tile's Stop then was lost.
  struct GivesWayToPicture: ViewModifier {
    let lift: MenuLift

    func body(content: Content) -> some View {
      content.animation(nil) { $0.opacity(lift.isPictured ? 0.001 : 1) }
    }
  }

  /// Lies behind a view in a scroll view, a tab's face or a background task's tile, and gives it its
  /// long-press menu, through UIKit.
  ///
  /// SwiftUI's `contextMenu` draws an open menu again about a second after it opens, though nothing in it
  /// changed. UIKit puts a new menu in the old one's place for that, and the finger on the old one is
  /// dropped: a tap, or a slide to an item, did nothing (D-429, D-430). A menu UIKit makes once stays as it
  /// is, so what an item does is checked when it is chosen, not when the menu opened.
  ///
  /// The menu belongs to the scroll view, never to a view over the face, so the buttons' taps, their
  /// press, scrolling and VoiceOver are SwiftUI's as before.
  struct TouchMenuAnchor<Face: View>: UIViewRepresentable {
    let face: Face
    let items: [TouchMenuItem]
    let lift: MenuLift
    let menus: TouchMenus

    func makeUIView(context: Context) -> TouchMenuArea {
      let area = TouchMenuArea(menus: menus)
      area.isUserInteractionEnabled = false
      return area
    }

    func updateUIView(_ area: TouchMenuArea, context: Context) {
      let environment = context.environment
      area.items = items
      area.lift = lift
      area.face = { AnyView(face.environment(\.self, environment)) }
      area.refreshPicture()
    }
  }

  /// Where a face is, what its menu holds, and the picture of the face that UIKit lifts.
  ///
  /// What SwiftUI draws in a scroll view has no view to give UIKit, so the face is drawn again in one, which
  /// stands here in the face's place. UIKit shows a view that is on screen in two places at once, under the
  /// finger and in the menu, as it fades one into the other; a view of our own that it only borrowed left
  /// the title blank for some frames.
  final class TouchMenuArea: UIView {
    var items: [TouchMenuItem] = []
    var lift: MenuLift?
    var face: (() -> AnyView)?
    private let menus: TouchMenus
    private weak var scroller: UIView?
    private var picture: UIHostingController<AnyView>?

    init(menus: TouchMenus) {
      self.menus = menus
      super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard window != nil else { return }
      var view = superview
      while let next = view, !(next is UIScrollView) { view = next.superview }
      scroller = view
      if let view { menus.add(self, to: view) }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      picture?.view.frame = pressArea
    }

    /// The face, and for one lower than a control the room over and under it that a tab's touches have too. It is also what the
    /// menu lifts and stands clear of.
    var pressArea: CGRect {
      bounds.insetBy(dx: 0, dy: min(0, (bounds.height - LLA.Metrics.control) / 2))
    }

    /// The face as it stands in the scroll view, for UIKit to lift and to put back.
    func preview() -> UITargetedPreview? {
      guard window != nil, let scroller, let face, !bounds.isEmpty else { return nil }
      let picture = self.picture ?? UIHostingController(rootView: face())
      let view: UIView = picture.view
      if self.picture == nil {
        picture.safeAreaRegions = []
        view.backgroundColor = .clear
        view.accessibilityElementsHidden = true
        view.frame = pressArea
        addSubview(view)
        view.layoutIfNeeded()
        self.picture = picture
        lift?.isPictured = true
      }
      let parameters = UIPreviewParameters()
      parameters.backgroundColor = .clear
      // In the scroll view, so that it goes with the face when the press turns into a scroll.
      let middle = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: scroller)
      return UITargetedPreview(
        view: view, parameters: parameters, target: UIPreviewTarget(container: scroller, center: middle))
    }

    /// The picture says what the face says while a menu is open.
    func refreshPicture() {
      if let face { picture?.rootView = face() }
    }

    func takePictureDown() {
      picture?.view.removeFromSuperview()
      picture = nil
      lift?.isPictured = false
    }
  }

  /// A scroll view's menus: one interaction on it, which finds the face under a press. The view that draws
  /// the faces keeps this, since UIKit does not.
  @MainActor final class TouchMenus: NSObject, UIContextMenuInteractionDelegate {
    /// From a menu's opening until UIKit has put the face back, which it holds as bright as it was
    /// for a while after it looks closed.
    private(set) var isUp = false
    private let areas = NSHashTable<TouchMenuArea>.weakObjects()
    private weak var pressed: TouchMenuArea?
    /// Counts the presses, so that a menu still closing leaves the next press's picture alone.
    private var press = 0

    fileprivate func add(_ area: TouchMenuArea, to scroller: UIView) {
      areas.add(area)
      if !scroller.interactions.contains(where: { ($0 as? UIContextMenuInteraction)?.delegate === self }) {
        scroller.addInteraction(UIContextMenuInteraction(delegate: self))
      }
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let scroller = interaction.view,
        let area = areas.allObjects.first(where: {
          $0.window != nil && $0.pressArea.contains(scroller.convert(location, to: $0))
        })
      else { return nil }
      pressed = area
      let menu = UIMenu(
        children: area.items.map { item in
          UIAction(
            title: item.title, image: item.glyph.flatMap(Self.image),
            attributes: item.isEnabled ? [] : .disabled
          ) { _ in item.choose() }
        })
      return UIContextMenuConfiguration(actionProvider: { _ in menu })
    }

    /// In the app's accent, as SwiftUI draws the icons of its own menus.
    private static func image(_ glyph: Glyph) -> UIImage? {
      UIImage(systemName: glyph.symbol)?
        .withTintColor(UIColor(LLA.Color.accent), renderingMode: .alwaysOriginal)
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
      highlightPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
      press += 1
      return pressed?.preview()
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
      dismissalPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
      pressed?.preview()
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
      animator: (any UIContextMenuInteractionAnimating)?
    ) {
      isUp = true
    }

    /// Also for a press that ends before its menu opens.
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
      animator: (any UIContextMenuInteractionAnimating)?
    ) {
      let closed = { [area = pressed, press, weak self] in
        guard let self else { return }
        let isLast = press == self.press
        if isLast { isUp = false }
        if isLast || pressed !== area { area?.takePictureDown() }
      }
      if let animator { animator.addCompletion(closed) } else { closed() }
    }
  }
#endif
