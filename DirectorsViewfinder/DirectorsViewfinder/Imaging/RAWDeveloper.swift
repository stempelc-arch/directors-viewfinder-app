//
//  RAWDeveloper.swift
//  DirectorsViewfinder
//
//  Develops RAW (DNG) masters on demand. v1 captures RAW so the saved file is
//  the clean sensor signal — never a tone-mapped JPEG. This developer turns a
//  DNG into a neutral, ungraded working image that the grade pipeline
//  (AppleLog→LogC3→film LUT) can be applied to, matching the live preview's
//  intent.
//
//  We deliberately produce a FLAT development (no auto-tone, no Apple smart
//  rendering) so the film-print LUTs receive a predictable, low-contrast signal
//  rather than a display-baked one. Develop-on-demand: nothing is cached to
//  disk; the DNG stays the single master.
//

import CoreImage
import UIKit
import UniformTypeIdentifiers

enum RAWDeveloper {

    /// Linear working-space context. Rendering RAW through a LINEAR color space
    /// is what guarantees the develop is genuinely scene-linear (not display
    /// gamma) before we apply a log curve — the earlier washed-out grade came
    /// from log-encoding an already-curved signal.
    private static let linearContext: CIContext = {
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        return CIContext(options: [
            .cacheIntermediates: false,
            .workingColorSpace: space,
            .outputColorSpace: space
        ])
    }()

    /// Develops DNG bytes into an UNMANAGED SCENE-LINEAR CIImage (highlights > 1.0
    /// preserved, no color-space tag so downstream kernels read raw float values).
    ///
    /// IMPORTANT (proven on device): we DO NOT
    /// synthesize Apple Log here anymore. The old path encoded a synthesized Apple
    /// Log and then ran AppleLog→LogC3 — but that transform LUT is calibrated for
    /// the HARDWARE sensor's Apple Log code values, not our re-derived ones, so it
    /// mapped the image into a flat, washed-out LogC3 (visible as the milky "1 ·
    /// LogC3" stage). Instead `LogPipeline` now encodes this scene-linear develop
    /// DIRECTLY to the log space the grade needs (LogC3 for film stocks) via the
    /// analytic LogC3Transfer, which is calibrated for scene-linear input. Develop
    /// (linear) → LogC3 → film LUT.
    static func developCIImage(from dngData: Data, whiteBalanceKelvin: Double? = nil) -> CIImage? {
        guard let linear = developLinear(from: dngData, whiteBalanceKelvin: whiteBalanceKelvin) else { return nil }
        // Strip the color tag so downstream log kernels read the raw float values
        // unclamped (extended-range highlights preserved).
        return unmanagedLinear(linear) ?? linear
    }

    /// Re-wraps a (possibly extended-range) linear CIImage WITHOUT a color-space
    /// tag, so a downstream kernel reads the literal float values rather than a
    /// clamped, color-managed conversion. Renders via the extended-linear context
    /// to a 16-bit-float-capable CGImage that keeps values above 1.0, then makes a
    /// CIImage from it with `.colorSpace: NSNull()` to suppress re-management.
    private static func unmanagedLinear(_ image: CIImage) -> CIImage? {
        let ext = image.extent
        guard !ext.isInfinite, ext.width > 0, ext.height > 0 else { return nil }
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        // RGBAh (16-bit half float) preserves the extended highlight range that
        // RGBA8 would clip. createCGImage with an explicit extended space keeps the
        // >1.0 values intact in the rendered buffer.
        guard let cg = linearContext.createCGImage(image, from: ext,
                                                   format: .RGBAh,
                                                   colorSpace: space) else { return nil }
        // Re-wrap with NO color management so the next kernel reads raw floats.
        return CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
    }

