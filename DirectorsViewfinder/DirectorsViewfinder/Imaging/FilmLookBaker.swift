//
//  FilmLookBaker.swift
//  DirectorsViewfinder
//
//  In-app port of the `genlook` recipe: bake a SCENE-REFERRED LUT (one that expects a log
//  signal — LogC3, Cineon, S-Log3, F-Log2, … — and outputs a DISPLAY image) into a
//  DISPLAY-referred "Look" cube that applies directly to the iPhone's PROCESSED feed.
//
//  This is what makes a user-uploaded film/log LUT "just work" on the iPhone: instead of
//  feeding the phone's auto-exposed signal into a finishing LUT (fragile), we re-author the
//  LUT to accept a Rec.709 display image.
//
//  Recipe (identical to /tmp/genlook.swift, all derived — no hand-tuned values):
//    for each Rec.709 display grid code →
//      Rec.709 inverse-OETF → display-linear →
//      the LUT's INPUT-log encode → trilinear-sample the LUT (its colour + tone) →
//      normalize: PER-CHANNEL black subtract (neutral blacks) + a SINGLE neutral gain to
//      full range (preserves the stock's white-point chromaticity).
//  Output declares `# Input: Rec.709` so the classifier routes it through the processed feed.
//

import Foundation

enum FilmLookBaker {

    private static func clamp01(_ v: Float) -> Float { min(max(v, 0), 1) }

    /// Scalar OETF (scene-linear → the given log signal), shared with the live pipeline's
    /// transfers so the bake matches every other render exactly.
    private static func encode(_ L: Float, _ space: LogInputSpace) -> Float {
        switch space {
        case .cineon:   return CineonTransfer.encode(L)
        case .logC3:    return LogC3Transfer.encode(L)
        case .fLog2:    return FLog2Transfer.encode(L)
        case .sLog3:    return SLog3Transfer.encode(L)
        case .log3G10:  return Log3G10Transfer.encode(L)
        case .vLog:     return VLogTransfer.encode(L)
        case .appleLog: return AppleLogTransfer.encode(L)
        case .rec709:   return Rec709Transfer.encode(L)
        }
    }

    /// Trilinear sample of an RGBA-float cube (r fastest, index `(r + g*n + b*n*n)*4`).
    private static func sample(_ f: UnsafeBufferPointer<Float>, _ n: Int,
                               _ cr: Float, _ cg: Float, _ cb: Float) -> (Float, Float, Float) {
        func ax(_ c: Float) -> (Int, Int, Float) {
            let x = clamp01(c) * Float(n - 1); let i = Int(x); return (i, min(i + 1, n - 1), x - Float(i))
        }
        let (r0, r1, fr) = ax(cr), (g0, g1, fg) = ax(cg), (b0, b1, fb) = ax(cb)
        func at(_ r: Int, _ g: Int, _ b: Int) -> (Float, Float, Float) {
            let e = (r + g * n + b * n * n) * 4; return (f[e], f[e + 1], f[e + 2])
        }
        func lerp(_ a: (Float, Float, Float), _ b: (Float, Float, Float), _ t: Float) -> (Float, Float, Float) {
            (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
        }
        let c00 = lerp(at(r0, g0, b0), at(r1, g0, b0), fr), c10 = lerp(at(r0, g1, b0), at(r1, g1, b0), fr)
        let c01 = lerp(at(r0, g0, b1), at(r1, g0, b1), fr), c11 = lerp(at(r0, g1, b1), at(r1, g1, b1), fr)
        return lerp(lerp(c00, c10, fg), lerp(c01, c11, fg), fb)
    }

    /// Bake the base LUT at `baseURL` (which expects `input` log) into a Rec.709-display
    /// "Look" cube. Returns the `.cube` text, or nil if the base can't be parsed as 3D.
    static func bakeLookText(baseURL: URL, input: LogInputSpace, title: String) -> String? {
        guard let cube = LUTLoader.parseCube(at: baseURL), cube.dimension >= 2 else { return nil }
        let n = cube.dimension
        return cube.data.withUnsafeBytes { raw -> String in
            let f = raw.bindMemory(to: Float.self)
            // The base's own diffuse black (display-linear 0) and reference white (1).
            let bp = sample(f, n, encode(0, input), encode(0, input), encode(0, input))
            let wp = sample(f, n, encode(1, input), encode(1, input), encode(1, input))
            let meanBlack = (bp.0 + bp.1 + bp.2) / 3, meanWhite = (wp.0 + wp.1 + wp.2) / 3
            let gain = 1 / max(meanWhite - meanBlack, 1e-4)
            func norm(_ v: Float, _ b: Float) -> Float { clamp01((v - b) * gain) }

            var out = "TITLE \"\(title)\"\n# Input: Rec.709\n# Source: \(input.displayName)\n"
            out += "# Imported \(input.displayName) LUT baked to a display-referred Look (DirectorsViewfinder).\n"
            out += "LUT_3D_SIZE \(n)\nLUT_3D_INPUT_RANGE 0.0 1.0\n\n"
            for idx in 0..<(n * n * n) {
                let r = idx % n, g = (idx / n) % n, b = idx / (n * n)
                let Lr = Rec709Transfer.decode(Float(r) / Float(n - 1))
                let Lg = Rec709Transfer.decode(Float(g) / Float(n - 1))
                let Lb = Rec709Transfer.decode(Float(b) / Float(n - 1))
                let p = sample(f, n, encode(Lr, input), encode(Lg, input), encode(Lb, input))
                out += String(format: "%.6f %.6f %.6f\n", norm(p.0, bp.0), norm(p.1, bp.1), norm(p.2, bp.2))
            }
            return out
        }
    }
}
