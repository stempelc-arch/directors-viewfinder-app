//
//  CameraColorProfile.swift
//  DirectorsViewfinder
//
//  Defines the log curve and color space for each supported cinema camera.
//  Used by ColorPipelineEngine to select the correct Apple Log → Camera Log
//  transform LUT in the color management chain.
//

import Foundation

// MARK: - Log Curve

/// The native log encoding of a cinema camera.
/// Each case corresponds to a bundled transform LUT in Resources/TransformLUTs/.
enum CameraLogCurve: String, CaseIterable {
    case appleLog   = "AppleLog"     // iPhone — no transform needed (identity)
    case logC3      = "LogC3"        // ARRI ALEXA 35, Mini LF, Mini, LF, 65
    case logC4      = "LogC4"        // ARRI ALEXA 35 LogC4 mode (uses LogC3 LUT as approximation)
    case log3G10    = "Log3G10"      // RED V-RAPTOR, KOMODO, MONSTRO, HELIUM
    case sLog3      = "SLog3"        // Sony VENICE, FX9, FX6, FX3, FX30
    case vLog       = "VLog"         // Panasonic S1H, BGH1, Lumix BS1H
    case cineon     = "Cineon"       // Generic film-print input (used for emulation path)
    case cLog2      = "CLog2"        // Canon Cinema EOS (C500 MkII, C70, R5C)
    case bmFilmGen5 = "BMFilmGen5"   // Blackmagic Pocket 6K Pro, URSA Mini Pro G2+
    case fLog2      = "FLog2"        // Fujifilm GFX ETERNA 55 (F-Log2 C / F-Gamut C)

    /// Display label shown in the LUT mode UI.
    var displayName: String {
        switch self {
        case .appleLog:   return "Apple Log"
        case .logC3:      return "ARRI LogC3"
        case .logC4:      return "ARRI LogC4"
        case .log3G10:    return "RED Log3G10"
        case .sLog3:      return "Sony S-Log3"
        case .vLog:       return "Panasonic V-Log"
        case .cineon:     return "Cineon"
        case .cLog2:      return "Canon C-Log2"
        case .bmFilmGen5: return "BM Film Gen5"
        case .fLog2:      return "Fujifilm F-Log2"
        }
    }

    /// The look-LUT input log space this camera's native log corresponds to, by
    /// log IDENTITY (not display string). Used to decide whether a conform node is
    /// needed before a look LUT — "ARRI LogC3" (CameraLogCurve) and "LogC3"
    /// (LogInputSpace) are the SAME log and must NOT trigger a spurious conform.
    /// nil when there's no matching LogInputSpace (Canon C-Log2, BM Film Gen5) — a
    /// look LUT authored in a known log always needs a conform from those.
    var lutInputSpace: LogInputSpace? {
        switch self {
        case .appleLog:                return .appleLog
        case .logC3, .logC4, .cineon:  return .logC3   // engine treats LogC4≈LogC3
        case .log3G10:                 return .log3G10
        case .sLog3:                   return .sLog3
        case .vLog:                    return .vLog
        case .fLog2:                   return .fLog2
        case .cLog2, .bmFilmGen5:      return nil
        }
    }

    /// Filename of the Apple Log → this log transform LUT in Resources/TransformLUTs/.
    /// Nil means no transform is needed (input is already Apple Log).
    var appleLogTransformLUTName: String? {
        switch self {
        case .appleLog:   return nil                        // identity — skip
        case .logC4:      return "AppleLog_to_LogC3.cube"  // LogC4 ≈ LogC3 for viewfinder
        case .logC3:      return "AppleLog_to_LogC3.cube"
        case .log3G10:    return "AppleLog_to_Log3G10.cube"
        case .sLog3:      return "AppleLog_to_SLog3.cube"
        case .vLog:       return "AppleLog_to_VLog.cube"
        case .cineon:     return "AppleLog_to_Cineon.cube"
        case .cLog2:      return "AppleLog_to_CLog2.cube"
        case .bmFilmGen5: return "AppleLog_to_BMFilmGen5.cube"
        // Exact AppleLog→F-Log2 cube (AppleLog decode → scene-linear → F-Log2
        // encode). Live preview now matches the analytic still-path encode.
        case .fLog2:      return "AppleLog_to_FLog2.cube"
        }
    }

