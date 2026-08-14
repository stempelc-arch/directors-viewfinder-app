//
//  FOVEngine.swift
//  DirectorsViewfinder
//
//  Calculates the field of view for a cinema camera + lens + recording format,
//  then derives the iPhone zoom factor needed to simulate that FOV.
//

import Foundation
import AVFoundation
import UIKit

// MARK: - Aspect Ratio

struct AspectRatio: Identifiable, Hashable, Equatable {
    let id: String
    let name: String
    let width: Double
    let height: Double

    var ratio: Double { width / height }

    /// Grouping label for display in the picker sheet.
    var category: String {
        switch id {
        case "1.00", "1.33", "1.37", "1.43": return "Academy & Square"
        case "1.66", "1.78", "1.85", "2.00": return "Flat"
        case "2.20", "2.35", "2.39", "2.40", "2.76": return "Scope & Anamorphic"
        default: return "Other"
        }
    }

    static let all: [AspectRatio] = [
        // Academy & Square
        AspectRatio(id: "1.00", name: "1.00:1  (Square)",           width: 1,    height: 1),
        AspectRatio(id: "1.33", name: "1.33:1  (4:3 Academy)",      width: 4,    height: 3),
        AspectRatio(id: "1.37", name: "1.37:1  (Academy)",          width: 1.37, height: 1),
        AspectRatio(id: "1.43", name: "1.43:1  (IMAX)",             width: 1.43, height: 1),
        // Flat
        AspectRatio(id: "1.66", name: "1.66:1  (European flat)",    width: 1.66, height: 1),
        AspectRatio(id: "1.78", name: "1.78:1  (16:9 HD)",          width: 16,   height: 9),
        AspectRatio(id: "1.85", name: "1.85:1  (US flat)",          width: 1.85, height: 1),
        AspectRatio(id: "2.00", name: "2.00:1  (Univisium)",        width: 2,    height: 1),
        // Scope & Anamorphic
        AspectRatio(id: "2.20", name: "2.20:1  (70mm)",             width: 2.2,  height: 1),
        AspectRatio(id: "2.35", name: "2.35:1  (Anamorphic)",       width: 2.35, height: 1),
        AspectRatio(id: "2.39", name: "2.39:1  (Scope / CinemaScope)", width: 2.39, height: 1),
        AspectRatio(id: "2.40", name: "2.40:1  (Scope / DCP)",      width: 2.40, height: 1),
        AspectRatio(id: "2.76", name: "2.76:1  (Ultra Panavision)", width: 2.76, height: 1),
    ]

    static let standard = all.first { $0.id == "1.85" }!
}

// MARK: - Recording Format

struct RecordingFormat: Identifiable, Hashable {
    let id: String
    let name: String
    /// Active sensor area width in mm used for this format.
    let activeWidthMM: Double
    /// Active sensor area height in mm used for this format.
    let activeHeightMM: Double
    /// Optional anamorphic squeeze factor (1.0 = spherical).
    let squeeze: Double

    var isAnamorphic: Bool { squeeze > 1.0 }
}

// MARK: - Cinema Camera Definition

struct CinemaCamera: Identifiable, Hashable {
    let id: String
    let manufacturer: String
    let name: String
    /// Full sensor width in mm (native).
    let fullSensorWidthMM: Double
    /// Full sensor height in mm (native).
    let fullSensorHeightMM: Double
    /// Available recording formats / windows.
    let formats: [RecordingFormat]

    var displayName: String { "\(manufacturer) \(name)" }

    /// The "native" full-frame format.
    var nativeFormat: RecordingFormat {
        formats.first { $0.id.hasSuffix("FF") || $0.id.hasSuffix("full") } ?? formats[0]
    }
}

// MARK: - Camera Library
//
// Sensor dimensions sourced from official manufacturer datasheets and spec sheets.
// Active area dimensions are used for FOV calculations — these represent the
// actual recording window, not the full sensor size.
//
// Sources:
//   ARRI: arri.com recording format sheets
//   RED:  red.com operation guides / docs.red.com
//   Blackmagic: blackmagicdesign.com tech specs
//   Sony: sony-cinematography.com / pro.sony
//   Canon: usa.canon.com Cinema EOS specs
//   Panavision: panavision.com (DXL2 = RED Monstro 8K VV, 40.96 × 21.60 mm)
//   RED extra: V-RAPTOR/XL 8K VV (40.96 × 21.60), KOMODO/KOMODO-X (27.03 × 14.26)
//   Z CAM / Kinefinity: z-cam.com, kinefinity.com spec sheets
//   Mirrorless hybrids: manufacturer + DPReview/B&H sensor dimensions

enum CinemaLibrary {

    static let all: [CinemaCamera] =
        arri + red + redExtra + panavision + blackmagic +
        sony + sonyHybrid + canon + panasonic + zcam + kinefinity + fujifilm

    // MARK: - ARRI
    // Sources: ARRI recording format posters, ALEXA 35 datasheet (arri.com)

