import CryptoKit
import Foundation
import WorkspaceProtocol

/// A thread's history, read from its Mac through the relay. It is held in memory only: nothing here writes
/// to the mirror or logs.
extension MirrorRelay {
  /// How many times one page is begun again before the read fails.
  static let historyRestarts = 3

  /// Reads one page, a chunk at a time (`ThreadHistoryChunk`). Every chunk after the first names the
  /// version of the page it continues. A reply from another version, or bytes that do not add up to the
  /// digest, begin the page again, so chunks of two versions are never joined.
  @concurrent nonisolated func historyPage(
    threadId: String, before: Int?
  ) async throws -> ThreadHistoryPage {
    var bytes = Data()
    var digest: String?
    var total: Int?
    var restarts = 0
    func restart(from version: String?) throws {
      restarts += 1
      guard restarts <= Self.historyRestarts else {
        throw WorkspaceError(.relayTimeout, "This thread's history kept changing while it was read.")
      }
      bytes = Data()
      digest = version
      total = nil
    }
    while true {
      try Task.checkCancellation()
      let params = ThreadHistoryChunk.Params(
        threadId: threadId, before: before, offset: bytes.count, digest: digest)
      let reply = await command(
        id: UUID().uuidString.lowercased(), method: .threadHistory, params: try JSONValue(encoding: params))
      let answer: ThreadHistoryChunk.Result
      switch reply {
      case .success(let value):
        answer = try Self.readable { try value.decode(ThreadHistoryChunk.Result.self) }
      case .failure(let error):
        guard error.code == .protocolInvalid, error.details?["reason"]?.stringValue == "offset_out_of_range"
        else { throw error }
        try restart(from: nil)
        continue
      }
      if let digest, answer.digest != digest {
        try restart(from: answer.digest)
        continue
      }
      guard let chunk = Data(base64Encoded: answer.chunk), !chunk.isEmpty, answer.offset == bytes.count,
        answer.total == total ?? answer.total, bytes.count + chunk.count <= answer.total
      else {
        try restart(from: nil)
        continue
      }
      digest = answer.digest
      total = answer.total
      bytes.append(chunk)
      guard bytes.count == answer.total else { continue }
      let sum = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
      guard sum == answer.digest else {
        try restart(from: nil)
        continue
      }
      return try Self.readable { try JSONCoding.decoder.decode(ThreadHistoryPage.self, from: bytes) }
    }
  }

  /// A decoding error quotes what it could not decode, which is history, so it goes no further.
  private static func readable<T>(_ decode: () throws -> T) throws -> T {
    do { return try decode() } catch {
      throw WorkspaceError(.protocolInvalid, "The Mac's answer could not be read.")
    }
  }
}
