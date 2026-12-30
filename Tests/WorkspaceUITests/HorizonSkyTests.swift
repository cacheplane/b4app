import Foundation
import Testing

@testable import WorkspaceUI

/// The colours of an empty new thread's horizon: the sun's hours by the time zone, and what they give.
@Suite struct HorizonSkyTests {
  private static func at(_ text: String, _ zone: String) -> (Date, TimeZone) {
    let zone = TimeZone(identifier: zone)!
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = zone
    format.dateFormat = "yyyy-MM-dd HH:mm"
    return (format.date(from: text)!, zone)
  }

  private static func sky(_ text: String, _ zone: String) -> HorizonSky {
    let (date, zone) = at(text, zone)
    return HorizonSky.at(date, in: zone)
  }

  /// Published times, to within 4 minutes, whatever the hour they are asked at.
  @Test(arguments: [
    ("America/Los_Angeles", "2026-12-29", "06:57", "16:52"),
    ("Europe/London", "2026-06-21", "04:43", "21:21"),
    ("Australia/Sydney", "2026-12-22", "05:41", "20:05"), ("Asia/Tokyo", "2026-03-20", "05:45", "17:53"),
  ])
  func theSunsHours(_ zone: String, _ day: String, _ rises: String, _ sets: String) throws {
    for hour in ["03:00", "12:00", "22:30"] {
      let (date, timeZone) = Self.at("\(day) \(hour)", zone)
      let sun = SunDay.around(date, in: timeZone)
      let half = sun.half
      #expect(
        abs(sun.noon.addingTimeInterval(-half).timeIntervalSince(Self.at("\(day) \(rises)", zone).0)) < 240)
      #expect(
        abs(sun.noon.addingTimeInterval(half).timeIntervalSince(Self.at("\(day) \(sets)", zone).0)) < 240)
    }
  }

  @Test func eachTimeOfDayHasItsColours() {
    let zone = "America/Los_Angeles"
    let (night, dawn, day) = (LLA.Palette.skyNight, LLA.Palette.skyDawn, LLA.Palette.skyDay)
    #expect(Self.sky("2026-12-29 01:00", zone).tones == night)
    #expect(Self.sky("2026-12-29 23:30", zone).tones == night)
    #expect(Self.sky("2026-12-29 12:00", zone).tones == day)
    #expect(Self.near(Self.sky("2026-12-29 06:27", zone).tones, dawn))
    #expect(Self.near(Self.sky("2026-12-29 06:57", zone).tones, LLA.Palette.skySunrise))
    #expect(Self.near(Self.sky("2026-12-29 16:47", zone).tones, LLA.Palette.skySunset))
    #expect(Self.near(Self.sky("2026-12-29 17:22", zone).tones, LLA.Palette.skyDusk))
  }

  private static func near(_ a: LLA.SkyTones, _ b: LLA.SkyTones) -> Bool {
    func apart(_ x: UInt32, _ y: UInt32) -> Int {
      [16, 8, 0].map { abs(Int(x >> $0 & 0xFF) - Int(y >> $0 & 0xFF)) }.max()!
    }
    return apart(a.line, b.line) <= 16 && apart(a.light, b.light) <= 16
  }

  @Test func theBrightSpotFollowsTheSun() {
    let zone = "America/Los_Angeles"
    #expect(abs(Self.sky("2026-12-29 06:57", zone).spot - 0.2) < 0.02)
    #expect(abs(Self.sky("2026-12-29 11:55", zone).spot - 0.5) < 0.02)
    #expect(abs(Self.sky("2026-12-29 16:52", zone).spot - 0.8) < 0.02)
    #expect(Self.sky("2026-12-29 01:00", zone).spot == 0.5)
  }

  /// Every minute of a day, in short days, short nights and ordinary ones: neither the colours nor the spot
  /// jumps, midnight included.
  @Test(arguments: [
    ("America/Los_Angeles", "2026-12-29"), ("Europe/Helsinki", "2026-06-21"),
    ("America/Anchorage", "2026-12-21"),
    ("Atlantic/Reykjavik", "2026-06-10"), ("Atlantic/Reykjavik", "2026-12-21"), ("Etc/GMT+5", "2026-05-05"),
  ])
  func nothingJumps(_ zone: String, _ day: String) {
    let (start, timeZone) = Self.at("\(day) 00:00", zone)
    var last = HorizonSky.at(start, in: timeZone)
    for minute in 1...1500 {
      let sky = HorizonSky.at(start.addingTimeInterval(Double(minute) * 60), in: timeZone)
      #expect(Self.near(sky.tones, last.tones) && abs(sky.spot - last.spot) < 0.03, "minute \(minute)")
      last = sky
    }
  }

  /// Nor where the sun stops setting or rising for a season, over the days on which that begins and ends: the bright
  /// spot does not leap from one side to the other at midnight.
  @Test(arguments: [
    "2026-02-12", "2026-04-16", "2026-06-18", "2026-08-20", "2026-10-22", "2026-12-18",
  ])
  func nothingJumpsWhereTheSunStaysUpOrDown(_ day: String) {
    for zone in ["Arctic/Longyearbyen", "Antarctica/Casey", "America/Nome", "Antarctica/McMurdo"] {
      let (start, timeZone) = Self.at("\(day) 00:00", zone)
      var last = HorizonSky.at(start, in: timeZone)
      for minute in 1...(10 * 1440) {
        let sky = HorizonSky.at(start.addingTimeInterval(Double(minute) * 60), in: timeZone)
        guard Self.near(sky.tones, last.tones), abs(sky.spot - last.spot) < 0.03 else {
          Issue.record("\(zone), minute \(minute): \(last) to \(sky)")
          break
        }
        last = sky
      }
    }
  }

  /// A sunrise or a sunset is never the red of a failure, on the way there and back too. By the eye's measure (OKLab)
  /// 0.02 is just seen, and the sunrise's orange is 0.063 away.
  @Test(arguments: [
    ("America/Los_Angeles", "2026-12-29"), ("Atlantic/Reykjavik", "2026-06-10"),
    ("Arctic/Longyearbyen", "2026-10-22"), ("Arctic/Longyearbyen", "2026-04-16"),
  ])
  func neverTheRedOfAFailure(_ zone: String, _ day: String) {
    let (start, timeZone) = Self.at("\(day) 00:00", zone)
    var nearest = 1.0
    for minute in stride(from: 0, to: 10 * 1440, by: 2) {
      let line = HorizonSky.at(start.addingTimeInterval(Double(minute) * 60), in: timeZone).tones.line
      for red in [LLA.Palette.danger.light, LLA.Palette.danger.dark] {
        nearest = min(nearest, Self.apart(line, red))
      }
    }
    #expect(nearest >= 0.055)
  }

  private static func apart(_ a: UInt32, _ b: UInt32) -> Double {
    func lab(_ colour: UInt32) -> [Double] {
      let light = [16, 8, 0].map { shift -> Double in
        let part = Double(colour >> shift & 0xFF) / 255
        return part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
      }
      func times(_ rows: [[Double]], _ column: [Double]) -> [Double] {
        rows.map { row in zip(row, column).reduce(0) { $0 + $1.0 * $1.1 } }
      }
      let cones = times(
        [
          [0.4122214708, 0.5363325363, 0.0514459929], [0.2119034982, 0.6806995451, 0.1073969566],
          [0.0883024619, 0.2817188376, 0.6299787005],
        ], light)
      return times(
        [
          [0.2104542553, 0.7936177850, -0.0040720468], [1.9779984951, -2.4285922050, 0.4505937099],
          [0.0259040371, 0.7827717662, -0.8086757660],
        ], cones.map { cbrt($0) })
    }
    return zip(lab(a), lab(b)).reduce(0) { $0 + pow($1.0 - $1.1, 2) }.squareRoot()
  }

  @Test func whereTheSunDoesNotRiseOrSet() {
    let zone = "Arctic/Longyearbyen"
    for hour in ["00:30", "06:00", "12:00", "18:00"] {
      #expect(Self.sky("2026-12-21 \(hour)", zone).tones == LLA.Palette.skyNight)
      #expect(Self.sky("2026-12-21 \(hour)", zone).spot == 0.5)
      #expect(Self.sky("2026-06-21 \(hour)", zone).tones == LLA.Palette.skyDay)
    }
  }

  /// Nearly every zone the system lists has a city: one that a new system adds waits here for its own. One without
  /// counts as the equator at its offset.
  @Test func everyTimeZoneHasAPlace() throws {
    let without = TimeZone.knownTimeZoneIdentifiers.filter { ZoneCities.all[$0] == nil }
    #expect(without.count <= 5, "\(without)")
    let zone = try #require(TimeZone(secondsFromGMT: -5 * 3600))
    let noon = SunDay.around(Date(timeIntervalSince1970: 1_798_570_800), in: zone)
    let half = noon.half
    #expect(abs(half - 6 * 3600) < 600)
    let local = (noon.noon.timeIntervalSince1970 - 5 * 3600).truncatingRemainder(dividingBy: 86400)
    #expect(abs(local - 12 * 3600) < 1200)
  }
}