    static let arri: [CinemaCamera] = [

        // ALEXA 35 — ALEV 4 sensor, 27.99 × 19.22 mm
        // 9 sensor modes / 15 recording formats per ARRI spec sheet
        CinemaCamera(
            id: "alexa35", manufacturer: "ARRI", name: "ALEXA 35",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 19.22,
            formats: [
                RecordingFormat(id: "a35_og",       name: "4.6K 3:2 Open Gate",  activeWidthMM: 27.99, activeHeightMM: 19.22, squeeze: 1.0),
                RecordingFormat(id: "a35_169",      name: "4.6K 16:9",           activeWidthMM: 27.99, activeHeightMM: 15.74, squeeze: 1.0),
                RecordingFormat(id: "a35_4k_169",   name: "4K 16:9",             activeWidthMM: 24.89, activeHeightMM: 14.00, squeeze: 1.0),
                RecordingFormat(id: "a35_4k_21",    name: "4K 2:1",              activeWidthMM: 24.89, activeHeightMM: 12.45, squeeze: 1.0),
                RecordingFormat(id: "a35_33k_65",   name: "3.3K 6:5 Ana",        activeWidthMM: 20.22, activeHeightMM: 16.95, squeeze: 1.0),
                RecordingFormat(id: "a35_3k_11",    name: "3K 1:1",              activeWidthMM: 18.70, activeHeightMM: 18.70, squeeze: 1.0),
                RecordingFormat(id: "a35_27k_89",   name: "2.7K 8:9",            activeWidthMM: 16.70, activeHeightMM: 18.70, squeeze: 1.0),
                RecordingFormat(id: "a35_2k_s16",   name: "2K Super16",          activeWidthMM: 12.44, activeHeightMM:  7.00, squeeze: 1.0),
                // Anamorphic de-squeeze modes
                RecordingFormat(id: "a35_ana13_og", name: "4.6K 16:9 Ana 1.3×",   activeWidthMM: 27.99, activeHeightMM: 15.74, squeeze: 1.3),
                RecordingFormat(id: "a35_ana13_4k", name: "4K Ana 1.3×",         activeWidthMM: 24.89, activeHeightMM: 14.00, squeeze: 1.3),
                RecordingFormat(id: "a35_ana2x",    name: "3.3K Ana 2×",         activeWidthMM: 20.22, activeHeightMM: 16.95, squeeze: 2.0),
            ]
        ),

        // ALEXA Mini LF — A2X sensor (two ALEV III), 36.70 × 25.54 mm
        CinemaCamera(
            id: "alexaminilf", manufacturer: "ARRI", name: "ALEXA Mini LF",
            fullSensorWidthMM: 36.70, fullSensorHeightMM: 25.54,
            formats: [
                RecordingFormat(id: "amlf_og",      name: "4.5K LF Open Gate",   activeWidthMM: 36.70, activeHeightMM: 25.54, squeeze: 1.0),
                RecordingFormat(id: "amlf_4k_lf",   name: "4K LF 16:9",          activeWidthMM: 36.70, activeHeightMM: 20.63, squeeze: 1.0),
                RecordingFormat(id: "amlf_s35_4k",  name: "4K S35",              activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
                RecordingFormat(id: "amlf_s35_3k",  name: "3K S35 3:2",          activeWidthMM: 23.76, activeHeightMM: 15.84, squeeze: 1.0),
                RecordingFormat(id: "amlf_s16",     name: "2K Super16",          activeWidthMM: 14.94, activeHeightMM:  8.44, squeeze: 1.0),
                RecordingFormat(id: "amlf_ana13_lf", name: "LF Ana 1.3×",        activeWidthMM: 36.70, activeHeightMM: 20.63, squeeze: 1.3),
                RecordingFormat(id: "amlf_ana13_s35", name: "S35 Ana 1.3×",      activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.3),
                RecordingFormat(id: "amlf_ana2x",   name: "LF Ana 2× (6:5)",    activeWidthMM: 30.65, activeHeightMM: 25.54, squeeze: 2.0),
            ]
        ),

        // ALEXA LF — A2X sensor, same sensor as Mini LF
        CinemaCamera(
            id: "alexalf", manufacturer: "ARRI", name: "ALEXA LF",
            fullSensorWidthMM: 36.70, fullSensorHeightMM: 25.54,
            formats: [
                RecordingFormat(id: "alf_og",       name: "4.5K LF Open Gate",   activeWidthMM: 36.70, activeHeightMM: 25.54, squeeze: 1.0),
                RecordingFormat(id: "alf_4k_lf",    name: "4K LF 16:9",          activeWidthMM: 36.70, activeHeightMM: 20.63, squeeze: 1.0),
                RecordingFormat(id: "alf_s35",      name: "4K S35",              activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
                RecordingFormat(id: "alf_ana13",    name: "LF Ana 1.3×",         activeWidthMM: 36.70, activeHeightMM: 20.63, squeeze: 1.3),
                RecordingFormat(id: "alf_ana2x",    name: "LF Ana 2× (6:5)",         activeWidthMM: 30.65, activeHeightMM: 25.54, squeeze: 2.0),
            ]
        ),

        // ALEXA 65 — A3X sensor (three ALEV III), 54.12 × 25.59 mm
        CinemaCamera(
            id: "alexa65", manufacturer: "ARRI", name: "ALEXA 65",
            fullSensorWidthMM: 54.12, fullSensorHeightMM: 25.59,
            formats: [
                RecordingFormat(id: "a65_og",       name: "Open Gate 65mm",      activeWidthMM: 54.12, activeHeightMM: 25.59, squeeze: 1.0),
                RecordingFormat(id: "a65_6k_169",   name: "6K 16:9",             activeWidthMM: 45.43, activeHeightMM: 25.55, squeeze: 1.0),
                RecordingFormat(id: "a65_5k_ana",   name: "5K Anamorphic",       activeWidthMM: 40.69, activeHeightMM: 25.59, squeeze: 1.0),
                RecordingFormat(id: "a65_s35",      name: "S35 Crop",            activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
                RecordingFormat(id: "a65_s16",      name: "S16 Crop",            activeWidthMM: 12.44, activeHeightMM:  9.35, squeeze: 1.0),
            ]
        ),

        // ALEXA 265 — 65mm sensor based on ALEXA 35 body, announced Dec 2024
        CinemaCamera(
            id: "alexa265", manufacturer: "ARRI", name: "ALEXA 265",
            fullSensorWidthMM: 54.12, fullSensorHeightMM: 25.59,
            formats: [
                RecordingFormat(id: "a265_og",      name: "Open Gate 65mm",      activeWidthMM: 54.12, activeHeightMM: 25.59, squeeze: 1.0),
                RecordingFormat(id: "a265_6k_169",  name: "6K 16:9",             activeWidthMM: 45.43, activeHeightMM: 25.55, squeeze: 1.0),
                RecordingFormat(id: "a265_s35",     name: "S35 Crop",            activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
            ]
        ),

        // ── ALEV III family (ALEXA Classic / Plus / M / XT / SXT / Mini / AMIRA) ──
        // All share the ALEV III sensor: 27.99 × 18.17 mm Open Gate (4:3 mode)
        // S35 modes use 26.40 × 14.85 mm (16:9), 23.76 × 17.82 mm (4:3 S35)
        // Source: ARRI ALEXA format documentation, tech specs arri.com

        // ALEXA Classic — first-generation ALEV III body (2010)
        CinemaCamera(
            id: "alexaclassic", manufacturer: "ARRI", name: "ALEXA Classic",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 18.17,
            formats: [
                RecordingFormat(id: "ac_og",        name: "Open Gate 4:3",       activeWidthMM: 27.99, activeHeightMM: 18.17, squeeze: 1.0),
                RecordingFormat(id: "ac_s35_169",   name: "S35 16:9 2.8K",       activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.0),
                RecordingFormat(id: "ac_s35_43",    name: "S35 4:3 2.8K",        activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 1.0),
                RecordingFormat(id: "ac_s16",       name: "S16 Crop",            activeWidthMM: 14.94, activeHeightMM:  8.44, squeeze: 1.0),
                RecordingFormat(id: "ac_ana2x",     name: "4:3 Ana 2×",          activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 2.0),
            ]
        ),

        // ALEXA Plus — Classic with wireless follow focus / lens data (2011)
        CinemaCamera(
            id: "alexaplus", manufacturer: "ARRI", name: "ALEXA Plus",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 18.17,
            formats: [
                RecordingFormat(id: "aplus_og",     name: "Open Gate 4:3",       activeWidthMM: 27.99, activeHeightMM: 18.17, squeeze: 1.0),
                RecordingFormat(id: "aplus_s35_169", name: "S35 16:9 2.8K",      activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.0),
                RecordingFormat(id: "aplus_s35_43",  name: "S35 4:3 2.8K",       activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 1.0),
                RecordingFormat(id: "aplus_s16",    name: "S16 Crop",            activeWidthMM: 14.94, activeHeightMM:  8.44, squeeze: 1.0),
                RecordingFormat(id: "aplus_ana2x",  name: "4:3 Ana 2×",          activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 2.0),
            ]
        ),

        // ALEXA M — detachable sensor head for special rigs (2012)
        CinemaCamera(
            id: "alexam", manufacturer: "ARRI", name: "ALEXA M",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 18.17,
            formats: [
                RecordingFormat(id: "am_og",        name: "Open Gate 4:3",       activeWidthMM: 27.99, activeHeightMM: 18.17, squeeze: 1.0),
                RecordingFormat(id: "am_s35_169",   name: "S35 16:9 2.8K",       activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.0),
                RecordingFormat(id: "am_s35_43",    name: "S35 4:3 2.8K",        activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 1.0),
                RecordingFormat(id: "am_s16",       name: "S16 Crop",            activeWidthMM: 14.94, activeHeightMM:  8.44, squeeze: 1.0),
                RecordingFormat(id: "am_ana2x",     name: "4:3 Ana 2×",          activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 2.0),
            ]
        ),

        // ALEXA XT — updated ALEV III with ARRIRAW up to 2.8K Open Gate (2013)
        CinemaCamera(
            id: "alexaxt", manufacturer: "ARRI", name: "ALEXA XT",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 18.17,
            formats: [
                RecordingFormat(id: "axt_og",       name: "Open Gate 4:3 2.8K",  activeWidthMM: 27.99, activeHeightMM: 18.17, squeeze: 1.0),
                RecordingFormat(id: "axt_s35_169",  name: "S35 16:9 2.8K",       activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.0),
                RecordingFormat(id: "axt_s35_43",   name: "S35 4:3 2.8K",        activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 1.0),
                RecordingFormat(id: "axt_s16",      name: "S16 Crop",            activeWidthMM: 14.94, activeHeightMM:  8.44, squeeze: 1.0),
                RecordingFormat(id: "axt_ana2x",    name: "4:3 Ana 2×",          activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 2.0),
                RecordingFormat(id: "axt_ana13",    name: "S35 Ana 1.3×",        activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.3),
            ]
        ),

        // ALEXA XT Plus — XT with wireless/LDS, built-in NDs (2013)
        CinemaCamera(
            id: "alexaxtplus", manufacturer: "ARRI", name: "ALEXA XT Plus",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 18.17,
            formats: [
                RecordingFormat(id: "axtp_og",      name: "Open Gate 4:3 2.8K",  activeWidthMM: 27.99, activeHeightMM: 18.17, squeeze: 1.0),
                RecordingFormat(id: "axtp_s35_169", name: "S35 16:9 2.8K",       activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.0),
                RecordingFormat(id: "axtp_s35_43",  name: "S35 4:3 2.8K",        activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 1.0),
                RecordingFormat(id: "axtp_s16",     name: "S16 Crop",            activeWidthMM: 14.94, activeHeightMM:  8.44, squeeze: 1.0),
                RecordingFormat(id: "axtp_ana2x",   name: "4:3 Ana 2×",          activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 2.0),
                RecordingFormat(id: "axtp_ana13",   name: "S35 Ana 1.3×",        activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.3),
            ]
        ),

        // ALEXA XT M — XT with detachable sensor head (2013)
        CinemaCamera(
            id: "alexaxtm", manufacturer: "ARRI", name: "ALEXA XT M",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 18.17,
            formats: [
                RecordingFormat(id: "axtm_og",      name: "Open Gate 4:3 2.8K",  activeWidthMM: 27.99, activeHeightMM: 18.17, squeeze: 1.0),
                RecordingFormat(id: "axtm_s35_169", name: "S35 16:9 2.8K",       activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.0),
                RecordingFormat(id: "axtm_s35_43",  name: "S35 4:3 2.8K",        activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 1.0),
                RecordingFormat(id: "axtm_ana2x",   name: "4:3 Ana 2×",          activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 2.0),
            ]
        ),

        // ALEXA XT Studio — XT with optical viewfinder, matte box, follow focus (2013)
        CinemaCamera(
            id: "alexaxtstudio", manufacturer: "ARRI", name: "ALEXA XT Studio",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 18.17,
            formats: [
                RecordingFormat(id: "axts_og",      name: "Open Gate 4:3 2.8K",  activeWidthMM: 27.99, activeHeightMM: 18.17, squeeze: 1.0),
                RecordingFormat(id: "axts_s35_169", name: "S35 16:9 2.8K",       activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.0),
                RecordingFormat(id: "axts_s35_43",  name: "S35 4:3 2.8K",        activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 1.0),
                RecordingFormat(id: "axts_s16",     name: "S16 Crop",            activeWidthMM: 14.94, activeHeightMM:  8.44, squeeze: 1.0),
                RecordingFormat(id: "axts_ana2x",   name: "4:3 Ana 2×",          activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 2.0),
                RecordingFormat(id: "axts_ana13",   name: "S35 Ana 1.3×",        activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.3),
            ]
        ),

        // ALEXA SXT — updated ALEV III with 4:3 2.8K ARRIRAW, ProRes 4K UHD (2016)
        CinemaCamera(
            id: "alexasxt", manufacturer: "ARRI", name: "ALEXA SXT",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 18.17,
            formats: [
                RecordingFormat(id: "asxt_og",      name: "Open Gate 4:3 2.8K",  activeWidthMM: 27.99, activeHeightMM: 18.17, squeeze: 1.0),
                RecordingFormat(id: "asxt_4k_169",  name: "4K UHD 16:9",         activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.0),
                RecordingFormat(id: "asxt_s35_43",  name: "S35 4:3 2.8K",        activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 1.0),
                RecordingFormat(id: "asxt_s16",     name: "S16 Crop",            activeWidthMM: 14.94, activeHeightMM:  8.44, squeeze: 1.0),
                RecordingFormat(id: "asxt_ana2x",   name: "4:3 Ana 2×",          activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 2.0),
                RecordingFormat(id: "asxt_ana13",   name: "S35 Ana 1.3×",        activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.3),
            ]
        ),

        // ALEXA SXT W — SXT with integrated wireless (2016)
        CinemaCamera(
            id: "alexasxtw", manufacturer: "ARRI", name: "ALEXA SXT W",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 18.17,
            formats: [
                RecordingFormat(id: "asxtw_og",     name: "Open Gate 4:3 2.8K",  activeWidthMM: 27.99, activeHeightMM: 18.17, squeeze: 1.0),
                RecordingFormat(id: "asxtw_4k_169", name: "4K UHD 16:9",         activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.0),
                RecordingFormat(id: "asxtw_s35_43", name: "S35 4:3 2.8K",        activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 1.0),
                RecordingFormat(id: "asxtw_s16",    name: "S16 Crop",            activeWidthMM: 14.94, activeHeightMM:  8.44, squeeze: 1.0),
                RecordingFormat(id: "asxtw_ana2x",  name: "4:3 Ana 2×",          activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 2.0),
                RecordingFormat(id: "asxtw_ana13",  name: "S35 Ana 1.3×",        activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.3),
            ]
        ),

        // ALEXA SXT Plus — SXT with built-in NDs and LDS (2016)
        CinemaCamera(
            id: "alexasxtplus", manufacturer: "ARRI", name: "ALEXA SXT Plus",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 18.17,
            formats: [
                RecordingFormat(id: "asxtp_og",     name: "Open Gate 4:3 2.8K",  activeWidthMM: 27.99, activeHeightMM: 18.17, squeeze: 1.0),
                RecordingFormat(id: "asxtp_4k_169", name: "4K UHD 16:9",         activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.0),
                RecordingFormat(id: "asxtp_s35_43", name: "S35 4:3 2.8K",        activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 1.0),
                RecordingFormat(id: "asxtp_s16",    name: "S16 Crop",            activeWidthMM: 14.94, activeHeightMM:  8.44, squeeze: 1.0),
                RecordingFormat(id: "asxtp_ana2x",  name: "4:3 Ana 2×",          activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 2.0),
                RecordingFormat(id: "asxtp_ana13",  name: "S35 Ana 1.3×",        activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.3),
            ]
        ),

        // ALEXA Mini — compact ALEV III body, EF + PL (2015)
        CinemaCamera(
            id: "alexamini", manufacturer: "ARRI", name: "ALEXA Mini",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 18.17,
            formats: [
                RecordingFormat(id: "amini_og",     name: "Open Gate 4:3 2.8K",  activeWidthMM: 27.99, activeHeightMM: 18.17, squeeze: 1.0),
                RecordingFormat(id: "amini_4k_169", name: "4K UHD 16:9",         activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.0),
                RecordingFormat(id: "amini_s35_43", name: "S35 4:3 2.8K",        activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 1.0),
                RecordingFormat(id: "amini_s16",    name: "S16 Crop",            activeWidthMM: 14.94, activeHeightMM:  8.44, squeeze: 1.0),
                RecordingFormat(id: "amini_ana2x",  name: "4:3 Ana 2×",          activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 2.0),
                RecordingFormat(id: "amini_ana13",  name: "S35 Ana 1.3×",        activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.3),
            ]
        ),

        // AMIRA — ALEV III broadcast/doc body with ProRes internal (2014)
        CinemaCamera(
            id: "amira", manufacturer: "ARRI", name: "AMIRA",
            fullSensorWidthMM: 27.99, fullSensorHeightMM: 18.17,
            formats: [
                RecordingFormat(id: "amira_og",     name: "Open Gate 4:3 2.8K",  activeWidthMM: 27.99, activeHeightMM: 18.17, squeeze: 1.0),
                RecordingFormat(id: "amira_uhd",    name: "4K UHD 16:9",         activeWidthMM: 26.40, activeHeightMM: 14.85, squeeze: 1.0),
                RecordingFormat(id: "amira_s35_43", name: "S35 4:3 2.8K",        activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 1.0),
                RecordingFormat(id: "amira_2k_169", name: "2K 16:9",             activeWidthMM: 20.89, activeHeightMM: 11.75, squeeze: 1.0),
                RecordingFormat(id: "amira_s16",    name: "S16 Crop",            activeWidthMM: 14.94, activeHeightMM:  8.44, squeeze: 1.0),
                RecordingFormat(id: "amira_ana2x",  name: "4:3 Ana 2×",          activeWidthMM: 23.76, activeHeightMM: 17.82, squeeze: 2.0),
            ]
        ),
    ]

    // MARK: - RED
    // Sources: docs.red.com operation guides, RED tech specs

    static let red: [CinemaCamera] = [

        // V-RAPTOR [X] 8K VV — 40.96 × 21.60 mm Vista Vision sensor
        // Global shutter variant of V-RAPTOR; same sensor dimensions
        CinemaCamera(
            id: "v-raptor-x", manufacturer: "RED", name: "V-RAPTOR [X] 8K VV",
            fullSensorWidthMM: 40.96, fullSensorHeightMM: 21.60,
            formats: [
                RecordingFormat(id: "vrx_8k_vv",    name: "8K VV 17:9",          activeWidthMM: 40.96, activeHeightMM: 21.60, squeeze: 1.0),
                RecordingFormat(id: "vrx_8k_21",    name: "8K VV 2:1",           activeWidthMM: 40.96, activeHeightMM: 20.48, squeeze: 1.0),
                RecordingFormat(id: "vrx_8k_24",    name: "8K VV 2.4:1",         activeWidthMM: 40.96, activeHeightMM: 17.07, squeeze: 1.0),
                RecordingFormat(id: "vrx_6k_s35",   name: "6K S35 17:9",         activeWidthMM: 30.72, activeHeightMM: 16.21, squeeze: 1.0),
                RecordingFormat(id: "vrx_4k_vv",    name: "4K VV 17:9",          activeWidthMM: 40.96, activeHeightMM: 21.60, squeeze: 1.0),
                RecordingFormat(id: "vrx_2k_vv",    name: "2K VV 17:9",          activeWidthMM: 40.96, activeHeightMM: 21.60, squeeze: 1.0),
                // Anamorphic (VV sensor, de-squeezed)
                RecordingFormat(id: "vrx_ana2x",    name: "8K VV Ana 2×",        activeWidthMM: 24.58, activeHeightMM: 20.48, squeeze: 2.0),
                RecordingFormat(id: "vrx_ana18",    name: "8K VV Ana 1.8×",      activeWidthMM: 28.80, activeHeightMM: 21.60, squeeze: 1.8),
                RecordingFormat(id: "vrx_ana13",    name: "6K S35 Ana 1.3×",     activeWidthMM: 30.72, activeHeightMM: 16.21, squeeze: 1.3),
            ]
        ),

        // KOMODO-X 6K — 27.03 × 14.26 mm Super35 global shutter sensor
        CinemaCamera(
            id: "komodo-x", manufacturer: "RED", name: "KOMODO-X 6K",
            fullSensorWidthMM: 27.03, fullSensorHeightMM: 14.26,
            formats: [
                RecordingFormat(id: "komx_6k_179",  name: "6K S35 17:9",         activeWidthMM: 27.03, activeHeightMM: 14.26, squeeze: 1.0),
                RecordingFormat(id: "komx_6k_21",   name: "6K 2:1",              activeWidthMM: 27.03, activeHeightMM: 13.52, squeeze: 1.0),
                RecordingFormat(id: "komx_6k_24",   name: "6K 2.4:1",            activeWidthMM: 27.03, activeHeightMM: 11.26, squeeze: 1.0),
                RecordingFormat(id: "komx_4k_179",  name: "4K 17:9",             activeWidthMM: 18.02, activeHeightMM:  9.51, squeeze: 1.0),
                RecordingFormat(id: "komx_2k_179",  name: "2K 17:9",             activeWidthMM:  9.01, activeHeightMM:  4.75, squeeze: 1.0),
                RecordingFormat(id: "komx_ana2x",   name: "6K Ana 2×",           activeWidthMM: 17.11, activeHeightMM: 14.26, squeeze: 2.0),
                RecordingFormat(id: "komx_ana18",   name: "6K Ana 1.8×",         activeWidthMM: 19.01, activeHeightMM: 14.26, squeeze: 1.8),
            ]
        ),

        // KOMODO 6K — 27.03 × 14.26 mm Super35 rolling shutter
        CinemaCamera(
            id: "komodo-6k", manufacturer: "RED", name: "KOMODO 6K",
            fullSensorWidthMM: 27.03, fullSensorHeightMM: 14.26,
            formats: [
                RecordingFormat(id: "kom_6k_179",   name: "6K S35 17:9",         activeWidthMM: 27.03, activeHeightMM: 14.26, squeeze: 1.0),
                RecordingFormat(id: "kom_6k_21",    name: "6K 2:1",              activeWidthMM: 27.03, activeHeightMM: 13.52, squeeze: 1.0),
                RecordingFormat(id: "kom_4k_dci",   name: "4K DCI",              activeWidthMM: 18.02, activeHeightMM:  9.51, squeeze: 1.0),
                RecordingFormat(id: "kom_2k",       name: "2K",                  activeWidthMM:  9.01, activeHeightMM:  4.75, squeeze: 1.0),
                RecordingFormat(id: "kom_ana2x",    name: "6K Ana 2×",           activeWidthMM: 17.11, activeHeightMM: 14.26, squeeze: 2.0),
            ]
        ),

        // DSMC3 MONSTRO 8K VV — 40.96 × 21.60 mm Vista Vision
        CinemaCamera(
            id: "monstro", manufacturer: "RED", name: "MONSTRO 8K VV",
            fullSensorWidthMM: 40.96, fullSensorHeightMM: 21.60,
            formats: [
                RecordingFormat(id: "mon_8k_vv",    name: "8K VV 17:9",          activeWidthMM: 40.96, activeHeightMM: 21.60, squeeze: 1.0),
                RecordingFormat(id: "mon_8k_21",    name: "8K VV 2:1",           activeWidthMM: 40.96, activeHeightMM: 20.48, squeeze: 1.0),
                RecordingFormat(id: "mon_8k_24",    name: "8K VV 2.4:1",         activeWidthMM: 40.96, activeHeightMM: 17.07, squeeze: 1.0),
                RecordingFormat(id: "mon_6k_s35",   name: "6K S35",              activeWidthMM: 30.72, activeHeightMM: 16.21, squeeze: 1.0),
                RecordingFormat(id: "mon_4k",       name: "4K VV",               activeWidthMM: 40.96, activeHeightMM: 21.60, squeeze: 1.0),
                RecordingFormat(id: "mon_ana2x",    name: "8K VV Ana 2×",        activeWidthMM: 24.58, activeHeightMM: 20.48, squeeze: 2.0),
            ]
        ),
    ]

    // MARK: - Blackmagic
    // Sources: blackmagicdesign.com/products tech specs pages

    static let blackmagic: [CinemaCamera] = [

        // URSA Cine 12K LF — 36.0 × 24.0 mm Large Format RGBW sensor
        CinemaCamera(
            id: "ursa_cine_12k_lf", manufacturer: "Blackmagic", name: "URSA Cine 12K LF",
            fullSensorWidthMM: 36.00, fullSensorHeightMM: 24.00,
            formats: [
                RecordingFormat(id: "uc12lf_og",    name: "12K LF Open Gate 3:2", activeWidthMM: 36.00, activeHeightMM: 24.00, squeeze: 1.0),
                RecordingFormat(id: "uc12lf_169",   name: "12K LF 16:9",          activeWidthMM: 36.00, activeHeightMM: 20.25, squeeze: 1.0),
                RecordingFormat(id: "uc12lf_179",   name: "12K LF 17:9",          activeWidthMM: 36.00, activeHeightMM: 19.06, squeeze: 1.0),
                RecordingFormat(id: "uc12lf_24",    name: "12K LF 2.4:1",         activeWidthMM: 36.00, activeHeightMM: 15.00, squeeze: 1.0),
                RecordingFormat(id: "uc12lf_65",    name: "12K LF 6:5",           activeWidthMM: 28.44, activeHeightMM: 23.70, squeeze: 1.0),
                RecordingFormat(id: "uc12lf_s35",   name: "8K S35 16:9",          activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
                RecordingFormat(id: "uc12lf_ana2x", name: "LF Ana 2×",            activeWidthMM: 28.44, activeHeightMM: 23.70, squeeze: 2.0),
            ]
        ),

        // URSA Mini Pro 12K — 27.03 × 14.25 mm Super35
        CinemaCamera(
            id: "ursa_mini_pro_12k", manufacturer: "Blackmagic", name: "URSA Mini Pro 12K",
            fullSensorWidthMM: 27.03, fullSensorHeightMM: 14.25,
            formats: [
                RecordingFormat(id: "ump12k_full",  name: "12K 17:9 Full",       activeWidthMM: 27.03, activeHeightMM: 14.25, squeeze: 1.0),
                RecordingFormat(id: "ump12k_24",    name: "12K 2.4:1",           activeWidthMM: 27.03, activeHeightMM: 11.26, squeeze: 1.0),
                RecordingFormat(id: "ump12k_8k",    name: "8K DCI Full",         activeWidthMM: 27.03, activeHeightMM: 14.25, squeeze: 1.0),
                RecordingFormat(id: "ump12k_6k",    name: "6K 2.4:1",            activeWidthMM: 27.03, activeHeightMM: 11.26, squeeze: 1.0),
                RecordingFormat(id: "ump12k_4k",    name: "4K DCI Full",         activeWidthMM: 27.03, activeHeightMM: 14.25, squeeze: 1.0),
                RecordingFormat(id: "ump12k_s16",   name: "4K Super16",          activeWidthMM: 12.80, activeHeightMM:  9.60, squeeze: 1.0),
                RecordingFormat(id: "ump12k_ana",   name: "12K Ana 2×",          activeWidthMM: 17.10, activeHeightMM: 14.25, squeeze: 2.0),
            ]
        ),

        // Pocket Cinema Camera 6K G2 — 23.10 × 12.99 mm Super35
        // Active sensor: 6144 × 3456 native, same physical size as BMPCC 6K Pro
        CinemaCamera(
            id: "bmpcc6k_g2", manufacturer: "Blackmagic", name: "Pocket Cinema 6K G2",
            fullSensorWidthMM: 23.10, fullSensorHeightMM: 12.99,
            formats: [
                RecordingFormat(id: "p6kg2_6k",     name: "6K Full 17:9",        activeWidthMM: 23.10, activeHeightMM: 12.99, squeeze: 1.0),
                RecordingFormat(id: "p6kg2_6k_24",  name: "6K 2.4:1",            activeWidthMM: 23.10, activeHeightMM:  9.63, squeeze: 1.0),
                RecordingFormat(id: "p6kg2_4k_dci", name: "4K DCI",              activeWidthMM: 15.35, activeHeightMM:  8.17, squeeze: 1.0),
                RecordingFormat(id: "p6kg2_4k_hd",  name: "4K UHD 16:9",         activeWidthMM: 14.40, activeHeightMM:  8.10, squeeze: 1.0),
                RecordingFormat(id: "p6kg2_hd",     name: "HD 16:9",             activeWidthMM: 11.52, activeHeightMM:  6.48, squeeze: 1.0),
                RecordingFormat(id: "p6kg2_ana2x",  name: "6K Ana 2×",           activeWidthMM: 15.59, activeHeightMM: 12.99, squeeze: 2.0),
            ]
        ),

        // Pocket Cinema Camera 4K — 18.96 × 10.00 mm MFT sensor
        CinemaCamera(
            id: "bmpcc4k", manufacturer: "Blackmagic", name: "Pocket Cinema 4K",
            fullSensorWidthMM: 18.96, fullSensorHeightMM: 10.00,
            formats: [
                RecordingFormat(id: "p4k_4k_dci",   name: "4K DCI Full",         activeWidthMM: 18.96, activeHeightMM: 10.00, squeeze: 1.0),
                RecordingFormat(id: "p4k_4k_uhd",   name: "4K UHD 16:9",         activeWidthMM: 17.93, activeHeightMM: 10.08, squeeze: 1.0),
                RecordingFormat(id: "p4k_hd",       name: "HD 16:9",             activeWidthMM: 14.32, activeHeightMM:  8.06, squeeze: 1.0),
                RecordingFormat(id: "p4k_ana2x",    name: "4K Ana 2×",           activeWidthMM: 12.00, activeHeightMM: 10.00, squeeze: 2.0),
            ]
        ),

        // Pyxis 6K — same sensor as BMPCC 6K G2, different form factor
        CinemaCamera(
            id: "pyxis_6k", manufacturer: "Blackmagic", name: "Pyxis 6K",
            fullSensorWidthMM: 23.10, fullSensorHeightMM: 12.99,
            formats: [
                RecordingFormat(id: "pyx_6k",       name: "6K Full 17:9",        activeWidthMM: 23.10, activeHeightMM: 12.99, squeeze: 1.0),
                RecordingFormat(id: "pyx_6k_24",    name: "6K 2.4:1",            activeWidthMM: 23.10, activeHeightMM:  9.63, squeeze: 1.0),
                RecordingFormat(id: "pyx_4k_dci",   name: "4K DCI",              activeWidthMM: 15.35, activeHeightMM:  8.17, squeeze: 1.0),
                RecordingFormat(id: "pyx_4k_hd",    name: "4K UHD",              activeWidthMM: 14.40, activeHeightMM:  8.10, squeeze: 1.0),
                RecordingFormat(id: "pyx_ana2x",    name: "6K Ana 2×",           activeWidthMM: 15.59, activeHeightMM: 12.99, squeeze: 2.0),
            ]
        ),

        // Cinema Camera 6K Full Frame — 35.84 × 23.90 mm full frame
        // Corrected from prior entry; BMD spec: 36mm equiv full frame
        CinemaCamera(
            id: "bm_cc6k_ff", manufacturer: "Blackmagic", name: "Cinema Camera 6K FF",
            fullSensorWidthMM: 35.84, fullSensorHeightMM: 23.90,
            formats: [
                RecordingFormat(id: "cc6kff_6k",    name: "6K FF 3:2",           activeWidthMM: 35.84, activeHeightMM: 23.90, squeeze: 1.0),
                RecordingFormat(id: "cc6kff_6k_24", name: "6K FF 2.4:1",         activeWidthMM: 35.84, activeHeightMM: 14.93, squeeze: 1.0),
                RecordingFormat(id: "cc6kff_s35",   name: "6K S35 17:9",         activeWidthMM: 23.10, activeHeightMM: 12.99, squeeze: 1.0),
                RecordingFormat(id: "cc6kff_4k",    name: "4K FF 16:9",          activeWidthMM: 35.84, activeHeightMM: 20.16, squeeze: 1.0),
                RecordingFormat(id: "cc6kff_ana2x", name: "6K FF Ana 2×",        activeWidthMM: 28.68, activeHeightMM: 23.90, squeeze: 2.0),
            ]
        ),
    ]

    // MARK: - Sony
    // Sources: pro.sony, sony-cinematography.com spec sheets

    static let sony: [CinemaCamera] = [

        // VENICE 2 8.6K — 36.3 × 24.0 mm full frame (BSI CMOS)
        // Dual 8K and 6K sensor options; this entry covers the 8.6K body
        CinemaCamera(
            id: "venice2_8k", manufacturer: "Sony", name: "VENICE 2 8.6K",
            fullSensorWidthMM: 36.30, fullSensorHeightMM: 24.00,
            formats: [
                RecordingFormat(id: "ven2_ff_24",   name: "FF 8.6K 3:2",         activeWidthMM: 36.30, activeHeightMM: 24.00, squeeze: 1.0),
                RecordingFormat(id: "ven2_ff_239",  name: "FF 8.6K 2.39:1",      activeWidthMM: 36.30, activeHeightMM: 15.19, squeeze: 1.0),
                RecordingFormat(id: "ven2_ff_169",  name: "FF 8.6K 16:9",        activeWidthMM: 36.30, activeHeightMM: 20.42, squeeze: 1.0),
                RecordingFormat(id: "ven2_s35_58k", name: "S35 5.8K 17:9",       activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
                RecordingFormat(id: "ven2_s35_4k",  name: "S35 4K 17:9",         activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
                // Anamorphic modes
                RecordingFormat(id: "ven2_ana13_ff", name: "FF Ana 1.3× (16:9)",    activeWidthMM: 36.30, activeHeightMM: 20.42, squeeze: 1.3),
                RecordingFormat(id: "ven2_ana18_ff", name: "FF Ana 1.8× (4:3)",    activeWidthMM: 32.00, activeHeightMM: 24.00, squeeze: 1.8),
                RecordingFormat(id: "ven2_ana2x_s35", name: "S35 Ana 2× Full",   activeWidthMM: 15.95, activeHeightMM: 13.37, squeeze: 2.0),
            ]
        ),

        // VENICE 2 6K — 24.0 × 16.0 mm (Super35 equivalent) sensor variant
        CinemaCamera(
            id: "venice2_6k", manufacturer: "Sony", name: "VENICE 2 6K",
            fullSensorWidthMM: 24.00, fullSensorHeightMM: 16.00,
            formats: [
                RecordingFormat(id: "ven2_6k_og",   name: "6K Full 3:2",         activeWidthMM: 24.00, activeHeightMM: 16.00, squeeze: 1.0),
                RecordingFormat(id: "ven2_6k_169",  name: "6K 16:9",             activeWidthMM: 24.00, activeHeightMM: 13.50, squeeze: 1.0),
                RecordingFormat(id: "ven2_6k_24",   name: "6K 2.4:1",            activeWidthMM: 24.00, activeHeightMM: 10.00, squeeze: 1.0),
                RecordingFormat(id: "ven2_6k_ana2x", name: "S35 Ana 2×",          activeWidthMM: 15.95, activeHeightMM: 13.37, squeeze: 2.0),
            ]
        ),

        // BURANO — 8.6K full frame (same 36.3 × 24.0 mm sensor as VENICE 2 8K)
        CinemaCamera(
            id: "burano", manufacturer: "Sony", name: "BURANO",
            fullSensorWidthMM: 36.30, fullSensorHeightMM: 24.00,
            formats: [
                RecordingFormat(id: "bur_ff_8k",    name: "FF 8K 17:9",          activeWidthMM: 36.30, activeHeightMM: 20.42, squeeze: 1.0),
                RecordingFormat(id: "bur_ff_24",    name: "FF 8K 2.4:1",         activeWidthMM: 36.30, activeHeightMM: 15.13, squeeze: 1.0),
                RecordingFormat(id: "bur_s35_6k",   name: "S35 6K 17:9",         activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
                RecordingFormat(id: "bur_s35_4k",   name: "S35 4K 17:9",         activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
                RecordingFormat(id: "bur_ana13_ff", name: "FF Ana 1.3× (16:9)",     activeWidthMM: 36.30, activeHeightMM: 20.42, squeeze: 1.3),
                RecordingFormat(id: "bur_ana2x_s35", name: "S35 Ana 2×",         activeWidthMM: 15.95, activeHeightMM: 13.37, squeeze: 2.0),
            ]
        ),

        // FX9 — 35.7 × 18.8 mm full frame 6K (DCI ratio)
        CinemaCamera(
            id: "fx9", manufacturer: "Sony", name: "FX9",
            fullSensorWidthMM: 35.70, fullSensorHeightMM: 18.80,
            formats: [
                RecordingFormat(id: "fx9_ff_4k",    name: "FF 4K 17:9",          activeWidthMM: 35.70, activeHeightMM: 18.80, squeeze: 1.0),
                RecordingFormat(id: "fx9_s35_4k",   name: "S35 4K 17:9",         activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
                RecordingFormat(id: "fx9_hd",       name: "HD S35",              activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
            ]
        ),

        // FX6 — 35.6 × 23.8 mm full frame (same as a7S III sensor)
        CinemaCamera(
            id: "fx6", manufacturer: "Sony", name: "FX6",
            fullSensorWidthMM: 35.60, fullSensorHeightMM: 23.80,
            formats: [
                RecordingFormat(id: "fx6_ff_4k",    name: "FF 4K 16:9",          activeWidthMM: 35.60, activeHeightMM: 20.03, squeeze: 1.0),
                RecordingFormat(id: "fx6_s35_4k",   name: "S35 Crop 4K",         activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
                RecordingFormat(id: "fx6_hd",       name: "HD 16:9",             activeWidthMM: 35.60, activeHeightMM: 20.03, squeeze: 1.0),
            ]
        ),
    ]

    // MARK: - Canon Cinema EOS
    // Sources: usa.canon.com Cinema EOS specs, Canon Cinema EOS comparison chart

    static let canon: [CinemaCamera] = [

        // EOS C70 — Super35 DGO sensor, 26.20 × 14.40 mm (UHD mode sets max height)
        CinemaCamera(
            id: "eos_c70", manufacturer: "Canon", name: "EOS C70",
            fullSensorWidthMM: 26.20, fullSensorHeightMM: 14.40,
            formats: [
                RecordingFormat(id: "c70_4k_dci",   name: "4K DCI S35",          activeWidthMM: 26.20, activeHeightMM: 13.80, squeeze: 1.0),
                RecordingFormat(id: "c70_4k_uhd",   name: "4K UHD 16:9",         activeWidthMM: 25.60, activeHeightMM: 14.40, squeeze: 1.0),
                RecordingFormat(id: "c70_hd",       name: "HD 16:9",             activeWidthMM: 25.60, activeHeightMM: 14.40, squeeze: 1.0),
                RecordingFormat(id: "c70_s16",      name: "2K Super16",          activeWidthMM: 12.80, activeHeightMM:  9.60, squeeze: 1.0),
                RecordingFormat(id: "c70_ana13",    name: "4K DCI Ana 1.3×",     activeWidthMM: 26.20, activeHeightMM: 13.80, squeeze: 1.3),
            ]
        ),

        // EOS C300 Mark III — Super35 DGO sensor, 26.20 × 14.40 mm (UHD mode sets max height)
        CinemaCamera(
            id: "eos_c300_iii", manufacturer: "Canon", name: "EOS C300 Mark III",
            fullSensorWidthMM: 26.20, fullSensorHeightMM: 14.40,
            formats: [
                RecordingFormat(id: "c300iii_4k_s35", name: "4K DCI S35",          activeWidthMM: 26.20, activeHeightMM: 13.80, squeeze: 1.0),
                RecordingFormat(id: "c300iii_4k_uhd", name: "4K UHD 16:9",       activeWidthMM: 25.60, activeHeightMM: 14.40, squeeze: 1.0),
                RecordingFormat(id: "c300iii_2k",   name: "2K S35",              activeWidthMM: 26.20, activeHeightMM: 13.80, squeeze: 1.0),
                RecordingFormat(id: "c300iii_s16",  name: "2K Super16",          activeWidthMM: 12.80, activeHeightMM:  9.60, squeeze: 1.0),
                RecordingFormat(id: "c300iii_ana13", name: "4K Ana 1.3× (4:3)",  activeWidthMM: 26.20, activeHeightMM: 13.80, squeeze: 1.3),
            ]
        ),

        // EOS C500 Mark II — Full Frame 5.9K, 38.10 × 20.10 mm
        CinemaCamera(
            id: "eos_c500_ii", manufacturer: "Canon", name: "EOS C500 Mark II",
            fullSensorWidthMM: 38.10, fullSensorHeightMM: 20.10,
            formats: [
                RecordingFormat(id: "c500ii_6k_ff", name: "5.9K FF 17:9",        activeWidthMM: 38.10, activeHeightMM: 20.10, squeeze: 1.0),
                RecordingFormat(id: "c500ii_4k_ff", name: "4K FF 17:9",          activeWidthMM: 38.10, activeHeightMM: 20.10, squeeze: 1.0),
                RecordingFormat(id: "c500ii_s35",   name: "4K S35 17:9",         activeWidthMM: 26.20, activeHeightMM: 13.80, squeeze: 1.0),
                RecordingFormat(id: "c500ii_s16",   name: "2K Super16",          activeWidthMM: 12.80, activeHeightMM:  9.60, squeeze: 1.0),
                RecordingFormat(id: "c500ii_43",    name: "4K FF 4:3 (Ana)",     activeWidthMM: 26.67, activeHeightMM: 20.10, squeeze: 1.0),
                RecordingFormat(id: "c500ii_65",    name: "4K FF 6:5 (Ana)",     activeWidthMM: 24.12, activeHeightMM: 20.10, squeeze: 1.0),
                RecordingFormat(id: "c500ii_ana13", name: "5.9K FF Ana 1.3×",    activeWidthMM: 38.10, activeHeightMM: 20.10, squeeze: 1.3),
            ]
        ),

        // EOS R5 C — Full Frame 45MP, 36.00 × 24.00 mm
        CinemaCamera(
            id: "eos_r5c", manufacturer: "Canon", name: "EOS R5 C",
            fullSensorWidthMM: 36.00, fullSensorHeightMM: 24.00,
            formats: [
                RecordingFormat(id: "r5c_8k_ff",    name: "8K FF 3:2",           activeWidthMM: 36.00, activeHeightMM: 24.00, squeeze: 1.0),
                RecordingFormat(id: "r5c_8k_169",   name: "8K FF 16:9",          activeWidthMM: 36.00, activeHeightMM: 20.25, squeeze: 1.0),
                RecordingFormat(id: "r5c_4k_hq",    name: "4K HQ FF 16:9",       activeWidthMM: 36.00, activeHeightMM: 20.25, squeeze: 1.0),
                RecordingFormat(id: "r5c_4k_s35",   name: "4K S35 Crop 17:9",    activeWidthMM: 23.76, activeHeightMM: 13.37, squeeze: 1.0),
                RecordingFormat(id: "r5c_4k_dci",   name: "4K DCI 17:9",         activeWidthMM: 25.60, activeHeightMM: 13.52, squeeze: 1.0),
                RecordingFormat(id: "r5c_hd",       name: "HD 16:9",             activeWidthMM: 36.00, activeHeightMM: 20.25, squeeze: 1.0),
            ]
        ),
    ]

    // MARK: - RED (additional bodies)
    // Sources: docs.red.com operation guides; full sheet comparison specs.
    // V-RAPTOR 8K VV: 40.96 × 21.60 mm.  KOMODO/KOMODO-X S35: 27.03 × 14.26 mm.

    static let redExtra: [CinemaCamera] = [

        // V-RAPTOR 8K VV — large-format Vista Vision, windows to S35
        CinemaCamera(
            id: "red_vraptor_vv", manufacturer: "RED", name: "V-RAPTOR 8K VV",
            fullSensorWidthMM: 40.96, fullSensorHeightMM: 21.60,
            formats: [
                RecordingFormat(id: "vrvv_8k_vv",    name: "8K VV 17:9",          activeWidthMM: 40.96, activeHeightMM: 21.60, squeeze: 1.0),
                RecordingFormat(id: "vrvv_8k_169",   name: "8K VV 16:9",          activeWidthMM: 38.40, activeHeightMM: 21.60, squeeze: 1.0),
                RecordingFormat(id: "vrvv_8k_32",    name: "8K VV 3:2 Open Gate", activeWidthMM: 32.40, activeHeightMM: 21.60, squeeze: 1.0),
                RecordingFormat(id: "vrvv_8k_21",    name: "8K VV 2:1",           activeWidthMM: 40.96, activeHeightMM: 20.48, squeeze: 1.0),
                RecordingFormat(id: "vrvv_6k_s35",   name: "6K S35 17:9",         activeWidthMM: 30.72, activeHeightMM: 16.20, squeeze: 1.0),
                RecordingFormat(id: "vrvv_4k_s35",   name: "4K S35 17:9",         activeWidthMM: 20.48, activeHeightMM: 10.80, squeeze: 1.0),
                RecordingFormat(id: "vrvv_6k_ana",   name: "6K VV Ana 2× (6:5)",  activeWidthMM: 24.58, activeHeightMM: 20.48, squeeze: 2.0),
            ]
        ),

        // V-RAPTOR XL 8K VV — same sensor in a studio body
        CinemaCamera(
            id: "red_vraptor_xl", manufacturer: "RED", name: "V-RAPTOR XL 8K VV",
            fullSensorWidthMM: 40.96, fullSensorHeightMM: 21.60,
            formats: [
                RecordingFormat(id: "vrxl_8k_vv",    name: "8K VV 17:9",          activeWidthMM: 40.96, activeHeightMM: 21.60, squeeze: 1.0),
                RecordingFormat(id: "vrxl_8k_32",    name: "8K VV 3:2 Open Gate", activeWidthMM: 32.40, activeHeightMM: 21.60, squeeze: 1.0),
                RecordingFormat(id: "vrxl_6k_s35",   name: "6K S35 17:9",         activeWidthMM: 30.72, activeHeightMM: 16.20, squeeze: 1.0),
                RecordingFormat(id: "vrxl_4k_s35",   name: "4K S35 17:9",         activeWidthMM: 20.48, activeHeightMM: 10.80, squeeze: 1.0),
                RecordingFormat(id: "vrxl_6k_ana",   name: "6K VV Ana 2× (6:5)",  activeWidthMM: 24.58, activeHeightMM: 20.48, squeeze: 2.0),
            ]
        ),

        // KOMODO 6K — S35 global-shutter, 27.03 × 14.26 mm
        CinemaCamera(
            id: "red_komodo", manufacturer: "RED", name: "KOMODO 6K",
            fullSensorWidthMM: 27.03, fullSensorHeightMM: 14.26,
            formats: [
                RecordingFormat(id: "kom_6k_179",    name: "6K S35 17:9",         activeWidthMM: 27.03, activeHeightMM: 14.26, squeeze: 1.0),
                RecordingFormat(id: "kom_6k_169",    name: "6K S35 16:9",         activeWidthMM: 25.35, activeHeightMM: 14.26, squeeze: 1.0),
                RecordingFormat(id: "kom_5k_179",    name: "5K S35 17:9",         activeWidthMM: 22.53, activeHeightMM: 11.88, squeeze: 1.0),
                RecordingFormat(id: "kom_4k_179",    name: "4K S35 17:9",         activeWidthMM: 18.02, activeHeightMM:  9.51, squeeze: 1.0),
            ]
        ),

        // KOMODO-X 6K — improved S35 sensor, same 27.03 × 14.26 mm
        CinemaCamera(
            id: "red_komodo_x", manufacturer: "RED", name: "KOMODO-X 6K",
            fullSensorWidthMM: 27.03, fullSensorHeightMM: 14.26,
            formats: [
                RecordingFormat(id: "komx_6k_179",   name: "6K S35 17:9",         activeWidthMM: 27.03, activeHeightMM: 14.26, squeeze: 1.0),
                RecordingFormat(id: "komx_6k_169",   name: "6K S35 16:9",         activeWidthMM: 25.35, activeHeightMM: 14.26, squeeze: 1.0),
                RecordingFormat(id: "komx_5k_179",   name: "5K S35 17:9",         activeWidthMM: 22.53, activeHeightMM: 11.88, squeeze: 1.0),
                RecordingFormat(id: "komx_4k_179",   name: "4K S35 17:9",         activeWidthMM: 18.02, activeHeightMM:  9.51, squeeze: 1.0),
            ]
        ),
    ]

    // MARK: - Panavision
    // Source: panavision.com. Millennium DXL2 uses the RED Monstro 8K VV
    // sensor — 40.96 × 21.60 mm (8K = 8192 × 4320).

    static let panavision: [CinemaCamera] = [

        // Millennium DXL2 — 8K VV (RED Monstro sensor)
        CinemaCamera(
            id: "pana_dxl2", manufacturer: "Panavision", name: "Millennium DXL2",
            fullSensorWidthMM: 40.96, fullSensorHeightMM: 21.60,
            formats: [
                RecordingFormat(id: "dxl2_8k_vv",    name: "8K VV 17:9",          activeWidthMM: 40.96, activeHeightMM: 21.60, squeeze: 1.0),
                RecordingFormat(id: "dxl2_8k_169",   name: "8K 16:9",             activeWidthMM: 38.40, activeHeightMM: 21.60, squeeze: 1.0),
                RecordingFormat(id: "dxl2_8k_24",    name: "8K 2.4:1",            activeWidthMM: 40.96, activeHeightMM: 17.07, squeeze: 1.0),
                RecordingFormat(id: "dxl2_8k_og",    name: "8K 3:2 Open Gate",    activeWidthMM: 32.40, activeHeightMM: 21.60, squeeze: 1.0),
                RecordingFormat(id: "dxl2_6k_s35",   name: "6K S35 17:9",         activeWidthMM: 30.72, activeHeightMM: 16.20, squeeze: 1.0),
                RecordingFormat(id: "dxl2_ana_65",   name: "8K Ana 2× (6:5)",     activeWidthMM: 24.58, activeHeightMM: 20.48, squeeze: 2.0),
            ]
        ),

        // Millennium DXL (original) — 8K VV (RED Helium sensor), 29.90 × 15.77 mm
        CinemaCamera(
            id: "pana_dxl", manufacturer: "Panavision", name: "Millennium DXL",
            fullSensorWidthMM: 29.90, fullSensorHeightMM: 15.77,
            formats: [
                RecordingFormat(id: "dxl_8k_179",    name: "8K S35 17:9",         activeWidthMM: 29.90, activeHeightMM: 15.77, squeeze: 1.0),
                RecordingFormat(id: "dxl_8k_169",    name: "8K 16:9",             activeWidthMM: 28.04, activeHeightMM: 15.77, squeeze: 1.0),
                RecordingFormat(id: "dxl_6k_179",    name: "6K S35 17:9",         activeWidthMM: 22.43, activeHeightMM: 11.83, squeeze: 1.0),
            ]
        ),
    ]

    // MARK: - Sony hybrid / mirrorless bodies used on set
    // Sources: pro.sony, DPReview/B&H. a7S III / FX3 share 35.6 × 23.8 mm FF.

    static let sonyHybrid: [CinemaCamera] = [

        // FX3 — full-frame Cinema Line, 35.6 × 23.8 mm
        CinemaCamera(
            id: "sony_fx3", manufacturer: "Sony", name: "FX3",
            fullSensorWidthMM: 35.6, fullSensorHeightMM: 23.8,
            formats: [
                RecordingFormat(id: "fx3_4k_ff",     name: "4K FF 16:9",          activeWidthMM: 35.6, activeHeightMM: 20.02, squeeze: 1.0),
                RecordingFormat(id: "fx3_4k_s35",    name: "4K S35 Crop 16:9",    activeWidthMM: 23.3, activeHeightMM: 13.1,  squeeze: 1.0),
            ]
        ),

        // a7S III — same sensor as FX3
        CinemaCamera(
            id: "sony_a7siii", manufacturer: "Sony", name: "a7S III",
            fullSensorWidthMM: 35.6, fullSensorHeightMM: 23.8,
            formats: [
                RecordingFormat(id: "a7s3_4k_ff",    name: "4K FF 16:9",          activeWidthMM: 35.6, activeHeightMM: 20.02, squeeze: 1.0),
                RecordingFormat(id: "a7s3_4k_s35",   name: "4K S35 Crop 16:9",    activeWidthMM: 23.3, activeHeightMM: 13.1,  squeeze: 1.0),
            ]
        ),

        // a1 — 50MP full frame, 35.9 × 24.0 mm; 8K full-width
        CinemaCamera(
            id: "sony_a1", manufacturer: "Sony", name: "a1",
            fullSensorWidthMM: 35.9, fullSensorHeightMM: 24.0,
            formats: [
                RecordingFormat(id: "a1_8k_ff",      name: "8K FF 16:9",          activeWidthMM: 35.9, activeHeightMM: 20.19, squeeze: 1.0),
                RecordingFormat(id: "a1_4k_ff",      name: "4K FF 16:9",          activeWidthMM: 35.9, activeHeightMM: 20.19, squeeze: 1.0),
                RecordingFormat(id: "a1_4k_s35",     name: "4K S35 Crop 16:9",    activeWidthMM: 23.5, activeHeightMM: 13.2,  squeeze: 1.0),
            ]
        ),
    ]

    // MARK: - Panasonic LUMIX
    // Sources: panasonic.com, DPReview. S1H full frame 35.6 × 23.8 mm;
    // GH7 Micro Four Thirds 17.3 × 13.0 mm.

    static let panasonic: [CinemaCamera] = [

        // LUMIX S1H — full frame 6K, 35.6 × 23.8 mm
        CinemaCamera(
            id: "lumix_s1h", manufacturer: "Panasonic", name: "LUMIX S1H",
            fullSensorWidthMM: 35.6, fullSensorHeightMM: 23.8,
            formats: [
                RecordingFormat(id: "s1h_6k_32",     name: "6K FF 3:2",           activeWidthMM: 35.6, activeHeightMM: 23.73, squeeze: 1.0),
                RecordingFormat(id: "s1h_59k_169",   name: "5.9K FF 16:9",        activeWidthMM: 35.6, activeHeightMM: 20.02, squeeze: 1.0),
                RecordingFormat(id: "s1h_4k_ff",     name: "4K FF 16:9",          activeWidthMM: 35.6, activeHeightMM: 20.02, squeeze: 1.0),
                RecordingFormat(id: "s1h_4k_s35",    name: "4K S35 Crop 16:9",    activeWidthMM: 23.3, activeHeightMM: 13.1,  squeeze: 1.0),
                RecordingFormat(id: "s1h_4k_ana",    name: "4K Ana 2× (4:3)",     activeWidthMM: 26.70, activeHeightMM: 20.02, squeeze: 2.0),
            ]
        ),

        // LUMIX GH7 — Micro Four Thirds, 17.3 × 13.0 mm
        CinemaCamera(
            id: "lumix_gh7", manufacturer: "Panasonic", name: "LUMIX GH7",
            fullSensorWidthMM: 17.3, fullSensorHeightMM: 13.0,
            formats: [
                RecordingFormat(id: "gh7_57k_43",    name: "5.7K 4:3 Open Gate",  activeWidthMM: 17.3, activeHeightMM: 13.0,  squeeze: 1.0),
                RecordingFormat(id: "gh7_4k_dci",    name: "C4K DCI 17:9",        activeWidthMM: 17.3, activeHeightMM:  9.13, squeeze: 1.0),
                RecordingFormat(id: "gh7_4k_uhd",    name: "4K UHD 16:9",         activeWidthMM: 17.3, activeHeightMM:  9.73, squeeze: 1.0),
                RecordingFormat(id: "gh7_ana_43",    name: "4K Ana 2× (4:3)",     activeWidthMM: 17.3, activeHeightMM: 13.0,  squeeze: 2.0),
            ]
        ),
    ]

    // MARK: - Z CAM
    // Sources: z-cam.com. E2-S6 / S6 II Super35 ≈ 23.4 × 15.67 mm;
    // E2-F6 / F8 full frame 36.0 × 24.0 mm.

    static let zcam: [CinemaCamera] = [

        // E2-S6 — Super35 6K, 23.4 × 15.67 mm
        CinemaCamera(
            id: "zcam_e2_s6", manufacturer: "Z CAM", name: "E2-S6",
            fullSensorWidthMM: 23.4, fullSensorHeightMM: 15.67,
            formats: [
                RecordingFormat(id: "zs6_6k_32",     name: "6K S35 3:2",          activeWidthMM: 23.4, activeHeightMM: 15.60, squeeze: 1.0),
                RecordingFormat(id: "zs6_6k_169",    name: "6K S35 16:9",         activeWidthMM: 23.4, activeHeightMM: 13.16, squeeze: 1.0),
                RecordingFormat(id: "zs6_4k_169",    name: "4K 16:9",             activeWidthMM: 23.4, activeHeightMM: 13.16, squeeze: 1.0),
            ]
        ),

        // E2-F6 — full frame 6K, 36.0 × 24.0 mm
        CinemaCamera(
            id: "zcam_e2_f6", manufacturer: "Z CAM", name: "E2-F6",
            fullSensorWidthMM: 36.0, fullSensorHeightMM: 24.0,
            formats: [
                RecordingFormat(id: "zf6_6k_32",     name: "6K FF 3:2",           activeWidthMM: 36.0, activeHeightMM: 24.0,  squeeze: 1.0),
                RecordingFormat(id: "zf6_6k_169",    name: "6K FF 16:9",          activeWidthMM: 36.0, activeHeightMM: 20.25, squeeze: 1.0),
                RecordingFormat(id: "zf6_4k_s35",    name: "4K S35 Crop 16:9",    activeWidthMM: 23.3, activeHeightMM: 13.1,  squeeze: 1.0),
            ]
        ),

        // E2-F8 — full frame 8K, 36.0 × 24.0 mm
        CinemaCamera(
            id: "zcam_e2_f8", manufacturer: "Z CAM", name: "E2-F8",
            fullSensorWidthMM: 36.0, fullSensorHeightMM: 24.0,
            formats: [
                RecordingFormat(id: "zf8_8k_32",     name: "8K FF 3:2",           activeWidthMM: 36.0, activeHeightMM: 24.0,  squeeze: 1.0),
                RecordingFormat(id: "zf8_8k_169",    name: "8K FF 16:9",          activeWidthMM: 36.0, activeHeightMM: 20.25, squeeze: 1.0),
                RecordingFormat(id: "zf8_4k_169",    name: "4K FF 16:9",          activeWidthMM: 36.0, activeHeightMM: 20.25, squeeze: 1.0),
            ]
        ),
    ]

    // MARK: - Kinefinity
    // Sources: kinefinity.com. MAVO Edge 8K full frame 36 × 24 mm;
    // MAVO Edge 6K / MAVO LF Super35-windowed modes.

    static let kinefinity: [CinemaCamera] = [

        // MAVO Edge 8K — full frame, 36.0 × 24.0 mm
        CinemaCamera(
            id: "kine_mavo_edge_8k", manufacturer: "Kinefinity", name: "MAVO Edge 8K",
            fullSensorWidthMM: 36.0, fullSensorHeightMM: 24.0,
            formats: [
                RecordingFormat(id: "me8k_8k_32",    name: "8K FF 3:2 Open Gate", activeWidthMM: 36.0, activeHeightMM: 24.0,  squeeze: 1.0),
                RecordingFormat(id: "me8k_8k_169",   name: "8K FF 16:9",          activeWidthMM: 36.0, activeHeightMM: 20.25, squeeze: 1.0),
                RecordingFormat(id: "me8k_6k_ff",    name: "6K FF 16:9",          activeWidthMM: 36.0, activeHeightMM: 20.25, squeeze: 1.0),
                RecordingFormat(id: "me8k_6k_s35",   name: "6K S35 16:9",         activeWidthMM: 24.9, activeHeightMM: 14.0,  squeeze: 1.0),
                RecordingFormat(id: "me8k_4k_s35",   name: "4K S35 16:9",         activeWidthMM: 24.9, activeHeightMM: 14.0,  squeeze: 1.0),
            ]
        ),

        // MAVO Edge 6K — full frame 6K, 36.0 × 24.0 mm
        CinemaCamera(
            id: "kine_mavo_edge_6k", manufacturer: "Kinefinity", name: "MAVO Edge 6K",
            fullSensorWidthMM: 36.0, fullSensorHeightMM: 24.0,
            formats: [
                RecordingFormat(id: "me6k_6k_32",    name: "6K FF 3:2 Open Gate", activeWidthMM: 36.0, activeHeightMM: 24.0,  squeeze: 1.0),
                RecordingFormat(id: "me6k_6k_169",   name: "6K FF 16:9",          activeWidthMM: 36.0, activeHeightMM: 20.25, squeeze: 1.0),
                RecordingFormat(id: "me6k_4k_s35",   name: "4K S35 16:9",         activeWidthMM: 24.9, activeHeightMM: 14.0,  squeeze: 1.0),
            ]
        ),
    ]

    // MARK: - Fujifilm
    // Source: fujifilm-x.com GFX ETERNA 55. Large-format 43.8 × 32.9 mm sensor
    // (44×33, 55mm diagonal), F-Log2 C / F-Gamut C, ProRes HQ. Modes: GF 4:3
    // Open Gate, GF DCI, Premista DCI, 35mm DCI, 8K DCI (dot-by-dot ≈ 30.8mm
    // at the 3.76µm pixel pitch), Super 35 DCI, plus anamorphic.

    static let fujifilm: [CinemaCamera] = [

        CinemaCamera(
            id: "fuji_gfx_eterna55", manufacturer: "Fujifilm", name: "GFX ETERNA 55",
            fullSensorWidthMM: 43.8, fullSensorHeightMM: 32.9,
            formats: [
                RecordingFormat(id: "eterna_gf_og",    name: "GF 4:3 Open Gate",     activeWidthMM: 43.8, activeHeightMM: 32.9, squeeze: 1.0),
                RecordingFormat(id: "eterna_gf_dci",   name: "GF DCI 17:9",          activeWidthMM: 43.8, activeHeightMM: 23.18, squeeze: 1.0),
                RecordingFormat(id: "eterna_premista", name: "Premista DCI 17:9",    activeWidthMM: 36.70, activeHeightMM: 19.42, squeeze: 1.0),
                RecordingFormat(id: "eterna_35mm_dci", name: "35mm DCI 17:9",        activeWidthMM: 24.89, activeHeightMM: 13.17, squeeze: 1.0),
                RecordingFormat(id: "eterna_8k_dbd",   name: "8K DCI (dot-by-dot)",  activeWidthMM: 30.80, activeHeightMM: 16.24, squeeze: 1.0),
                RecordingFormat(id: "eterna_s35_dci",  name: "Super 35 DCI 17:9",    activeWidthMM: 24.89, activeHeightMM: 13.17, squeeze: 1.0),
                RecordingFormat(id: "eterna_ana_43",   name: "GF Ana 2× (4:3)",      activeWidthMM: 43.8, activeHeightMM: 32.9, squeeze: 2.0),
            ]
        ),
    ]
}

// MARK: - FOV Engine

struct FOVEngine {

    /// iPhone camera specs — read from the actual AVCaptureDevice at runtime.
    struct iPhoneCamera: Equatable {
        /// Horizontal FOV in degrees at zoom factor = 1.0 (the 1× wide lens).
        let hFOVDeg: Double
        /// Maximum zoom factor the virtual device supports (optical + digital).
        let maxZoom: Double
        /// Minimum zoom factor (< 1.0 if ultra-wide is available).
        let minZoom: Double

        /// The 1× HFOV captured once at app launch, before any zoom changes.
        static let cached1xHFOV: Double = {
            let deviceTypes: [AVCaptureDevice.DeviceType] = [
                .builtInTripleCamera, .builtInDualWideCamera,
                .builtInDualCamera, .builtInWideAngleCamera,
            ]
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: deviceTypes, mediaType: .video, position: .back)
            guard let device = discovery.devices.first else { return 73.7 }
            let diagFOV = Double(device.activeFormat.videoFieldOfView)
            let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            let aspect = Double(dims.width) / Double(dims.height)
            let diagRad = diagFOV * .pi / 180
            let hFOVRad = 2 * atan(tan(diagRad / 2) * aspect / sqrt(1 + aspect * aspect))
            return hFOVRad * 180 / .pi
        }()

        /// HFOV of the phone's widest lens (ultra-wide if available), captured at launch.
        /// Used to compute tooWide frame bars without reading live device state.
        static let cachedMinZoomHFOV: Double = {
            // Try ultra-wide first; fall back to primary camera
            let uwDiscovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInUltraWideCamera], mediaType: .video, position: .back)
            let deviceTypes: [AVCaptureDevice.DeviceType] = [
                .builtInTripleCamera, .builtInDualWideCamera,
                .builtInDualCamera, .builtInWideAngleCamera,
            ]
            let primary = AVCaptureDevice.DiscoverySession(
                deviceTypes: deviceTypes, mediaType: .video, position: .back).devices.first
            let device = uwDiscovery.devices.first ?? primary
            guard let dev = device else { return 120.0 }
            let diagFOV = Double(dev.activeFormat.videoFieldOfView)
            let dims = CMVideoFormatDescriptionGetDimensions(dev.activeFormat.formatDescription)
            let aspect = Double(dims.width) / Double(dims.height)
            let diagRad = diagFOV * .pi / 180
            let hFOVRad = 2 * atan(tan(diagRad / 2) * aspect / sqrt(1 + aspect * aspect))
            return hFOVRad * 180 / .pi
        }()

        /// Reads specs directly from the best available back camera device.
        /// Cached at launch — call `cached` instead of `current` in hot paths.
        static var current: iPhoneCamera {
            let deviceTypes: [AVCaptureDevice.DeviceType] = [
                .builtInTripleCamera,
                .builtInDualWideCamera,
                .builtInDualCamera,
                .builtInLiDARDepthCamera,
                .builtInWideAngleCamera,
            ]
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: deviceTypes,
                mediaType: .video,
                position: .back
            )
            guard let device = discovery.devices.first else {
                return iPhoneCamera(hFOVDeg: 73.7, maxZoom: 15.0, minZoom: 0.5)
            }
            let diagFOV  = Double(device.activeFormat.videoFieldOfView)
            let dims     = CMVideoFormatDescriptionGetDimensions(
                            device.activeFormat.formatDescription)
            let aspect   = Double(dims.width) / Double(dims.height)
            let diagRad  = diagFOV * .pi / 180
            let hFOVRad  = 2 * atan(tan(diagRad / 2) * aspect / sqrt(1 + aspect * aspect))
            let hFOVDeg  = hFOVRad * 180 / .pi
            return iPhoneCamera(
                hFOVDeg: hFOVDeg,
                maxZoom: Double(device.maxAvailableVideoZoomFactor),
                minZoom: Double(device.minAvailableVideoZoomFactor)
            )
        }

        /// Cached at launch — use this everywhere except initial setup.
        static let cached: iPhoneCamera = current
    }

    // MARK: - ZoomState

    /// All derived FOV values for a given cinema/lens/aspect combo.
    /// Equatable so @State change detection works correctly in SwiftUI.
    struct ZoomState: Equatable {
        /// Zoom factor to apply to AVCaptureDevice.
        let factor: Double
        /// True only when the cinema FOV exceeds the phone's WIDEST lens (ultra-wide).
        /// 18–28mm lenses that need 0.5–0.9× are NOT tooWide — ultra-wide handles them.
        let tooWide: Bool
        /// True when the cinema FOV is narrower than the max digital zoom.
        let clamped: Bool
        /// When tooWide: tan(uwHalf)/tan(cinemaHalf) — the fraction of the cinema frame
        /// width that the phone ultra-wide can capture. Always < 1 when tooWide is true.
        let tooWideRatio: Double
        /// When clamped: how much larger the true cinema frame is vs what the phone shows.
        let overscaleRatio: Double

        static let `default` = ZoomState(
            factor: 1.0, tooWide: false, clamped: false,
            tooWideRatio: 1.0, overscaleRatio: 1.0)
    }

    // MARK: - Cinema HFOV

    /// Computes the horizontal field of view (degrees) for a cinema camera + format + focal length.
    ///
    /// - Parameter squeeze: optional anamorphic squeeze override. The squeeze is a
    ///   property of the LENS (not the recording format), so callers that know the
    ///   active lens pass its squeeze here; when `nil` the format's declared squeeze
    ///   is used (back-compat). After the camera/lens hard-lock the two are equal.
    static func cinemaCameraHFOV(
        format: RecordingFormat,
        focalLengthMM: Double,
        aspectRatio: AspectRatio,
        squeeze: Double? = nil
    ) -> Double {
        // For anamorphic the squeeze expands the horizontal FOV
        // (a 2× ana 50mm sees horizontally like a spherical 25mm).
        let effectiveWidthMM = format.activeWidthMM * (squeeze ?? format.squeeze)
        let hFOVRad = 2 * atan(effectiveWidthMM / (2 * focalLengthMM))
        return hFOVRad * 180 / .pi
    }

    // MARK: - ZoomState computation

    /// Compute the full ZoomState for a given cinema HFOV.
    /// Call this once per lens/format/aspect change and cache the result.
    static func zoomState(
        cinemaCameraHFOVDeg: Double,
        iphoneCamera: iPhoneCamera = .cached
    ) -> ZoomState {
        let iphoneHalf = iphoneCamera.hFOVDeg * .pi / 180 / 2
        let cinemaHalf = cinemaCameraHFOVDeg  * .pi / 180 / 2
        let raw        = tan(iphoneHalf) / tan(cinemaHalf)

        // tooWide: cinema FOV exceeds the phone's widest physical lens.
        // minZoom = 0.5 on triple-camera phones (ultra-wide), so 18–28mm lenses
        // that compute raw 0.5–0.9 are NOT tooWide — AVFoundation switches to
        // ultra-wide automatically. tooWide only triggers when raw < minZoom.
        let tooWide  = raw < iphoneCamera.minZoom
        let clamped  = raw > iphoneCamera.maxZoom
        let factor   = min(max(raw, iphoneCamera.minZoom), iphoneCamera.maxZoom)

        // tooWideRatio: fraction of the cinema frame the phone ultra-wide can cover.
        // tan(uwHalf) = tan(1xHalf) / minZoom  (zoom factor scales tan of half-FOV)
        let uwHalf       = atan(tan(iphoneHalf) / iphoneCamera.minZoom)
        let tooWideRatio = tan(uwHalf) / tan(cinemaHalf)

        // overscale ratio: how much the true cinema frame exceeds the max-zoom view.
        let overscaleRatio: Double
        if clamped {
            let required     = tan(iphoneHalf) / tan(cinemaHalf)
            overscaleRatio   = required / iphoneCamera.maxZoom
        } else {
            overscaleRatio = 1.0
        }

        return ZoomState(factor: factor, tooWide: tooWide, clamped: clamped,
                         tooWideRatio: tooWideRatio, overscaleRatio: overscaleRatio)
    }

    /// Legacy tuple entry point — kept so existing callers compile.
    static func requiredZoomFactor(
        cinemaCameraHFOVDeg: Double,
        iphoneCamera: iPhoneCamera = .cached
    ) -> (factor: Double, tooWide: Bool, clamped: Bool) {
        let s = zoomState(cinemaCameraHFOVDeg: cinemaCameraHFOVDeg, iphoneCamera: iphoneCamera)
        return (s.factor, s.tooWide, s.clamped)
    }

    /// Returns the rect of the active cinema frame on screen.
    ///
    /// The cinema frame always fills the full width of the screen (longest
    /// dimension in portrait). Top/bottom bars appear when the cinema ratio
    /// is wider than the screen; left/right bars when it's narrower.
    static func cropRect(
        for aspectRatio: AspectRatio,
        in screenSize: CGSize
    ) -> CGRect {
        let w = screenSize.width
        let h = screenSize.height
        guard w > 0, h > 0 else { return CGRect(origin: .zero, size: screenSize) }

        let targetRatio = aspectRatio.ratio
        let screenRatio = w / h

        if abs(screenRatio - targetRatio) < 0.02 {
            // Near-exact match — full screen
            return CGRect(origin: .zero, size: screenSize)
        }

        if targetRatio > screenRatio {
            // Cinema is wider than screen → fit to width, bars top & bottom
            let frameH = w / targetRatio
            let y = (h - frameH) / 2
            return CGRect(x: 0, y: y, width: w, height: frameH)
        } else {
            // Cinema is taller/squarer than screen → fit to height, bars left & right
            let frameW = h * targetRatio
            let x = (w - frameW) / 2
            return CGRect(x: x, y: 0, width: frameW, height: h)
        }
    }
}
