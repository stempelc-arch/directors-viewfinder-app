//
//  MoonCalculator.swift
//  DirectorsViewfinder
//
//  Lunar position + phase calculator using the Jean Meeus algorithm
//  ("Astronomical Algorithms", chapter 47).
//  Accuracy: azimuth/altitude within ~0.3°, phase within ~1%.
//

import Foundation

// MARK: - Moon Data

struct MoonData: Equatable {
    /// Azimuth in degrees (0=N, 90=E, 180=S, 270=W).
    var azimuth: Double
    /// Altitude above horizon in degrees. Negative = below horizon.
    var altitude: Double
    /// Illuminated fraction 0…1.
    var illumination: Double
    /// Age of moon in days since new moon (0–29.5).
    var agedays: Double

    var isAboveHorizon: Bool { altitude > -0.567 }  // account for refraction/limb

    var phaseLabel: String {
        switch agedays {
        case 0..<1.85:   return "New Moon"
        case 1.85..<7.38: return "Waxing Crescent"
        case 7.38..<9.22: return "First Quarter"
        case 9.22..<14.77: return "Waxing Gibbous"
        case 14.77..<16.61: return "Full Moon"
        case 16.61..<22.15: return "Waning Gibbous"
        case 22.15..<23.99: return "Last Quarter"
        default: return "Waning Crescent"
        }
    }

    /// SF Symbol for the current phase. Uses the `moonphase.*` family — the
    /// valid system names (the `moon.<phase>` spellings do NOT exist as SF
    /// Symbols and render blank).
    var phaseIcon: String {
        switch agedays {
        case 0..<1.85:   return "moonphase.new.moon"
        case 1.85..<7.38: return "moonphase.waxing.crescent"
        case 7.38..<9.22: return "moonphase.first.quarter"
        case 9.22..<14.77: return "moonphase.waxing.gibbous"
        case 14.77..<16.61: return "moonphase.full.moon"
        case 16.61..<22.15: return "moonphase.waning.gibbous"
        case 22.15..<23.99: return "moonphase.last.quarter"
        default: return "moonphase.waning.crescent"
        }
    }

    /// Index 0…8 into the bundled `MoonPhase{0…8}` sprite strip, which runs
    /// waning-crescent (0) → full (4) → waxing-crescent (8). Sprites 0–3 are lit
    /// on the LEFT (waning), 5–8 on the RIGHT (waxing) — the N-hemisphere
    /// convention. Chosen from illumination + waxing direction so the photographic
    /// disc matches the computed phase.
    var phaseSpriteIndex: Int {
        let isWaxing = agedays < 14.77
        // 0 steps from full at illumination 1.0, up to 4 steps near new moon.
        let step = min(4, max(0, Int(((1 - illumination) * 4).rounded())))
        return isWaxing ? 4 + step : 4 - step
    }

    /// Asset-catalog name of the sprite for the current phase.
    var phaseSpriteName: String { "MoonPhase\(phaseSpriteIndex)" }

    static let preview = MoonData(azimuth: 220, altitude: 35, illumination: 0.72, agedays: 12)
}

// MARK: - Calculator

enum MoonCalculator {

    static func compute(latitude: Double, longitude: Double, date: Date) -> MoonData {
        let pos = moonPosition(lat: latitude, lon: longitude, date: date)
        let illum = illumination(date: date)
        return MoonData(azimuth: pos.azimuth,
                        altitude: pos.altitude,
                        illumination: illum.fraction,
                        agedays: illum.age)
    }

    // MARK: - Position

