//
//  ColdStartWarmer.swift
//  DirectorsViewfinder
//
//  Primes the heavy, one-time caches the viewfinder + LUT UI hit on FIRST use, off the
//  main thread at launch — so the first cold-start lens/LUT interaction isn't paying for
//  bundle scans, cube parsing, and Core Image / Metal shader compilation all at once
//  (which is what made the very first run after a fresh launch feel laggy; warm runs were
//  already smooth because these caches were populated).
//
//  Everything touched here is thread-safe to prime off-main: `LUTLibrary` is lock-guarded,
//  `LutCatalog.sections` is a thread-safe static `let`, and `LutPreviewRenderer` is
//  explicitly safe to call off the main thread. Results are discarded — the point is the
//  side effect of populating the shared caches and compiling the GPU kernels.
//

import CoreImage
import Metal
import UIKit

enum ColdStartWarmer {

    private static let lock = NSLock()
    private static var didWarm = false

    /// Kicks the warmup on a low-priority background task. Idempotent — safe to call more
    /// than once (only the first call does work). Call once at app launch.
    static func warmInBackground() {
        lock.lock()
        let already = didWarm
        didWarm = true
        lock.unlock()
        guard !already else { return }
        // .userInitiated, not .utility: the viewfinder's onAppear forces the same
        // LutCatalog/LUTLibrary statics on the MAIN thread moments after launch
        // (applyDefaultLookOnOpen). Statics are dispatch_once — if a low-priority
        // warmer thread starts the build first, main blocks behind it (priority
        // inversion). Camera setup runs on its own userInteractive queues and is
        // not starved by this.
        Task.detached(priority: .userInitiated) { warm() }
    }

    /// The actual priming. Synchronous; runs on whatever queue calls it (a background task
    /// in production). Exposed for tests.
    static func warm() {
        // 1. LUT discovery (bundle scans + user-dir enumeration) + the catalog static build.
        _ = LUTLibrary.all()
        let catalog = LutCatalog.allLUTs

        // 2. Parse + cache every bundled look cube. `LUTLibrary.cube(for:)` is globally
        //    cached, so the first time a user previews/applies any look it's already parsed.
        for item in catalog { _ = LUTLibrary.cube(for: item) }

        // 3. Warm the conform transform cubes the live pipeline reads (OS file cache + the
        //    parse code path), covering the common Apple Log → display/log conforms.
        for name in ["AppleLog_to_Rec709", "AppleLog_to_LogC3",
                     "AppleLog_to_Cineon", "AppleLog_to_FLog2"] {
            _ = ColorPipelineEngine.transformLUT(named: name)
        }

        // 4. A full preview render of one look loads the bundled test frame and runs the
        //    shared grade pipeline through a CIContext + CIColorCube — compiling the Core
        //    Image kernel and caching the preview image.
        if let first = catalog.first { _ = LutPreviewRenderer.preview(for: first) }

        // 5. Compile the CIColorCube kernel on the SAME kind of Metal-backed CIContext the
        //    live preview (LUTMTKView) uses, so the first graded video frame doesn't stall
        //    on shader compilation.
        warmMetalColorCube(using: catalog.first)
    }

    /// Runs a tiny CIColorCube render on a Metal CIContext to force the kernel compile that
    /// the live LUT preview would otherwise pay for on its first frame.
    private static func warmMetalColorCube(using item: LUTItem?) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let item, let cube = LUTLibrary.cube(for: item) else { return }
        let ctx = CIContext(mtlDevice: device, options: [.workingColorSpace: NSNull()])
        let src = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let out = LUTLoader.apply(cube, to: src)
        _ = ctx.createCGImage(out, from: out.extent)
    }
}
