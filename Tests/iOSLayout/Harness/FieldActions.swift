import UIKit

/// The VoiceOver actions of the message field, or of a thread's row in the list, read from and run through the
/// app's own accessibility tree: XCTest does not say what an element's custom actions are.
@MainActor enum FieldActions {
  /// How often they were read, and their names, or that no field was found: a test tells a new answer from the
  /// last by the count.
  private(set) static var reads = 0
  static func read() -> String { read { isCalled("composer", $0) } ?? "\(reads): no field" }

  /// Those of the row whose label has `title` in it.
  static func read(row title: String) -> String {
    read { isCalled("thread-row", $0) && $0.accessibilityLabel?.contains(title) == true }
      ?? "\(reads): no row"
  }

  /// Opens the row whose label has `title` in it, as VoiceOver's double tap does.
  static func press(row title: String) {
    let rows = elements { isCalled("thread-row", $0) && $0.accessibilityLabel?.contains(title) == true }
    _ = rows.first { $0.accessibilityActivate() }
  }

  private static func read(_ matches: (NSObject) -> Bool) -> String? {
    reads += 1
    return all(matches).map { "\(reads): " + $0.map(\.name).joined(separator: ", ") }
  }

  /// Nil when nothing matches. More than one element can carry an identifier, and one of them the actions.
  private static func all(_ matches: (NSObject) -> Bool) -> [UIAccessibilityCustomAction]? {
    let actions = elements(matches).map { $0.accessibilityCustomActions ?? [] }
    return actions.first { !$0.isEmpty } ?? actions.first
  }

  private static func elements(_ matches: (NSObject) -> Bool) -> [NSObject] {
    var found: [NSObject] = []
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
      for window in scene.windows { collect(&found, matches, in: window, depth: 0) }
    }
    return found
  }

  static func run(_ name: String) {
    guard let action = all({ isCalled("composer", $0) })?.first(where: { $0.name == name }) else { return }
    if let handler = action.actionHandler {
      _ = handler(action)
    } else if let target = action.target as? NSObject {
      _ = target.perform(action.selector, with: action)
    }
  }

  private static func isCalled(_ name: String, _ element: NSObject) -> Bool {
    // SwiftUI's own elements answer to it without declaring `UIAccessibilityIdentification`.
    let identifier = #selector(getter: UIAccessibilityIdentification.accessibilityIdentifier)
    return element.responds(to: identifier)
      && element.perform(identifier)?.takeUnretainedValue() as? String == name
  }

  private static func collect(
    _ found: inout [NSObject], _ matches: (NSObject) -> Bool, in element: NSObject, depth: Int
  ) {
    guard depth < 80 else { return }
    if matches(element) { found.append(element) }
    var inside = (element.accessibilityElements ?? []).compactMap { $0 as? NSObject }
    if inside.isEmpty {
      let count = element.accessibilityElementCount()
      if count != NSNotFound, count > 0 {
        inside = (0..<count).compactMap { element.accessibilityElement(at: $0) as? NSObject }
      }
    }
    if let view = element as? UIView { inside += view.subviews }
    for element in inside { collect(&found, matches, in: element, depth: depth + 1) }
  }
}
