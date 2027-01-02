import StreamingMarkdown
import WorkspaceProtocol

/// The settled replies of the threads read lately, for every store of one model, so that going back to a
/// thread parses nothing again. It holds message text: a thread or an account that goes must be forgotten
/// here too. What a store has on screen is its own and never depends on what this one lets go.
///
/// An entry answers only for the very text it was parsed from, so a reply whose text changed under the same
/// id is never drawn from its old document.
@MainActor final class SettledDocuments {
  /// A guess (2 MB), counted in the UTF-8 bytes of the texts.
  static let limit = 2_000_000

  private struct Entry {
    let threadId: String
    let text: String
    let document: MarkdownDocument
    let bytes: Int
  }

  private let limit: Int
  /// By item id.
  private var entries: [String: Entry] = [:]
  /// The threads read, the newest last.
  private var order: [String] = []
  /// The deleted threads, for good: there is no undo.
  private var deleted: Set<String> = []
  /// The UTF-8 bytes of the texts held.
  private(set) var bytes = 0

  init(limit: Int = SettledDocuments.limit) { self.limit = limit }

  /// The item's document if it was parsed from this very text. A hit makes its thread the newest.
  func document(for item: DisplayItem, text: String) -> MarkdownDocument? {
    guard let entry = entries[item.id], entry.text == text else { return nil }
    makeNewest(entry.threadId)
    return entry.document
  }

  /// Replaces the item's own entry, makes its thread the newest, and drops whole threads, least recently
  /// used first, until the texts fit; the newest thread always stays. Keeps nothing of a deleted thread: its
  /// transcript can be on screen for a moment more (the iPhone's outgoing page) and draw another reply.
  func keep(_ document: MarkdownDocument, for item: DisplayItem, text: String) {
    guard !deleted.contains(item.threadId) else { return }
    let entry = Entry(threadId: item.threadId, text: text, document: document, bytes: text.utf8.count)
    bytes += entry.bytes - (entries.updateValue(entry, forKey: item.id)?.bytes ?? 0)
    makeNewest(item.threadId)
    while bytes > limit, order.count > 1 {
      let oldest = order[0]
      drop { $0 == oldest }
    }
  }

  /// The thread was deleted: its texts go, and none is taken again.
  func forget(threadId: String) {
    deleted.insert(threadId)
    drop { $0 == threadId }
  }

  /// Drops every thread but these. One it drops can be kept again: a thread just started may not be listed
  /// yet.
  func keepOnly(threadIds: Set<String>) { drop { !threadIds.contains($0) } }

  func removeAll() { drop { _ in true } }

  private func drop(_ goes: (String) -> Bool) {
    guard order.contains(where: goes) else { return }
    order.removeAll(where: goes)
    entries = entries.filter { !goes($0.value.threadId) }
    bytes = entries.values.reduce(0) { $0 + $1.bytes }
  }

  private func makeNewest(_ threadId: String) {
    guard order.last != threadId else { return }
    order.removeAll { $0 == threadId }
    order.append(threadId)
  }
}
