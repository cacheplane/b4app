import CryptoKit
import Foundation

/// The encoded history pages this Mac served last, by digest, so a phone that reads a page in chunks gets
/// every chunk from one version of it while the thread goes on changing. In memory only, and small: at
/// most `capacity` pages, none served again once `lifetime` has passed since it was last served. An
/// expired page is let go at the next lookup or store.
struct HistoryPageCache {
  static let capacity = 4
  static let lifetime = Duration.seconds(60)

  struct Page {
    var threadId: String
    /// Lowercase hex SHA-256 of `bytes`.
    var digest: String
    var bytes: Data
    fileprivate var servedAt: ContinuousClock.Instant
  }

  private let now: @Sendable () -> ContinuousClock.Instant
  /// Least recently served first.
  private var pages: [Page] = []
  var count: Int { pages.count }

  init(now: @escaping @Sendable () -> ContinuousClock.Instant) { self.now = now }

  /// The held page of `threadId` with this digest, which counts as served now; nil when it is not held.
  mutating func page(threadId: String, digest: String) -> Page? {
    dropExpired()
    guard let index = pages.firstIndex(where: { $0.threadId == threadId && $0.digest == digest }) else {
      return nil
    }
    var page = pages.remove(at: index)
    page.servedAt = now()
    pages.append(page)
    return page
  }

  /// Holds a page just encoded, in place of the same one or, when full, the least recently served.
  mutating func store(threadId: String, bytes: Data) -> Page {
    dropExpired()
    let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    pages.removeAll { $0.threadId == threadId && $0.digest == digest }
    if pages.count >= Self.capacity { pages.removeFirst() }
    let page = Page(threadId: threadId, digest: digest, bytes: bytes, servedAt: now())
    pages.append(page)
    return page
  }

  private mutating func dropExpired() {
    let now = now()
    pages.removeAll { now - $0.servedAt >= Self.lifetime }
  }
}