    /// Filename of the CameraLog → Cineon transform LUT in Resources/TransformLUTs/.
    /// Used as the intermediate step before applying a film print emulation LUT.
    /// Nil when the curve is already Cineon (no-op needed).
    var cineonTransformLUTName: String? {
        switch self {
        case .cineon:     return nil                      // already Cineon
        case .appleLog:   return "AppleLog_to_Cineon.cube"
        case .logC3,
             .logC4:      return "LogC3_to_Cineon.cube"
        case .log3G10:    return "Log3G10_to_Cineon.cube"
        case .sLog3:      return "SLog3_to_Cineon.cube"
        case .vLog:       return "VLog_to_Cineon.cube"
        case .cLog2:      return "CLog2_to_Cineon.cube"
        case .bmFilmGen5: return "BMFilmGen5_to_Cineon.cube"
        // F-Log2 → Cineon: route via LogC3 (no dedicated cube). Used only by the
        // print-emulation path; Fuji film-sim LUTs are look LUTs, not print stocks.
        case .fLog2:      return "LogC3_to_Cineon.cube"
        }
    }
}

// MARK: - Camera Color Profile

/// Associates a cinema camera ID with its native log curve and color space.
struct CameraColorProfile {
    let cameraID: String
    let logCurve: CameraLogCurve
    /// Short color gamut label (e.g. "ARRI Wide Gamut 4", "REDWideGamutRGB").
    let colorGamut: String

    /// True if this camera natively records in the log curve (not just a mode).
    let isLogNative: Bool
}

// MARK: - Camera Color Library

enum CameraColorLibrary {

    /// Returns the color profile for a given CinemaCamera ID.
    /// Falls back to LogC3 for unknown ARRI, S-Log3 for Sony, etc.
    static func profile(for cameraID: String) -> CameraColorProfile {
        return table[cameraID] ?? fallback(for: cameraID)
    }

    // MARK: - Lookup table (keyed by CinemaLibrary camera IDs)

