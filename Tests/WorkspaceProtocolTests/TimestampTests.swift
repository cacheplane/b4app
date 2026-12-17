import Foundation
import Testing

@testable import WorkspaceProtocol

@Suite struct TimestampTests {
  /// A time already in `now()`'s shape is kept to the millisecond; a round trip through `Date` once
  /// came back a millisecond low (…27.808Z stored as …27.807Z).
  @Test func aNormalizedTimeIsKeptAsItIs() {
    for ms in 0..<1000 {
      let s = String(format: "2026-12-16T04:18:27.%03dZ", ms)
      #expect(Timestamp.normalized(s) == s)
    }
    for _ in 0..<500 {
      let now = Timestamp.string(from: Date(timeIntervalSince1970: Double.random(in: 1.7e9...2.0e9)))
      #expect(Timestamp.normalized(now) == now)
    }
  }

  @Test func otherShapesBecomeMillisecondsAndZ() {
    #expect(Timestamp.normalized("2026-12-15T10:00:00Z") == "2026-12-15T10:00:00.000Z")
    #expect(Timestamp.normalized("2026-12-15T10:00:00.5Z") == "2026-12-15T10:00:00.500Z")
    #expect(Timestamp.normalized("2026-12-15T10:00:00.808Z") == "2026-12-15T10:00:00.808Z")
    #expect(Timestamp.normalized("2026-12-15T11:00:00.808+01:00") == "2026-12-15T10:00:00.808Z")
  }

  @Test func aStringThatIsNotATimeIsRefused() {
    #expect(Timestamp.normalized("yesterday") == nil)
    #expect(Timestamp.normalized("2026-12-15T10:00:00.80xZ") == nil)
    #expect(Timestamp.normalized("") == nil)
  }
}
