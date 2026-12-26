import UIKit

/// The message field's VoiceOver actions, read from and run through the app's own accessibility tree: XCTest
/// does not say what an element's custom actions are.
@MainActor enum FieldActions {
  static func all() -> [UIAccessibilityCustomAction] {
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
      for window in scene.windows {
        if let field = field(in: window, depth: 0) { return field.accessibilityCustomActions ?? [] }
      }
    }
    return []
  }

  static func run(_ name: String) {
    guard let action = all().first(where: { $0.name == name }) else { return }
    if let handler = action.actionHandler {
      _ = handler(action)
    } else if let target = action.target as? NSObject {
      _ = target.perform(action.selector, with: action)
    }
  }

  private static func field(in element: NSObject, depth: Int) -> NSObject? {
    guard depth < 80 else { return nil }
    // SwiftUI's own elements answer to it without declaring `UIAccessibilityIdentification`.
    let identifier = #selector(getter: UIAccessibilityIdentification.accessibilityIdentifier)
    if element.responds(to: identifier),
      element.perform(identifier)?.takeUnretainedValue() as? String == "composer",
      element.accessibilityCustomActions?.isEmpty == false || !(element is UIView)
    {
      return element
    }
    var inside = (element.accessibilityElements ?? []).compactMap { $0 as? NSObject }
    if inside.isEmpty {
      let count = element.accessibilityElementCount()
      if count != NSNotFound, count > 0 {
        inside = (0..<count).compactMap { element.accessibilityElement(at: $0) as? NSObject }
      }
    }
    if let view = element as? UIView { inside += view.subviews }
    return inside.lazy.compactMap { field(in: $0, depth: depth + 1) }.first
  }
}
