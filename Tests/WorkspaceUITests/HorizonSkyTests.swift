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
      let half = try #require(sun.half)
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

  @Test func whereTheSunDoesNotRiseOrSet() {
    let zone = "Arctic/Longyearbyen"
    for hour in ["00:30", "06:00", "12:00", "18:00"] {
      #expect(Self.sky("2026-12-21 \(hour)", zone).tones == LLA.Palette.skyNight)
      #expect(Self.sky("2026-12-21 \(hour)", zone).spot == 0.5)
      #expect(Self.sky("2026-06-21 \(hour)", zone).tones == LLA.Palette.skyDay)
    }
  }

  /// Every zone the system lists has a city; one without counts as the equator at its offset.
  @Test func everyTimeZoneHasAPlace() throws {
    let without = TimeZone.knownTimeZoneIdentifiers.filter { ZoneCities.all[$0] == nil }
    #expect(without == ["GMT"])
    let zone = try #require(TimeZone(secondsFromGMT: -5 * 3600))
    let noon = SunDay.around(Date(timeIntervalSince1970: 1_798_570_800), in: zone)
    let half = try #require(noon.half)
    #expect(abs(half - 6 * 3600) < 600)
    let local = (noon.noon.timeIntervalSince1970 - 5 * 3600).truncatingRemainder(dividingBy: 86400)
    #expect(abs(local - 12 * 3600) < 1200)
  }
}
