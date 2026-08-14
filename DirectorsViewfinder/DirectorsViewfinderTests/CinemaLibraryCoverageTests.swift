//
//  CinemaLibraryCoverageTests.swift
//  DirectorsViewfinderTests
//
//  Guards the expanded camera library: every CinemaLibrary camera must have
//  (1) sane sensor + format geometry for the FOV engine, and (2) a color
//  profile whose log curve matches its manufacturer family — so the color
//  pipeline is accurate for every selectable camera, not just the originals.
//

import Testing
import Foundation
@testable import DirectorsViewfinder

@Suite("CinemaLibrary geometry")
struct CinemaLibraryGeometryTests {

    @Test("Every camera has a positive full-sensor size and at least one format")
    func sensorAndFormatsValid() {
        for cam in CinemaLibrary.all {
            #expect(cam.fullSensorWidthMM > 0,  "\(cam.id) sensor width")
            #expect(cam.fullSensorHeightMM > 0, "\(cam.id) sensor height")
            #expect(!cam.formats.isEmpty,        "\(cam.id) has no formats")
        }
    }

    @Test("Sensor dimensions are within plausible cinema bounds (S16 → large format)")
    func sensorBoundsPlausible() {
        for cam in CinemaLibrary.all {
            // Upper bounds cover 65mm (ALEXA 65 ≈ 54mm wide) and large-format
            // medium-format cine (GFX ETERNA 55 ≈ 43.8 × 32.9 mm).
            #expect(cam.fullSensorWidthMM  > 10 && cam.fullSensorWidthMM  < 60, "\(cam.id) width")
            #expect(cam.fullSensorHeightMM >  7 && cam.fullSensorHeightMM < 35, "\(cam.id) height")
        }
    }

    @Test("Every recording format has positive active area and valid squeeze")
    func formatsValid() {
        for cam in CinemaLibrary.all {
            for fmt in cam.formats {
                #expect(fmt.activeWidthMM  > 0, "\(cam.id)/\(fmt.id) width")
                #expect(fmt.activeHeightMM > 0, "\(cam.id)/\(fmt.id) height")
                #expect(fmt.squeeze >= 1.0 && fmt.squeeze <= 2.0, "\(cam.id)/\(fmt.id) squeeze")
                // Active area can't exceed the full sensor (allow tiny rounding).
                #expect(fmt.activeWidthMM  <= cam.fullSensorWidthMM  + 0.5, "\(cam.id)/\(fmt.id) active W")
                #expect(fmt.activeHeightMM <= cam.fullSensorHeightMM + 0.5, "\(cam.id)/\(fmt.id) active H")
            }
        }
    }

    @Test("Camera IDs are unique across the whole library")
    func uniqueIDs() {
        let ids = CinemaLibrary.all.map { $0.id }
        #expect(Set(ids).count == ids.count)
    }

    @Test("Format IDs are unique within each camera")
    func uniqueFormatIDs() {
        for cam in CinemaLibrary.all {
            let ids = cam.formats.map { $0.id }
            #expect(Set(ids).count == ids.count, "\(cam.id) has duplicate format ids")
        }
    }

    @Test("The newly-added bodies are present")
    func newBodiesPresent() {
        let expected = ["red_vraptor_vv", "red_komodo_x", "pana_dxl2",
                        "sony_fx3", "sony_a1", "lumix_s1h", "lumix_gh7",
                        "zcam_e2_f8", "kine_mavo_edge_8k", "fuji_gfx_eterna55"]
        let ids = Set(CinemaLibrary.all.map { $0.id })
        for id in expected { #expect(ids.contains(id), "missing \(id)") }
    }
}

@Suite("Color pipeline coverage")
struct ColorPipelineCoverageTests {

    /// Expected log curve per camera id, by manufacturer family.
    private func expectedCurve(for cam: CinemaCamera) -> CameraLogCurve {
        switch cam.manufacturer {
        case "ARRI":        return cam.id == "alexa35" ? .logC4 : .logC3
        case "RED",
             "Panavision",
             "Kinefinity":  return .log3G10
        case "Blackmagic":  return .bmFilmGen5
        case "Sony",
             "Z CAM":       return .sLog3
        case "Canon":       return .cLog2
        case "Panasonic":   return .vLog
        case "Fujifilm":    return .fLog2
        default:            return .logC3
        }
    }

    @Test("Every camera resolves to its expected manufacturer log curve")
    func everyCameraHasCorrectCurve() {
        for cam in CinemaLibrary.all {
            let profile = CameraColorLibrary.profile(for: cam.id)
            #expect(profile.logCurve == expectedCurve(for: cam),
                    "\(cam.id) expected \(expectedCurve(for: cam)) got \(profile.logCurve)")
        }
    }

    @Test("Every camera's log curve has a bundled Apple Log transform (except identity)")
    func everyCurveHasTransformLUT() {
        for cam in CinemaLibrary.all {
            let curve = CameraColorLibrary.profile(for: cam.id).logCurve
            if curve != .appleLog {
                #expect(curve.appleLogTransformLUTName != nil, "\(cam.id) curve \(curve)")
            }
        }
    }

    @Test("Every camera reports a non-empty color gamut label")
    func gamutLabelsPresent() {
        for cam in CinemaLibrary.all {
            #expect(!CameraColorLibrary.profile(for: cam.id).colorGamut.isEmpty, "\(cam.id)")
        }
    }
}
