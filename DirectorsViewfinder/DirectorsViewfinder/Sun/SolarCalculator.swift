//
//  SolarCalculator.swift
//  DirectorsViewfinder
//
//  Self-contained solar position calculator using the USNO algorithm.
//  Computes sun azimuth, altitude, and solar noon from lat/lon/date.
//  No external dependencies required.
//

import Foundation
import CoreLocation

// MARK: - Solar Phase

enum SolarPhase: String, CaseIterable {
    case night          = "Night"
    case astronomicalTwilight = "Astronomical Twilight"
    case nauticalTwilight     = "Nautical Twilight"
    case civilTwilight        = "Civil Twilight"
    case blueHour       = "Blue Hour"
    case goldenHour     = "Golden Hour"
    case day            = "Day"

    /// Returns the phase for a given solar altitude in degrees.
    static func from(altitude: Double) -> SolarPhase {
        switch altitude {
        case ..<(-18):  return .night
        case (-18)..<(-12): return .astronomicalTwilight
        case (-12)..<(-6):  return .nauticalTwilight
        case (-6)..<(-4):   return .civilTwilight
        case (-4)..<0:      return .blueHour
        case 0..<6:         return .goldenHour
        default:            return .day
        }
    }

    var icon: String {
        switch self {
        case .night:                  return "moon.stars"
        case .astronomicalTwilight:   return "moon"
        case .nauticalTwilight:       return "moonrise"
        case .civilTwilight:          return "sunset"
        case .blueHour:               return "cloud.moon"
        case .goldenHour:             return "sun.horizon"
        case .day:                    return "sun.max"
        }
    }
}

// MARK: - Sun Data

/// All solar metadata captured at the moment a still is taken.
struct SunData: Codable, Equatable {
    /// Degrees clockwise from true north (0–360).
    var azimuth: Double
    /// Degrees above (+) or below (−) the horizon.
    var altitude: Double
    /// Named phase of day derived from altitude.
    var phase: String

    /// Compass bearing the shadow falls toward (opposite of sun).
    var shadowAzimuth: Double
    /// Relative shadow length multiplier vs. subject height.
    /// e.g. 2.0 means shadow is 2× the height of the subject.
    var shadowLengthFactor: Double?

    /// Sun azimuth at sunrise for this location + date.
    var sunriseAzimuth: Double?
    /// Sun azimuth at sunset for this location + date.
    var sunsetAzimuth: Double?
    /// Time of sunrise (local).
    var sunriseTime: Date?
    /// Time of sunset (local).
    var sunsetTime: Date?
    /// Time of solar noon (local).
    var solarNoonTime: Date?

    var solarPhase: SolarPhase { SolarPhase(rawValue: phase) ?? .day }

    static var placeholder: SunData {
        SunData(azimuth: 180, altitude: 45, phase: SolarPhase.goldenHour.rawValue,
                shadowAzimuth: 0, shadowLengthFactor: 1.0)
    }
}

// MARK: - Calculator

struct SolarCalculator {

    /// Compute SunData for the given location, date/time, and UTC offset.
    static func compute(latitude: Double, longitude: Double, date: Date) -> SunData {
        let (az, alt) = sunPosition(lat: latitude, lon: longitude, date: date)
        let phase = SolarPhase.from(altitude: alt)

        let shadowAz = (az + 180).truncatingRemainder(dividingBy: 360)
        let shadowLen: Double? = alt > 0.5
            ? 1.0 / tan(alt * .pi / 180)
            : nil

        // Compute rise/set/noon for the same day
        let (rise, noon, set) = sunTimes(lat: latitude, lon: longitude, date: date)
        let riseAz = rise.map { sunPosition(lat: latitude, lon: longitude, date: $0).azimuth }
        let setAz  = set.map  { sunPosition(lat: latitude, lon: longitude, date: $0).azimuth }

        return SunData(
            azimuth: az,
            altitude: alt,
            phase: phase.rawValue,
            shadowAzimuth: shadowAz,
            shadowLengthFactor: shadowLen,
            sunriseAzimuth: riseAz,
            sunsetAzimuth: setAz,
            sunriseTime: rise,
            sunsetTime: set,
            solarNoonTime: noon
        )
    }

    // MARK: - USNO Solar Position Algorithm

    /// Public accessor for use by SkyFinderARView arc drawing.
    static func sunPosition(latitude lat: Double, longitude lon: Double, date: Date) -> (azimuth: Double, altitude: Double) {
        sunPosition(lat: lat, lon: lon, date: date)
    }

