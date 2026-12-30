import CoreGraphics
import Testing

@testable import WorkspaceUI

/// The way of a new thread's light from the horizon to its place under the field.
@Suite struct HorizonGatherTests {
  /// The Mac's page, whose light goes up, and the iPhone's, whose light goes down.
  private static let pages: [(top: CGFloat, page: CGSize, field: CGRect)] = [
    (675, CGSize(width: 900, height: 900), CGRect(x: 90, y: 400, width: 720, height: 44)),
    (452, CGSize(width: 402, height: 540), CGRect(x: 16, y: 455, width: 370, height: 76)),
  ]

  private static func at(_ progress: Double, _ page: Int, top: CGFloat?? = nil) -> HorizonGather? {
    let place = pages[page]
    return HorizonGather.at(progress, top: top ?? place.top, page: place.page, field: place.field, spot: 0.8)
  }

  @Test(arguments: [0, 1]) func itStartsAsTheHorizonAndEndsUnderTheField(_ page: Int) throws {
    let (top, size, field) = Self.pages[page]
    let start = try #require(Self.at(0, page))
    #expect(abs(start.middle.x - size.width / 2) < 0.5 && abs(start.middle.y - top) < 0.5)
    #expect(start.width == size.width && start.spot == 0.8 && start.shade == 1 && start.strength == 1)
    #expect(abs(start.fall - size.width * NewThreadHorizon.falls) < 0.5)
    let end = try #require(Self.at(1, page))
    #expect(abs(end.middle.x - field.midX) < 0.5 && abs(end.middle.y - field.maxY) < 0.5)
    #expect(abs(end.width - field.width) < 0.5 && end.spot == 0.5 && end.shade == 0)
    // Along the field's lower edge and up its round ends, never outside it.
    #expect(end.points.allSatisfy { field.insetBy(dx: -0.5, dy: -0.5).contains($0) })
    #expect(end.points.allSatisfy { $0.y >= field.maxY - 22.5 })
  }

  @Test(arguments: [0, 1]) func itOnlyEverGoesTheOneWay(_ page: Int) throws {
    let steps = try (0...20).map { try #require(Self.at(Double($0) / 20, page)) }
    let down = Self.pages[page].field.maxY > Self.pages[page].top
    for (before, after) in zip(steps, steps.dropFirst()) {
      #expect(down ? after.middle.y >= before.middle.y : after.middle.y <= before.middle.y)
      #expect(after.width <= before.width && after.spot <= before.spot && after.shade <= before.shade)
    }
  }

  /// Where the curve's top is kept while there is none: it neither comes in from the page's own top once there is room
  /// again, nor goes from under a light on its way to the field as a long paste takes the room.
  @Test func theTopIsKeptWhileThereIsNone() {
    var kept = HeldTop()
    #expect(kept.place(nil, isGathered: false) == nil)
    #expect(kept.isFirst)
    #expect(kept.place(600, isGathered: false) == .init(top: 600, isDrawn: true))
    kept.take(600)
    #expect(!kept.isFirst)
    #expect(kept.place(nil, isGathered: false) == .init(top: 600, isDrawn: false))
    #expect(kept.place(nil, isGathered: true) == .init(top: 600, isDrawn: true))
    kept.take(nil)
    #expect(kept.place(nil, isGathered: false) == .init(top: 600, isDrawn: false))
    #expect(kept.place(500, isGathered: false) == .init(top: 500, isDrawn: true))
  }

  @Test func withNoHorizonItIsOnlyUnderTheField() throws {
    #expect(Self.at(0, 0, top: .some(nil)) == nil)
    let half = try #require(Self.at(0.5, 0, top: .some(nil)))
    let end = try #require(Self.at(1, 0))
    #expect(half.points == end.points && half.strength == 0.5)
  }
}
