//
//  AnamorphicEngineTests.swift
//  DirectorsViewfinderTests
//
//  Locks the lens-driven anamorphic model: the lens owns the squeeze, the camera
//  must offer a matching recording mode (the hard lock), and the desqueezed
//  aspect math + valid-ratio set are correct. Pure logic — no UI, no AVFoundation.
//

import Testing
@testable import DirectorsViewfinder

private func anaLens(_ squeeze: Double) -> Lens {
    Lens(name: "Test Ana", manufacturer: "Test", focalLengthMM: 50,
         maxAperture: 2.3, minAperture: 22, isAnamorphic: true, anamorphicSqueeze: squeeze)
}

private func sphericalLens() -> Lens {
    Lens(name: "Test Prime", manufacturer: "Test", focalLengthMM: 50,
         maxAperture: 2.0, minAperture: 22)
}

private func fmt(_ id: String, w: Double, h: Double, squeeze: Double) -> RecordingFormat {
    RecordingFormat(id: id, name: id, activeWidthMM: w, activeHeightMM: h, squeeze: squeeze)
}

private func camera(_ formats: [RecordingFormat]) -> CinemaCamera {
    CinemaCamera(id: "testcam", manufacturer: "Test", name: "Test Cam",
                 fullSensorWidthMM: 36, fullSensorHeightMM: 24, formats: formats)
}

@Suite("AnamorphicEngine – squeeze source of truth")
struct AnamorphicSqueezeSourceTests {

    @Test("Spherical / nil lens → squeeze 1.0; anamorphic lens → its squeeze")
    func effectiveSqueeze() {
        #expect(AnamorphicEngine.effectiveSqueeze(lens: nil) == 1.0)
        #expect(AnamorphicEngine.effectiveSqueeze(lens: sphericalLens()) == 1.0)
        #expect(AnamorphicEngine.effectiveSqueeze(lens: anaLens(2.0)) == 2.0)
        // isAnamorphic but squeeze ≤ 1 is treated as spherical (defensive).
        let weird = Lens(name: "x", manufacturer: "y", focalLengthMM: 50,
                         maxAperture: 2, minAperture: 22, isAnamorphic: true, anamorphicSqueeze: 1.0)
        #expect(AnamorphicEngine.effectiveSqueeze(lens: weird) == 1.0)
    }

    @Test("squeezeMatches absorbs 1.3 vs 1.33 labeling but rejects different modes")
    func squeezeMatches() {
        #expect(AnamorphicEngine.squeezeMatches(1.3, 1.33))
        #expect(AnamorphicEngine.squeezeMatches(2.0, 2.0))
        #expect(!AnamorphicEngine.squeezeMatches(1.3, 1.5))
        #expect(!AnamorphicEngine.squeezeMatches(1.8, 2.0))
    }

    @Test("projectSqueeze: shared anamorphic → that value; mixed/none → 1.0")
    func projectSqueeze() {
        #expect(AnamorphicEngine.projectSqueeze(lenses: []) == 1.0)
        #expect(AnamorphicEngine.projectSqueeze(lenses: [sphericalLens()]) == 1.0)
        #expect(AnamorphicEngine.projectSqueeze(lenses: [sphericalLens(), anaLens(2.0)]) == 2.0)
        // Conflicting anamorphic squeezes → unconstrained at project level.
        #expect(AnamorphicEngine.projectSqueeze(lenses: [anaLens(2.0), anaLens(1.3)]) == 1.0)
    }
}

@Suite("AnamorphicEngine – camera/lens hard lock")
struct AnamorphicHardLockTests {

    private let cam = camera([
        fmt("sph_169", w: 24.89, h: 14.00, squeeze: 1.0),
        fmt("sph_og",  w: 27.99, h: 19.22, squeeze: 1.0),
        fmt("ana2x",   w: 20.22, h: 16.95, squeeze: 2.0),
        fmt("ana13",   w: 24.89, h: 14.00, squeeze: 1.3),
    ])