    private static func sunPosition(lat: Double, lon: Double, date: Date) -> (azimuth: Double, altitude: Double) {
        let d = julianDate(date) - 2451545.0  // days from J2000.0

        // Mean longitude and mean anomaly
        var L = (280.460 + 0.9856474 * d).truncatingRemainder(dividingBy: 360)
        var g = (357.528 + 0.9856003 * d).truncatingRemainder(dividingBy: 360)
        if L < 0 { L += 360 }
        if g < 0 { g += 360 }

        let gRad = g * .pi / 180
        // Ecliptic longitude
        let lambda = L + 1.915 * sin(gRad) + 0.020 * sin(2 * gRad)
        let lambdaRad = lambda * .pi / 180

        // Obliquity of ecliptic
        let epsilon = 23.439 - 0.0000004 * d
        let epsilonRad = epsilon * .pi / 180

        // Right ascension and declination
        let sinDec = sin(epsilonRad) * sin(lambdaRad)
        let dec = asin(sinDec)

        // Greenwich Hour Angle — use Greenwich Sidereal Time
        let UT = utHours(date)
        var GMST = 6.697375 + 0.0657098242 * d + UT
        GMST = GMST.truncatingRemainder(dividingBy: 24)
        if GMST < 0 { GMST += 24 }

        // Right ascension (hours)
        var RA = atan2(cos(epsilonRad) * sin(lambdaRad), cos(lambdaRad)) * 180 / .pi / 15
        if RA < 0 { RA += 24 }

        // Local Hour Angle
        var LHA = (GMST + lon / 15 - RA) * 15  // convert hours → degrees
        LHA = LHA.truncatingRemainder(dividingBy: 360)
        if LHA < 0 { LHA += 360 }

        let latRad = lat * .pi / 180
        let lhaRad = LHA * .pi / 180

        // Altitude
        let sinAlt = sin(latRad) * sin(dec) + cos(latRad) * cos(dec) * cos(lhaRad)
        let altitude = asin(max(-1, min(1, sinAlt))) * 180 / .pi

        // Azimuth (from north, clockwise)
        let cosAz = (sin(dec) - sin(latRad) * sinAlt) / (cos(latRad) * cos(asin(sinAlt)))
        var az = acos(max(-1, min(1, cosAz))) * 180 / .pi
        if sin(lhaRad) > 0 { az = 360 - az }

        return (az, altitude)
    }

    // MARK: - Sunrise / Sunset / Noon

    private static func sunTimes(lat: Double, lon: Double, date: Date)
        -> (sunrise: Date?, noon: Date?, sunset: Date?)
    {
        // Use the NOAA approximation: iterate to find when altitude = -0.833°
        let calendar = Calendar(identifier: .gregorian)
        var comps = calendar.dateComponents(in: TimeZone(identifier: "UTC")!, from: date)
        comps.hour = 12; comps.minute = 0; comps.second = 0
        guard let noon = calendar.date(from: comps) else { return (nil, nil, nil) }

        // Find solar noon by maximising altitude near local noon
        let noonUTC = refinedNoon(lat: lat, lon: lon, near: noon)

        // Sunrise: scan backwards from noon until alt crosses -0.833°
        let rise = crossingTime(lat: lat, lon: lon, from: noonUTC, direction: -1)
        let set  = crossingTime(lat: lat, lon: lon, from: noonUTC, direction: +1)
        return (rise, noonUTC, set)
    }

    private static func refinedNoon(lat: Double, lon: Double, near date: Date) -> Date {
        var best = date
        var bestAlt = -90.0
        for offset in stride(from: -120, through: 120, by: 5) {
            let d = date.addingTimeInterval(Double(offset) * 60)
            let alt = sunPosition(lat: lat, lon: lon, date: d).altitude
            if alt > bestAlt { bestAlt = alt; best = d }
        }
        return best
    }

    private static func crossingTime(lat: Double, lon: Double, from noon: Date, direction: Double) -> Date? {
        let target = -0.833  // atmospheric refraction corrected horizon
        var t = noon
        var step = direction * 3600.0  // start with 1-hour steps
        var prev: Double? = nil

        for _ in 0..<100 {
            let alt = sunPosition(lat: lat, lon: lon, date: t).altitude
            if let p = prev, (alt - target) * (p - target) < 0 {
                // Crossed — bisect
                step /= -2
            }
            prev = alt
            t = t.addingTimeInterval(step)
            step *= 0.9
            if abs(step) < 30 { break }
        }
        let finalAlt = sunPosition(lat: lat, lon: lon, date: t).altitude
        return abs(finalAlt - (-0.833)) < 1.0 ? t : nil
    }

    // MARK: - Helpers

    private static func julianDate(_ date: Date) -> Double {
        date.timeIntervalSince1970 / 86400.0 + 2440587.5
    }

    private static func utHours(_ date: Date) -> Double {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents(in: TimeZone(identifier: "UTC")!, from: date)
        return Double(comps.hour ?? 0) + Double(comps.minute ?? 0) / 60.0
            + Double(comps.second ?? 0) / 3600.0
    }
}
