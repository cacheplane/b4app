#if os(iOS)
  import SwiftUI
  import UIKit

  /// One item of a tab's long-press menu.
  struct TabMenuItem {
    let title: String
    let glyph: Glyph
    let choose: @MainActor () -> Void
  }

  /// Whether a picture of a tab's face stands in its place for UIKit to lift (`TabMenuArea`).
  @MainActor @Observable final class TabLift {
    fileprivate(set) var isPictured = false
  }

  /// Draws nothing where the picture stands. It goes and comes at once, whatever else is moving.
  struct GivesWayToPicture: ViewModifier {
    let lift: TabLift

    func body(content: Content) -> some View {
      content.animation(nil) { $0.opacity(lift.isPictured ? 0 : 1) }
    }
  }

  /// Lies behind a tab's face and gives the tab its long-press menu, through UIKit.
  ///
  /// SwiftUI's `contextMenu` draws an open menu again about a second after it opens, though nothing in it
  /// changed. UIKit puts a new menu in the old one's place for that, and the finger on the old one is
  /// dropped: a tap, or a slide to an item, did nothing (D-429). A menu UIKit makes once stays as it is.
  ///
  /// The menu belongs to the strip's scroll view, never to a view over the tab, so the button's taps, its
  /// press, scrolling and VoiceOver are SwiftUI's as before.
  struct TabMenuAnchor<Face: View>: UIViewRepresentable {
    let face: Face
    let items: [TabMenuItem]
    let lift: TabLift
    let menus: TabMenus

    func makeUIView(context: Context) -> TabMenuArea {
      let area = TabMenuArea(menus: menus)
      area.isUserInteractionEnabled = false
      return area
    }

    func updateUIView(_ area: TabMenuArea, context: Context) {
      let environment = context.environment
      area.items = items
      area.lift = lift
      area.face = { AnyView(face.environment(\.self, environment)) }
      area.refreshPicture()
    }
  }

  /// Where a tab's face is, what its menu holds, and the picture of the face that UIKit lifts.
  ///
  /// What SwiftUI draws in the strip has no view to give UIKit, so the face is drawn again in one, which
  /// stands here in the face's place. UIKit shows a view that is on screen in two places at once, under the
  /// finger and in the menu, as it fades one into the other; a view of our own that it only borrowed left
  /// the title blank for some frames.
  final class TabMenuArea: UIView {
    var items: [TabMenuItem] = []
    var lift: TabLift?
    var face: (() -> AnyView)?
    private let menus: TabMenus
    private weak var strip: UIView?
    private var picture: UIHostingController<AnyView>?

    init(menus: TabMenus) {
      self.menus = menus
      super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard window != nil else { return }
      var view = superview
      while let next = view, !(next is UIScrollView) { view = next.superview }
      strip = view
      if let view { menus.add(self, to: view) }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      picture?.view.frame = pressArea
    }

    /// The face, and the room over and under it that the button's touches have too. It is also what the
    /// menu lifts and stands clear of.
    var pressArea: CGRect {
      bounds.insetBy(dx: 0, dy: min(0, (bounds.height - LLA.Metrics.control) / 2))
    }

    /// The face as it stands in the strip, for UIKit to lift and to put back.
    func preview() -> UITargetedPreview? {
      guard window != nil, let strip, let face, !bounds.isEmpty else { return nil }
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
      // In the strip, so that it goes with the tab when the press turns into a scroll.
      let middle = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: strip)
      return UITargetedPreview(
        view: view, parameters: parameters, target: UIPreviewTarget(container: strip, center: middle))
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

  /// The strip's menus: one interaction on its scroll view, which finds the tab under a press. The strip
  /// keeps this, since UIKit does not.
  @MainActor final class TabMenus: NSObject, UIContextMenuInteractionDelegate {
    /// From a menu's opening until UIKit has put the tab's face back, which it holds as bright as it was
    /// for a while after it looks closed.
    private(set) var isUp = false
    private let areas = NSHashTable<TabMenuArea>.weakObjects()
    private weak var pressed: TabMenuArea?
    /// Counts the presses, so that a menu still closing leaves the next press's picture alone.
    private var press = 0

    fileprivate func add(_ area: TabMenuArea, to strip: UIView) {
      areas.add(area)
      if !strip.interactions.contains(where: { ($0 as? UIContextMenuInteraction)?.delegate === self }) {
        strip.addInteraction(UIContextMenuInteraction(delegate: self))
      }
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let strip = interaction.view,
        let area = areas.allObjects.first(where: {
          $0.window != nil && $0.pressArea.contains(strip.convert(location, to: $0))
        })
      else { return nil }
      pressed = area
      let menu = UIMenu(
        children: area.items.map { item in
          UIAction(title: item.title, image: Self.image(item.glyph)) { _ in item.choose() }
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
