import Foundation
import MachO

/// Which flavour of the app a count came from. The apps give it, since `WorkspaceUI` knows neither
/// app's own flavour type. A name this build does not know reads as `unknown`.
public nonisolated enum FlavorTag: String, Codable, Equatable, Sendable {
  case prod, beta, local, hosted, unknown

  public init(from decoder: any Decoder) throws {
    let name = try decoder.singleValueContainer().decode(String.self)
    self = FlavorTag(rawValue: name) ?? .unknown
  }
}

/// Which build counted: its version, its number, and the linker's UUID of the binary itself, which
/// tells two builds with one number apart. It says nothing of the device or the account.
nonisolated struct BuildIdentity: Codable, Equatable, Sendable {
  var major: Int
  var minor: Int
  var patch: Int
  var number: Int
  var binary: UUID
  var flavor: FlavorTag
  var debug: Bool

  /// What a stored build that lacks a field gets for it.
  static let unknown = BuildIdentity(
    major: 0, minor: 0, patch: 0, number: 0,
    binary: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)), flavor: .unknown, debug: false)

  /// The binary this code is linked into, read once.
  private static let thisBinary = binaryUUID(header: #dsohandle) ?? unknown.binary

  static func current(flavor: FlavorTag) -> BuildIdentity {
    func words(_ key: String) -> String {
      Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }
    let version = words("CFBundleShortVersionString")
      .split(separator: ".", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
    func part(_ index: Int) -> Int { index < version.count ? version[index] : 0 }
    #if DEBUG
      let debug = true
    #else
      let debug = false
    #endif
    return BuildIdentity(
      major: part(0), minor: part(1), patch: part(2), number: Int(words("CFBundleVersion")) ?? 0,
      binary: thisBinary, flavor: flavor, debug: debug)
  }

  /// The `LC_UUID` of the 64-bit Mach-O image whose header is at `header`, nil for any other kind of
  /// image and for one without the command.
  static func binaryUUID(header: UnsafeRawPointer) -> UUID? {
    let image = header.load(as: mach_header_64.self)
    guard image.magic == UInt32(MH_MAGIC_64) else { return nil }
    var command = header + MemoryLayout<mach_header_64>.size
    for _ in 0..<image.ncmds {
      let next = command.load(as: load_command.self)
      if next.cmd == UInt32(LC_UUID) {
        return UUID(uuid: command.load(as: uuid_command.self).uuid)
      }
      // A command is never smaller than its own two numbers; a smaller size would not move on.
      guard next.cmdsize >= 8 else { return nil }
      command += Int(next.cmdsize)
    }
    return nil
  }

  /// `date`'s day as the number yyyymmdd of the Gregorian calendar, whatever calendar the owner uses.
  static func day(_ date: Date, in timeZone: TimeZone = .current) -> Int {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar.component(.year, from: date) * 10_000
      + calendar.component(.month, from: date) * 100 + calendar.component(.day, from: date)
  }
}

nonisolated extension BuildIdentity {
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let unknown = BuildIdentity.unknown
    major = try c.decodeIfPresent(Int.self, forKey: .major) ?? unknown.major
    minor = try c.decodeIfPresent(Int.self, forKey: .minor) ?? unknown.minor
    patch = try c.decodeIfPresent(Int.self, forKey: .patch) ?? unknown.patch
    number = try c.decodeIfPresent(Int.self, forKey: .number) ?? unknown.number
    binary = try c.decodeIfPresent(UUID.self, forKey: .binary) ?? unknown.binary
    flavor = try c.decodeIfPresent(FlavorTag.self, forKey: .flavor) ?? unknown.flavor
    debug = try c.decodeIfPresent(Bool.self, forKey: .debug) ?? unknown.debug
  }
}