    // IMPORTANT: keys here MUST match the `id` values in CinemaLibrary so every
    // camera gets an EXACT profile (the name-substring `fallback` is only a safety
    // net for typos / future additions, never the normal path).
    private static let table: [String: CameraColorProfile] = {
        var t: [String: CameraColorProfile] = [:]

        func add(_ ids: [String], _ curve: CameraLogCurve, _ gamut: String) {
            for id in ids {
                t[id] = CameraColorProfile(cameraID: id, logCurve: curve,
                                           colorGamut: gamut, isLogNative: true)
            }
        }

        // ── ARRI ──────────────────────────────────────────────────────────
        // ALEXA 35 records LogC4 / AWG4; every other ALEV body is LogC3 / AWG3.
        add(["alexa35"], .logC4, "ARRI Wide Gamut 4")
        add(["alexaminilf", "alexalf", "alexa65", "alexa265",
             "alexaclassic", "alexaplus", "alexam", "alexaxt", "alexaxtplus",
             "alexaxtm", "alexaxtstudio", "alexasxt", "alexasxtw", "alexasxtplus",
             "alexamini", "amira"],
            .logC3, "ARRI Wide Gamut 3")

        // ── RED (Log3G10 / REDWideGamutRGB) ────────────────────────────────
        add(["monstro", "red_vraptor_vv", "red_vraptor_xl",
             "red_komodo", "red_komodo_x"],
            .log3G10, "REDWideGamutRGB")

        // ── Panavision (DXL = RED sensors → Log3G10 / REDWideGamutRGB) ──────
        add(["pana_dxl2", "pana_dxl"], .log3G10, "REDWideGamutRGB")

        // ── Blackmagic (BM Film Gen5 / BM Wide Gamut Gen5) ─────────────────
        add(["ursa_cine_12k_lf", "ursa_mini_pro_12k", "bmpcc6k_g2",
             "bmpcc4k", "pyxis_6k", "bm_cc6k_ff"],
            .bmFilmGen5, "Blackmagic Wide Gamut Gen5")

        // ── Sony (S-Log3 / S-Gamut3.Cine) ─────────────────────────────────
        add(["venice2_8k", "venice2_6k", "burano", "fx9", "fx6",
             "sony_fx3", "sony_a7siii", "sony_a1"],
            .sLog3, "S-Gamut3.Cine")

        // ── Canon Cinema EOS + R5 C (C-Log2 / Cinema Gamut) ────────────────
        add(["eos_c70", "eos_c300_iii", "eos_c500_ii", "eos_r5c"],
            .cLog2, "Cinema Gamut")

        // ── Panasonic LUMIX (V-Log / V-Gamut) ──────────────────────────────
        add(["lumix_s1h", "lumix_gh7"], .vLog, "V-Gamut")

        // ── Z CAM (Z-Log2 ≈ S-Log3 family; use S-Log3 transform) ───────────
        add(["zcam_e2_s6", "zcam_e2_f6", "zcam_e2_f8"],
            .sLog3, "Z CAM Z-Gamut")

        // ── Kinefinity (KineLOG3 ≈ Log3G10 family; use Log3G10 transform) ───
        add(["kine_mavo_edge_8k", "kine_mavo_edge_6k"],
            .log3G10, "KineLOG3")

        // ── Fujifilm GFX ETERNA 55 (F-Log2 C / F-Gamut C) ──────────────────
        // Pairs with the bundled Fuji film-sim LUTs (Eterna, Velvia, …).
        add(["fuji_gfx_eterna55"], .fLog2, "F-Gamut C")

        return t
    }()

    private static func fallback(for cameraID: String) -> CameraColorProfile {
        let lower = cameraID.lowercased()
        if lower.contains("alexa") || lower.contains("arri") || lower.contains("amira") {
            return CameraColorProfile(cameraID: cameraID, logCurve: .logC3,
                                      colorGamut: "ARRI Wide Gamut 3", isLogNative: true)
        }
        if lower.contains("red") || lower.contains("komodo") || lower.contains("raptor") {
            return CameraColorProfile(cameraID: cameraID, logCurve: .log3G10,
                                      colorGamut: "REDWideGamutRGB", isLogNative: true)
        }
        if lower.contains("venice") || lower.contains("fx") || lower.contains("sony") {
            return CameraColorProfile(cameraID: cameraID, logCurve: .sLog3,
                                      colorGamut: "S-Gamut3.Cine", isLogNative: true)
        }
        if lower.contains("blackmagic") || lower.contains("pocket") || lower.contains("ursa") {
            return CameraColorProfile(cameraID: cameraID, logCurve: .bmFilmGen5,
                                      colorGamut: "BM Wide Gamut Gen5", isLogNative: true)
        }
        if lower.contains("canon") || lower.contains("eos") {
            return CameraColorProfile(cameraID: cameraID, logCurve: .cLog2,
                                      colorGamut: "Cinema Gamut", isLogNative: true)
        }
        if lower.contains("panasonic") || lower.contains("lumix") {
            return CameraColorProfile(cameraID: cameraID, logCurve: .vLog,
                                      colorGamut: "V-Gamut", isLogNative: true)
        }
        if lower.contains("fuji") || lower.contains("gfx") || lower.contains("eterna") {
            return CameraColorProfile(cameraID: cameraID, logCurve: .fLog2,
                                      colorGamut: "F-Gamut C", isLogNative: true)
        }
        // Unknown — treat as LogC3 (widely understood reference)
        return CameraColorProfile(cameraID: cameraID, logCurve: .logC3,
                                  colorGamut: "Unknown", isLogNative: false)
    }
}