    /// Develops to a scene-linear, correctly-oriented CIImage.
    ///
    /// CIRAWFilter already honors the DNG's EXIF orientation in `outputImage`
    /// (its `orientation` property defaults to the container's tag). We must NOT
    /// re-apply orientation ourselves — doing so rotated the image a second time
    /// (90°+90° = 180° = upside down, which is the bug we hit). Exposed for
    /// callers/tests wanting the raw linear signal.
    static func developLinear(from dngData: Data, whiteBalanceKelvin: Double? = nil) -> CIImage? {
        // Use the DNG-specific UTI as the hint. The generic `public.camera-raw-
        // image` supertype is REJECTED by the decoder ("not specifying image
        // format"), which spammed errors and failed the develop. DNG is
        // `com.adobe.raw-image`. Fall back to nil (auto-detect from the data).
        let dngType = UTType("com.adobe.raw-image")?.identifier
        let filter = dngType.flatMap { CIRAWFilter(imageData: dngData, identifierHint: $0) }
            ?? CIRAWFilter(imageData: dngData, identifierHint: nil)
        guard let filter else { return nil }
        configureNeutral(filter, whiteBalanceKelvin: whiteBalanceKelvin)
        return filter.outputImage
    }

    /// Develops DNG bytes into an upright UIImage for an UNGRADED display preview.
    /// The develop is scene-linear (dark/contrasty if shown raw), so we encode a
    /// LogC3 curve for a viewable flat log preview. Graded display goes through
    /// CaptureRenderer → LogPipeline, which takes the scene-linear develop and
    /// encodes the correct log space for the chosen grade.
    static func developUIImage(from dngData: Data, whiteBalanceKelvin: Double? = nil) -> UIImage? {
        guard let linear = developCIImage(from: dngData, whiteBalanceKelvin: whiteBalanceKelvin) else { return nil }
        let logc3 = LogC3Transfer.encodeToLogC3(linear)
        guard let cg = linearContext.createCGImage(logc3, from: logc3.extent) else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }

    /// Develops a DNG file at a URL.
    static func developUIImage(at url: URL, whiteBalanceKelvin: Double? = nil) -> UIImage? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return developUIImage(from: data, whiteBalanceKelvin: whiteBalanceKelvin)
    }

    /// Neutral, EDR-preserving development. The earlier washed-out look came from
    /// developing in SDR: `extendedDynamicRangeAmount` defaults to 0 (SDR), so the
    /// filter CLAMPED highlights to ~1.0 and the sunny window flattened to a muddy
    /// mid-gray. Re-encoding that to Apple Log gave a flat ~0.5 the film LUT could
    /// not recover (diagnosed via [DevDiag]: develop avg ~0.4, no highlight energy).
    ///
    /// The fix: ask for the FULL dynamic range present in the file
    /// (`extendedDynamicRangeAmount = 1`) so highlights survive as genuine
    /// scene-linear values above 1.0. We still keep tone/gamut neutral so the grade
    /// — not the developer — defines the creative look; EDR only restores range,
    /// not a baked tone curve. Guarded per-property since not all keys are honoured
    /// on every RAW source.
    private static func configureNeutral(_ filter: CIRAWFilter, whiteBalanceKelvin: Double? = nil) {
        filter.isLensCorrectionEnabled = true        // geometry correction only
        filter.extendedDynamicRangeAmount = 1.0       // KEEP highlights (was SDR=0)
        filter.boostAmount = 0                        // no global tone boost
        filter.boostShadowAmount = 0                  // no shadow lift
        filter.isGamutMappingEnabled = false          // no creative gamut squeeze

        // WHITE BALANCE — automatic, per shot, behind the scenes. The film-print
        // LUT expects a NEUTRAL signal. CIRAWFilter's neutralTemperature/Tint
        // DEFAULT to the per-frame AS-SHOT white balance (set from the camera
        // calibration DB at init), which is already the metered neutral for that
        // scene. So by simply NOT overriding them, every develop is neutralized to
        // its own scene: a tungsten room and a daylight exterior each come out
        // neutral, same-scene captures match, and the LUT output is consistent —
        // with zero user intervention. This is the correct, intended default.
        //
        // An explicit Kelvin override is still honoured (tests / any future manual
        // mode); when nil we leave the as-shot per-frame neutral untouched.
        if let k = whiteBalanceKelvin {
            filter.neutralTemperature = Float(k)
            filter.neutralTint = 0
        }
        // else: leave neutralTemperature/neutralTint at their as-shot defaults
        // (the per-frame automatic neutral white balance).
    }
}
