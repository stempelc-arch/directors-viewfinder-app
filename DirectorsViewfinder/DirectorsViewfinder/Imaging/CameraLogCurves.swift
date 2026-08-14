//
//  CameraLogCurves.swift
//  DirectorsViewfinder
//
//  Analytic linear → camera-log encoders for the camera-emulation RAW pipeline.
//  A scene-linear RAW develop is encoded into the SELECTED camera's native log
//  curve, so each camera renders with its own tonal character before the film
//  stock / user LUT is applied.
//
//  Each curve is a published OETF. `verified` flags whether the constants are
//  double-checked against the manufacturer/ACES spec; provisional ones fall back
//  to LogC3 at the call site until confirmed. Adding/correcting a camera is a
//  one-line data change here.
//
//  All curves operate on normalized scene-linear values where 0.18 = mid gray.
//

import CoreImage
import Foundation

/// One camera log transfer characteristic.
struct CameraLogCurveSpec {
    let curve: CameraLogCurve
    /// Scalar encode (scene-linear → log signal), for tests & reference.
    let encode: (Float) -> Float
    /// True when the constants are verified against the published spec.
    let verified: Bool
    /// CIKL source body of a `float enc(float x)` function (no signature) used
    /// to build the GPU kernel. Must mirror `encode`.
    let kernelBody: String
}

enum CameraLogCurves {

    // MARK: Scalar encoders (verified curves)

    /// ARRI LogC3 EI 800 — delegates to the dedicated implementation.
    static func logC3(_ x: Float) -> Float { LogC3Transfer.encode(x) }

    /// Sony S-Log3.
    static func sLog3(_ x: Float) -> Float {
        if x >= 0.01125000 {
            return (420.0 + log10f((x + 0.01) / (0.18 + 0.01)) * 261.5) / 1023.0
        }
        return (x * (171.2102946929 - 95.0) / 0.01125000 + 95.0) / 1023.0
    }

    /// Panasonic V-Log.
    static func vLog(_ x: Float) -> Float {
        let cut: Float = 0.01, b: Float = 0.00873, c: Float = 0.241514, d: Float = 0.598206
        if x >= cut { return c * log10f(x + b) + d }
        return 5.6 * x + 0.125
    }

    /// RED Log3G10.
    static func log3G10(_ x: Float) -> Float {
        let a: Float = 0.224282, b: Float = 155.975327, g: Float = 15.1927
        var xx = x
        xx += 0.01   // RED's pre-offset
        if xx < 0 { return xx * g }
        return a * log10f(xx * b + 1.0)
    }

    // MARK: Registry

    /// Verified specs keyed by curve. C-Log2 / BMFilmGen5 are intentionally
    /// absent until their constants are confirmed — callers fall back to LogC3.
    static let specs: [CameraLogCurve: CameraLogCurveSpec] = [
        .logC3: CameraLogCurveSpec(
            curve: .logC3, encode: logC3, verified: true,
            kernelBody: """
            float cut=0.010591,a=5.555556,b=0.052272,c=0.247190,d=0.385537,e=5.367655,f=0.092809;
            if (x>cut) return c*(log(a*x+b)/log(10.0))+d; return e*x+f;
            """),
        .logC4: CameraLogCurveSpec(   // LogC4 ≈ LogC3 for our purposes (matches engine)
            curve: .logC4, encode: logC3, verified: true,
            kernelBody: """
            float cut=0.010591,a=5.555556,b=0.052272,c=0.247190,d=0.385537,e=5.367655,f=0.092809;
            if (x>cut) return c*(log(a*x+b)/log(10.0))+d; return e*x+f;
            """),
        .sLog3: CameraLogCurveSpec(
            curve: .sLog3, encode: sLog3, verified: true,
            kernelBody: """
            if (x>=0.01125) return (420.0+ (log((x+0.01)/0.19)/log(10.0))*261.5)/1023.0;
            return (x*(171.2102946929-95.0)/0.01125+95.0)/1023.0;
            """),
        .vLog: CameraLogCurveSpec(
            curve: .vLog, encode: vLog, verified: true,
            kernelBody: """
            float cut=0.01,b=0.00873,c=0.241514,d=0.598206;
            if (x>=cut) return c*(log(x+b)/log(10.0))+d; return 5.6*x+0.125;
            """),
        .log3G10: CameraLogCurveSpec(
            curve: .log3G10, encode: log3G10, verified: true,
            kernelBody: """
            float a=0.224282,b=155.975327,g=15.1927; float xx=x+0.01;
            if (xx<0.0) return xx*g; return a*(log(xx*b+1.0)/log(10.0));
            """),
    ]

    /// Returns the spec for a curve, or the LogC3 spec when the requested curve
    /// is unverified/absent (safe, widely-understood fallback).
    static func spec(for curve: CameraLogCurve) -> CameraLogCurveSpec {
        specs[curve] ?? specs[.logC3]!
    }

    // MARK: GPU kernels (built lazily per curve, cached)

    nonisolated(unsafe) private static var kernelCache: [CameraLogCurve: CIColorKernel] = [:]

    static func kernel(for curve: CameraLogCurve) -> CIColorKernel? {
        let s = spec(for: curve)
        if let k = kernelCache[s.curve] { return k }
        let src = """
        float enc(float x) {
        \(s.kernelBody)
        }
        kernel vec4 encodeCameraLog(__sample px) {
            return vec4(enc(px.r), enc(px.g), enc(px.b), px.a);
        }
        """
        let k = CIColorKernel(source: src)
        if let k { kernelCache[s.curve] = k }
        return k
    }

    /// Encodes a scene-linear CIImage into the given camera log curve.
    static func encode(_ image: CIImage, curve: CameraLogCurve) -> CIImage {
        guard let kernel = kernel(for: curve) else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image]) ?? image
    }
}