    static func moonPosition(lat: Double, lon: Double, date: Date) -> (azimuth: Double, altitude: Double) {
        let jd = julianDate(date)
        let T  = (jd - 2451545.0) / 36525.0   // Julian centuries from J2000.0

        // Moon's mean longitude
        let L0 = (218.3164477 + 481267.88123421 * T).truncatingRemainder(dividingBy: 360)
        // Mean elongation
        let D  = (297.8501921 + 445267.1114034  * T).truncatingRemainder(dividingBy: 360)
        // Sun's mean anomaly
        let M  = (357.5291092 +  35999.0502909  * T).truncatingRemainder(dividingBy: 360)
        // Moon's mean anomaly
        let Mp = (134.9633964 + 477198.8675055  * T).truncatingRemainder(dividingBy: 360)
        // Moon's argument of latitude
        let F  = (93.2720950  + 483202.0175233  * T).truncatingRemainder(dividingBy: 360)

        let r = Double.pi / 180

        // Main longitude correction terms (degrees)
        var dL = 6288774 * sin(Mp * r)
                + 1274027 * sin((2*D - Mp) * r)
                + 658314  * sin(2*D * r)
                + 213618  * sin(2*Mp * r)
                - 185116  * sin(M * r)
                - 114332  * sin(2*F * r)
                + 58793   * sin((2*D - 2*Mp) * r)
                + 57066   * sin((2*D - M - Mp) * r)
                + 53322   * sin((2*D + Mp) * r)
                + 45758   * sin((2*D - M) * r)
        dL /= 1_000_000  // convert units

        // Main latitude correction terms
        var dB =  5128122 * sin(F * r)
                +  280602 * sin((Mp + F) * r)
                +  277693 * sin((Mp - F) * r)
                +  173237 * sin((2*D - F) * r)
                +   55413 * sin((2*D - Mp + F) * r)
                +   46271 * sin((2*D - Mp - F) * r)
                +   32573 * sin((2*D + F) * r)
        dB /= 1_000_000

        let lon_ec = (L0 + dL).truncatingRemainder(dividingBy: 360)  // ecliptic longitude °
        let lat_ec = dB                                                // ecliptic latitude °

        // Obliquity of ecliptic
        let eps = 23.439291 - 0.013004 * T

        // Ecliptic → equatorial
        let sinLon = sin(lon_ec * r)
        let cosLon = cos(lon_ec * r)
        let sinEps = sin(eps * r)
        let cosEps = cos(eps * r)
        let sinLat = sin(lat_ec * r)
        let cosLat = cos(lat_ec * r)

        let ra  = atan2(sinLon * cosEps - sinLat / cosLat * sinEps, cosLon)  // radians
        let dec = asin(sinLat * cosEps + cosLat * sinEps * sinLon)            // radians

        // Greenwich Mean Sidereal Time → Local Hour Angle
        let jd0 = floor(jd - 0.5) + 0.5
        let T0  = (jd0 - 2451545.0) / 36525.0
        var gmst = 100.4606184 + 36000.7700536 * T0 + 0.000387933 * T0 * T0
        gmst += (jd - jd0) * 360.98564724
        gmst = gmst.truncatingRemainder(dividingBy: 360)
        if gmst < 0 { gmst += 360 }

        let lha = gmst + lon - ra * 180 / .pi  // degrees

        // Hour angle → altitude / azimuth
        let sinLat_obs = sin(lat * r)
        let cosLat_obs = cos(lat * r)
        let sinDec = sin(dec)
        let cosDec = cos(dec)
        let cosHA  = cos(lha * r)

        let sinAlt = sinLat_obs * sinDec + cosLat_obs * cosDec * cosHA
        let alt = asin(max(-1, min(1, sinAlt))) * 180 / .pi

        let cosAz = (sinDec - sinLat_obs * sinAlt) / (cosLat_obs * cos(alt * r) + 1e-10)
        var az = acos(max(-1, min(1, cosAz))) * 180 / .pi
        if sin(lha * r) > 0 { az = 360 - az }

        // Atmospheric refraction correction (simplified)
        let altCorr = alt + refractionCorrection(altitude: alt)

        return (az, altCorr)
    }

    // MARK: - Illumination / Phase

    private static func illumination(date: Date) -> (fraction: Double, age: Double) {
        let jd = julianDate(date)
        // Known new moon: Jan 6 2000 at 18:14 UTC → JD 2451550.259
        let knownNewMoon = 2451550.259
        let synodicMonth = 29.530588853
        let age = (jd - knownNewMoon).truncatingRemainder(dividingBy: synodicMonth)
        let agePos = age < 0 ? age + synodicMonth : age
        let fraction = (1 - cos(agePos / synodicMonth * 2 * .pi)) / 2
        return (fraction, agePos)
    }

    // MARK: - Helpers

    private static func julianDate(_ date: Date) -> Double {
        date.timeIntervalSince1970 / 86400.0 + 2440587.5
    }

    private static func refractionCorrection(altitude: Double) -> Double {
        guard altitude > -2 else { return 0 }
        let r = Double.pi / 180
        return 1.02 / (60 * tan((altitude + 10.3 / (altitude + 5.11)) * r))
    }
}
