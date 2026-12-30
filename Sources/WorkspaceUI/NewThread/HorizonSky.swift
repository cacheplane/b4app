import Foundation

/// The sun's day around a moment, where the time zone's main city is (`ZoneCities`): good to a few minutes there
/// by the usual sunrise equation, an hour or so out at the edge of most zones and three in the widest.
nonisolated struct SunDay {
  /// The solar noon nearest the moment.
  var noon: Date
  /// From sunrise to noon, and noon to sunset. Where the sun stays up it is over 12 hours, by how high it is at
  /// midnight, and where it stays down under nothing, by how low it is at noon: so the days on which a season of
  /// either begins and ends are like those beside them.
  var half: TimeInterval

  static func around(_ date: Date, in zone: TimeZone) -> SunDay {
    let place = place(of: zone, at: date)
    let radians = Double.pi / 180
    // Days since noon UTC on 1 January 2000. The sun is where it is now, not at the noon, or the day's length would
    // change all at once at midnight.
    let now = (date.timeIntervalSince1970 - 946_728_000) / 86400
    let anomaly = (357.5291 + 0.985_600_28 * now) * radians
    let centre = 1.9148 * sin(anomaly) + 0.02 * sin(2 * anomaly) + 0.0003 * sin(3 * anomaly)
    let longitude = anomaly + (centre + 180 + 102.9372) * radians
    // How long after mean solar noon the sun is at its highest there.
    let late = 0.0009 + 0.0053 * sin(anomaly) - 0.0069 * sin(2 * longitude) - place.longitude / 360
    let noon = (now - late).rounded() + late
    let tilt = asin(sin(longitude) * sin(23.44 * radians))
    let latitude = place.latitude * radians
    // The sun's edge at the horizon, seen through the air.
    let edge = -0.833
    let turn = (sin(edge * radians) - sin(latitude) * sin(tilt)) / (cos(latitude) * cos(tilt))
    /// How far the sun is over that at its highest or its lowest, in the time it takes to go so far at a high latitude.
    func over(_ height: Double) -> Double { (asin(height) / radians - edge) * 12.5 * 60 }
    let (up, out) = (sin(latitude) * sin(tilt), cos(latitude) * cos(tilt))
    return SunDay(
      noon: Date(timeIntervalSince1970: 946_728_000 + noon * 86400),
      half: turn > 1
        ? over(up + out) : turn < -1 ? 43200 + over(up - out) : acos(turn) / (2 * .pi) * 86400)
  }

  /// A zone with no city is taken as the equator at its own hours.
  private static func place(of zone: TimeZone, at date: Date) -> (latitude: Double, longitude: Double) {
    if let city = ZoneCities.all[zone.identifier] { return city }
    let offset = Double(zone.secondsFromGMT(for: date)) - zone.daylightSavingTimeOffset(for: date)
    return (0, offset / 240)
  }
}

/// The colours of an empty new thread's light at a moment, and where along it the bright spot is (D-413).
nonisolated struct HorizonSky: Equatable {
  var tones: LLA.SkyTones
  /// A share of the width from the left: a fifth at sunrise, four fifths at sunset, the middle at night.
  var spot: Double

  /// The colours by the minutes since sunrise and until sunset: under nothing, the sun is down.
  private static let rising: [(minutes: Double, tones: LLA.SkyTones)] = [
    (-80, LLA.Palette.skyNight), (-30, LLA.Palette.skyDawn), (-18, LLA.Palette.skyRose),
    (0, LLA.Palette.skySunrise), (60, LLA.Palette.skyGold), (150, LLA.Palette.skyDay),
  ]
  private static let setting: [(minutes: Double, tones: LLA.SkyTones)] = [
    (-85, LLA.Palette.skyNight), (-30, LLA.Palette.skyDusk), (5, LLA.Palette.skySunset),
    (30, LLA.Palette.skyRose), (60, LLA.Palette.skyGold), (150, LLA.Palette.skyDay),
  ]
  /// Where the one goes over into the other, at a noon or a midnight that is not all day or all night.
  private static let between: [(minutes: Double, tones: LLA.SkyTones)] = [
    (-82, LLA.Palette.skyNight), (-30, LLA.Palette.skyDawn.mixed(with: LLA.Palette.skyDusk, by: 0.5)),
    (0, LLA.Palette.skyRose), (60, LLA.Palette.skyGold), (150, LLA.Palette.skyDay),
  ]

  static func at(_ date: Date, in zone: TimeZone) -> HorizonSky {
    let sun = SunDay.around(date, in: zone)
    let half = sun.half / 60
    let fromNoon = date.timeIntervalSince(sun.noon) / 60
    let minutes = half - abs(fromNoon)
    let toMidnight = max(720 - abs(fromNoon), 0)

    let side = tones(at: minutes, fromNoon < 0 ? rising : setting)
    let near = 1 - min(min(abs(fromNoon), toMidnight) / 60, 1)

    // From a fifth of the width to four fifths; less in a day of an hour or two, which has no time for so far.
    let swing = 0.3 * min(max(half / 150, 0), 1)
    let across = half > 0 ? min(max(fromNoon / half, -1), 1) : 0
    // Through dawn and dusk the spot slides between its end and the middle, where it is by midnight, sun or no sun.
    let out = min(max(1 + minutes / 80, 0), 1, toMidnight / 80)
    return HorizonSky(
      tones: near > 0 ? side.mixed(with: tones(at: minutes, between), by: near) : side,
      spot: 0.5 + swing * across * out)
  }

  private static func tones(
    at minutes: Double, _ keys: [(minutes: Double, tones: LLA.SkyTones)]
  ) -> LLA.SkyTones {
    guard let next = keys.firstIndex(where: { minutes < $0.minutes }) else {
      return keys[keys.count - 1].tones
    }
    guard next > 0 else { return keys[0].tones }
    let (from, to) = (keys[next - 1], keys[next])
    return from.tones.mixed(with: to.tones, by: (minutes - from.minutes) / (to.minutes - from.minutes))
  }
}
