import Darwin
import Foundation

public struct LockRecord: Codable, Sendable, Equatable {
  public var pid: Int32
  /// The kernel's process start time, distinct from when this lock was acquired. Older records omit it.
  public var processStartedAt: Double? = nil
  public var startedAt: String
  public var socketPath: String
}

public enum LockOutcome: Sendable {
  case acquired(SingletonLock)
  case held(LockRecord?)
}

/// Advisory `flock` on a lock file. The lock is released automatically when the process exits,
/// so a crashed coordinator never leaves a live lock behind. The record inside names the holder.
public final class SingletonLock: Sendable {
  private enum Probe: Equatable {
    case free, held, unknown
  }

  public let path: String
  private let descriptor: Int32

  private init(path: String, descriptor: Int32) {
    self.path = path
    self.descriptor = descriptor
  }

  public static func acquire(path: String, socketPath: String) throws -> LockOutcome {
    let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
      let failure = errno
      let holder = readRecord(from: fd)
      close(fd)
      guard failure == EWOULDBLOCK || failure == EAGAIN else {
        throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
      }
      return .held(holder)
    }
    let pid = ProcessInfo.processInfo.processIdentifier
    let record = LockRecord(
      pid: pid, processStartedAt: ProcessInspector.identity(pid: pid)?.startedAt,
      startedAt: ISO8601DateFormatter().string(from: Date()),
      socketPath: socketPath)
    let data = try JSONEncoder().encode(record)
    ftruncate(fd, 0)
    lseek(fd, 0, SEEK_SET)
    _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    return .acquired(SingletonLock(path: path, descriptor: fd))
  }

  /// The record on the locked inode, only while its process still matches the recorded identity.
  /// An unlocked file is stale even when its old pid has been reused by a live process.
  public static func peek(path: String) -> LockRecord? {
    let fd = open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    guard probe(fd) == .held, let record = readRecord(from: fd), record.pid > 0,
      let process = ProcessInspector.identity(pid: record.pid)
    else { return nil }
    if let expected = record.processStartedAt {
      guard process.startedAt == expected else { return nil }
    } else {
      // A pre-upgrade holder has no kernel timestamp in its record. Its process must have started
      // before the lock was acquired; still require the flock above, so a stale pid alone proves nothing.
      guard let acquired = ISO8601DateFormatter().date(from: record.startedAt),
        process.startedAt <= acquired.timeIntervalSince1970 + 1
      else { return nil }
    }
    return record
  }

  /// Whether a holder may still own this lock. An unreadable file is treated as held by cleanup code.
  public static func mayHaveHolder(path: String) -> Bool {
    let fd = open(path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return errno != ENOENT }
    defer { close(fd) }
    return probe(fd) != .free
  }

  private static func probe(_ fd: Int32) -> Probe {
    if flock(fd, LOCK_EX | LOCK_NB) == 0 {
      flock(fd, LOCK_UN)
      return .free
    }
    return errno == EWOULDBLOCK || errno == EAGAIN ? .held : .unknown
  }

  private static func readRecord(from fd: Int32) -> LockRecord? {
    var bytes = [UInt8](repeating: 0, count: 4096)
    let count = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
    guard count > 0, count < bytes.count else { return nil }
    return try? JSONDecoder().decode(LockRecord.self, from: Data(bytes[..<count]))
  }

  /// Clear the old pid while holding the lock, then release it without changing the inode.
  /// Safe to call once.
  public func release() {
    ftruncate(descriptor, 0)
    flock(descriptor, LOCK_UN)
    close(descriptor)
  }
}
