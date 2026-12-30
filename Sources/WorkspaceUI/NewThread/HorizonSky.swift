import Foundation

/// The sun's day around a moment, where the time zone's main city is (`ZoneCities`): good to a few minutes there
/// by the usual sunrise equation, an hour or so out at the edge of most zones and three in the widest.
nonisolated struct SunDay {
  /// The solar noon nearest the moment.
  var noon: Date
  /// From sunrise to noon, and noon to sunset; nil where the sun stays down all day, 12 hours where it stays up.
  var half: TimeInterval?

  static func around(_ date: Date, in zone: TimeZone) -> SunDay {
    let place = place(of: zone, at: date)
    let radians = Double.pi / 180
    // Days since noon UTC on 1 January 2000, at mean solar noon there.
    let now = (date.timeIntervalSince1970 - 946_728_000) / 86400
    let day = (now + place.longitude / 360).rounded() - place.longitude / 360
    let anomaly = (357.5291 + 0.985_600_28 * day) * radians
    let centre = 1.9148 * sin(anomaly) + 0.02 * sin(2 * anomaly) + 0.0003 * sin(3 * anomaly)
    let longitude = anomaly + (centre + 180 + 102.9372) * radians
    let noon = day + 0.0009 + 0.0053 * sin(anomaly) - 0.0069 * sin(2 * longitude)
    let tilt = asin(sin(longitude) * sin(23.44 * radians))
    let latitude = place.latitude * radians
    // The sun's edge at the horizon, seen through the air.
    let turn = (sin(-0.833 * radians) - sin(latitude) * sin(tilt)) / (cos(latitude) * cos(tilt))
    return SunDay(
      noon: Date(timeIntervalSince1970: 946_728_000 + noon * 86400),
      half: turn > 1 ? nil : acos(max(turn, -1)) / (2 * .pi) * 86400)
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
    (-80, LLA.Palette.skyNight), (-30, LLA.Palette.skyDawn), (0, LLA.Palette.skySunrise),
    (60, LLA.Palette.skyGold), (150, LLA.Palette.skyDay),
  ]
  private static let setting: [(minutes: Double, tones: LLA.SkyTones)] = [
    (-85, LLA.Palette.skyNight), (-30, LLA.Palette.skyDusk), (5, LLA.Palette.skySunset),
    (60, LLA.Palette.skyGold), (150, LLA.Palette.skyDay),
  ]
  private static let edge = 0.2

  static func at(_ date: Date, in zone: TimeZone) -> HorizonSky {
    let sun = SunDay.around(date, in: zone)
    guard let half = sun.half.map({ $0 / 60 }) else {
      return HorizonSky(tones: LLA.Palette.skyNight, spot: 0.5)
    }
    let fromNoon = date.timeIntervalSince(sun.noon) / 60
    let across = edge + (1 - 2 * edge) * min(max((fromNoon + half) / (2 * half), 0), 1)
    if half >= 720 { return HorizonSky(tones: LLA.Palette.skyDay, spot: across) }

    let keys = fromNoon < 0 ? rising : setting
    let lit = half - abs(fromNoon)
    // A day or a night too short for all its colours has them closer together, so noon and midnight are whole.
    let room = lit >= 0 ? half / 150 : (720 - half) / 85
    let minutes = lit / min(room, 1)
    // Through dawn and dusk the spot slides between the middle and its end.
    let night = min(max(-minutes / 80, 0), 1)
    return HorizonSky(tones: tones(at: minutes, keys), spot: across + (0.5 - across) * night)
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
