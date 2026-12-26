import UIKit

/// The message field's VoiceOver actions, read from and run through the app's own accessibility tree: XCTest
/// does not say what an element's custom actions are.
@MainActor enum FieldActions {
  /// How often they were read, and their names, or that no field was found: a test tells a new answer from the
  /// last by the count.
  private(set) static var reads = 0
  static func read() -> String {
    reads += 1
    return "\(reads): \(all().map { $0.map(\.name).joined(separator: ", ") } ?? "no field")"
  }

  /// Nil when there is no field. More than one element can carry its identifier, and one of them the actions.
  private static func all() -> [UIAccessibilityCustomAction]? {
    var fields: [NSObject] = []
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
      for window in scene.windows { collect(&fields, in: window, depth: 0) }
    }
    let actions = fields.map { $0.accessibilityCustomActions ?? [] }
    return actions.first { !$0.isEmpty } ?? actions.first
  }

  static func run(_ name: String) {
    guard let action = all()?.first(where: { $0.name == name }) else { return }
    if let handler = action.actionHandler {
      _ = handler(action)
    } else if let target = action.target as? NSObject {
      _ = target.perform(action.selector, with: action)
    }
  }

  private static func collect(_ fields: inout [NSObject], in element: NSObject, depth: Int) {
    guard depth < 80 else { return }
    // SwiftUI's own elements answer to it without declaring `UIAccessibilityIdentification`.
    let identifier = #selector(getter: UIAccessibilityIdentification.accessibilityIdentifier)
    if element.responds(to: identifier),
      element.perform(identifier)?.takeUnretainedValue() as? String == "composer"
    {
      fields.append(element)
    }
    var inside = (element.accessibilityElements ?? []).compactMap { $0 as? NSObject }
    if inside.isEmpty {
      let count = element.accessibilityElementCount()
      if count != NSNotFound, count > 0 {
        inside = (0..<count).compactMap { element.accessibilityElement(at: $0) as? NSObject }
      }
    }
    if let view = element as? UIView { inside += view.subviews }
    for element in inside { collect(&fields, in: element, depth: depth + 1) }
  }
}