    @Test("compatibleFormats returns only modes matching the squeeze")
    func compatibleFormats() {
        #expect(AnamorphicEngine.compatibleFormats(camera: cam, squeeze: 1.0).count == 2)
        let two = AnamorphicEngine.compatibleFormats(camera: cam, squeeze: 2.0)
        #expect(two.count == 1 && two.first?.id == "ana2x")
        // 1.33 lens still finds the 1.3 mode (tolerance).
        #expect(AnamorphicEngine.compatibleFormats(camera: cam, squeeze: 1.33).first?.id == "ana13")
        #expect(AnamorphicEngine.compatibleFormats(camera: cam, squeeze: 1.5).isEmpty)
    }

    @Test("cameraSupports reflects whether any matching mode exists")
    func cameraSupports() {
        #expect(AnamorphicEngine.cameraSupports(cam, squeeze: 2.0))
        #expect(AnamorphicEngine.cameraSupports(cam, squeeze: 1.3))
        #expect(!AnamorphicEngine.cameraSupports(cam, squeeze: 1.5))
    }

    @Test("bestFormat keeps a compatible current, else switches, else nil")
    func bestFormat() {
        let current = cam.formats.first { $0.id == "ana2x" }!
        // Keep when still compatible.
        #expect(AnamorphicEngine.bestFormat(camera: cam, squeeze: 2.0, keeping: current)?.id == "ana2x")
        // Switch when the current mode is the wrong squeeze.
        #expect(AnamorphicEngine.bestFormat(camera: cam, squeeze: 1.3, keeping: current)?.id == "ana13")
        // nil when nothing fits.
        #expect(AnamorphicEngine.bestFormat(camera: cam, squeeze: 1.5, keeping: current) == nil)
    }
}

@Suite("AnamorphicEngine – desqueezed aspect")
struct AnamorphicAspectTests {

    @Test("desqueezedRatio = (w/h)·squeeze")
    func desqueezedRatio() {
        // 6:5 area (≈1.193) × 2× ≈ 2.39
        let sixFive = fmt("ana", w: 20.22, h: 16.95, squeeze: 2.0)
        #expect(abs(AnamorphicEngine.desqueezedRatio(format: sixFive, squeeze: 2.0) - 2.386) < 0.01)
        // 4:3 area × 2× ≈ 2.66
        let fourThree = fmt("ana", w: 23.76, h: 17.82, squeeze: 2.0)
        #expect(abs(AnamorphicEngine.desqueezedRatio(format: fourThree, squeeze: 2.0) - 2.667) < 0.01)
    }

    @Test("validAspectRatios caps at the desqueeze and leads with the native")
    func validAspectRatios() {
        // 2.66 native is not in the standard list → synthesized, widest-first.
        let v = AnamorphicEngine.validAspectRatios(forDesqueeze: 2.667)
        #expect(abs((v.first?.ratio ?? 0) - 2.667) < 0.01)
        #expect(v.allSatisfy { $0.ratio <= 2.667 + 0.03 })
        // Ultra Panavision 2.76 is wider than the desqueeze → excluded.
        #expect(!v.contains { $0.id == "2.76" })
        // A 2.40 native matches an existing standard ratio → no synthetic entry.
        let v240 = AnamorphicEngine.validAspectRatios(forDesqueeze: 2.40)
        #expect(v240.contains { $0.id == "2.40" })
        #expect(!v240.contains { $0.id.hasPrefix("ana") })
    }

    @Test("resolveAspect round-trips standard and native ids")
    func resolveAspect() {
        #expect(AnamorphicEngine.resolveAspect(id: "2.39")?.id == "2.39")
        let native = AnamorphicEngine.nativeAspect(2.667)
        #expect(abs((AnamorphicEngine.resolveAspect(id: native.id)?.ratio ?? 0) - 2.667) < 0.01)
        #expect(AnamorphicEngine.resolveAspect(id: "bogus") == nil)
    }
}

@Suite("AnamorphicEngine – library invariants")
struct AnamorphicLibraryInvariantTests {

    @Test("Every anamorphic format desqueezes to a real scope ratio (2.2–2.8)")
    func libraryFormatsAreConsistent() {
        // Anamorphic capture areas must be tall enough (6:5 / 4:3 / 16:9) that
        // area × squeeze lands on a real scope ratio — NOT the wide spherical
        // window + a squeeze tag (which produced 1.86 / 3.79 desqueezes).
        for cam in CinemaLibrary.all {
            for f in cam.formats where f.squeeze > 1.0 {
                let desq = AnamorphicEngine.desqueezedRatio(format: f, squeeze: f.squeeze)
                #expect(desq >= 2.2 && desq <= 2.8,
                        "\(cam.id)/\(f.id) desqueeze \(desq) is not a real scope ratio")
                let valid = AnamorphicEngine.validAspectRatios(forDesqueeze: desq)
                #expect(valid.contains { abs($0.ratio - desq) <= 0.03 },
                        "\(cam.id)/\(f.id) native \(desq) missing from valid set")
            }
        }
    }

    @Test("Common anamorphic squeezes are shootable on at least one library camera")
    func commonSqueezesHaveACamera() {
        for squeeze in [1.3, 1.8, 2.0] {
            #expect(CinemaLibrary.all.contains { AnamorphicEngine.cameraSupports($0, squeeze: squeeze) },
                    "no library camera offers a \(squeeze)× mode")
        }
    }
}

@Suite("Anamorphic – coverage against the taller capture area")
struct AnamorphicCoverageTests {

    // A 4:3 Super35 anamorphic capture area (taller than a 16:9 spherical window).
    private let ana43 = fmt("s35_ana43", w: 23.76, h: 17.82, squeeze: 2.0)

    @Test("A large image circle covers the taller anamorphic area (>100%)")
    func coversTallerArea() {
        // diag(23.76,17.82) ≈ 29.7mm
        let r = CoverageResult.compute(imageCircleMM: 34.0, format: ana43)
        #expect(!r.hasVignetting)
        #expect(r.coveragePct > 110 && r.coveragePct < 120)
    }

    @Test("A too-small image circle vignettes on the taller anamorphic area")
    func vignettesWhenSmall() {
        let r = CoverageResult.compute(imageCircleMM: 28.0, format: ana43)
        #expect(r.hasVignetting)
        #expect(r.coveragePct < 100)
    }
}

@Suite("FOVEngine – lens-driven squeeze override")
struct FOVSqueezeOverrideTests {

    @Test("squeeze override equals the format-squeeze result when they agree")
    func overrideMatchesFormat() {
        let f = RecordingFormat(id: "t", name: "t", activeWidthMM: 24.89, activeHeightMM: 13.37, squeeze: 2.0)
        let viaFormat = FOVEngine.cinemaCameraHFOV(format: f, focalLengthMM: 40, aspectRatio: .standard)
        let viaOverride = FOVEngine.cinemaCameraHFOV(format: f, focalLengthMM: 40, aspectRatio: .standard, squeeze: 2.0)
        #expect(abs(viaFormat - viaOverride) < 0.0001)
    }

    @Test("A 2× ana lens widens HFOV like a half-focal spherical lens")
    func anaWidensLikeShorterSpherical() {
        let f = RecordingFormat(id: "t", name: "t", activeWidthMM: 24.89, activeHeightMM: 13.37, squeeze: 1.0)
        let ana50 = FOVEngine.cinemaCameraHFOV(format: f, focalLengthMM: 50, aspectRatio: .standard, squeeze: 2.0)
        let spherical25 = FOVEngine.cinemaCameraHFOV(format: f, focalLengthMM: 25, aspectRatio: .standard, squeeze: 1.0)
        #expect(abs(ana50 - spherical25) < 0.001)
    }
}
