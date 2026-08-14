//
//  LUTLibrary.swift
//  DirectorsViewfinder
//
//  Discovers bundled and user-imported .cube LUTs and caches parsed cubes.
//

import CoreImage
import Foundation

struct LUTItem: Identifiable, Hashable {
    let id: String          // filename
    let displayName: String
    let url: URL
    let isUserImported: Bool

    static func == (l: LUTItem, r: LUTItem) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

enum LUTLibrary {

    /// "None" sentinel for the picker.
    static let none = LUTItem(id: "__none__", displayName: "None",
                              url: URL(fileURLWithPath: "/"), isUserImported: false)

    /// User LUTs live here so imports persist across launches.
    static var userLUTDir: URL {
        let dir = CaptureStore.documents.appendingPathComponent("LUTs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // Memoized result of `all()`. The bundle contents are fixed for the process
    // lifetime and the user-LUT directory only changes on import/delete, so we cache
    // the scan (3 bundle resource lookups + a filesystem directory enumeration) and
    // invalidate explicitly. `all()` is called PER FRAME on the video queue (via the
    // pipeline's grade resolution) and repeatedly from SwiftUI bodies, so the uncached
    // I/O was a real hot-path drain. Lock-guarded — `all()` runs off the main thread.
    private static var allCache: [LUTItem]?
    private static let allCacheLock = NSLock()

    /// Drops the memoized `all()` list so the next call rescans. Call after importing
    /// or deleting a user LUT. Thread-safe.
    static func invalidateAll() {
        allCacheLock.lock()
        allCache = nil
        allCacheLock.unlock()
    }

    /// Bundled .cube files (subdirectory "LUTs") plus any user imports. Memoized;
    /// call `invalidateAll()` after a user import/delete to force a rescan.
    static func all() -> [LUTItem] {
        allCacheLock.lock()
        let cached = allCache
        allCacheLock.unlock()
        if let cached { return cached }

        let items = scanAll()

        allCacheLock.lock()
        allCache = items
        allCacheLock.unlock()
        return items
    }

    private static func scanAll() -> [LUTItem] {
        var items: [LUTItem] = [none]

        // The "LUTs" subdirectory holds the creative-look cubes in a folder-reference
        // build. In a SYNCHRONIZED-GROUP (flat) build it collapses to bundle root and
        // `urls(subdirectory:"LUTs")` returns an EMPTY array (not nil), so a plain `??`
        // never falls through — which silently dropped every creative-look capture grade
        // (GradeRenderer couldn't re-resolve the id → rendered clean). Guard on `.isEmpty`
        // like the FilmEmulations scan below, and from root skip only the `_to_` transform
        // utilities (film/Fuji stocks are added by the FilmEmulations scan).
        var bundled = Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: "LUTs") ?? []
        if bundled.isEmpty {
            bundled = (Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: nil) ?? [])
                .filter { !$0.lastPathComponent.contains("_to_") }
        }
        for url in bundled.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            items.append(LUTItem(id: url.lastPathComponent,
                                 displayName: prettyName(url),
                                 url: url, isUserImported: false))
        }

        if let userFiles = try? FileManager.default.contentsOfDirectory(
            at: userLUTDir, includingPropertiesForKeys: nil) {
            for url in userFiles where url.pathExtension.lowercased() == "cube" {
                items.append(LUTItem(id: url.lastPathComponent,
                                     displayName: prettyName(url),
                                     url: url, isUserImported: true))
            }
        }

        // Film-emulation cubes live in their own bundle subdirectory and aren't
        // picked up by the scans above. Scan the WHOLE FilmEmulations folder so
        // every bundled film/look LUT (the matrix stocks AND single-file packs
        // like the Demystify FPEs + Fuji Eterna sims) resolves to a real LUTItem
        // and can be re-applied non-destructively by GradeRenderer on gallery
        // thumbnails, the share sheet, and PDF reports.
        // FilmEmulations live in a subdirectory in a folder-reference build, but
        // in a SYNCHRONIZED-GROUP build they bundle at the ROOT. Scan both so the
        // matrix stocks (e.g. "Rec709 Kodak 2383 D55.cube") always resolve —
        // otherwise a capture's stored film gradeLUTID can't be re-resolved and
        // the grade is silently dropped to None in Review / gallery / report.
        var filmCubes = Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: "FilmEmulations") ?? []
        if filmCubes.isEmpty {
            let rootCubes = Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: nil) ?? []
            filmCubes = rootCubes.filter {
                FilmEmulationLibrary.isFilmEmulationFilename($0.lastPathComponent)
            }
        }
        for url in filmCubes.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let id = url.lastPathComponent
            guard !items.contains(where: { $0.id == id }) else { continue }
            items.append(LUTItem(id: id, displayName: prettyName(url),
                                 url: url, isUserImported: false))
        }
        return items
    }

    /// Imports a user .cube, TRANSFORMING it to work on the iPhone's processed feed:
    ///   • `.rec709` (a display/creative LUT) → stored as-is with a stamped `# Input: Rec.709`
    ///     header so it routes through the processed feed and applies directly.
    ///   • any log space (LogC3 / Cineon / S-Log3 / F-Log2 / …) → BAKED into a display-referred
    ///     "Look" cube via `FilmLookBaker` (re-authored to accept a Rec.709 display image).
    /// Either way the result is a display-referred cube the rest of the pipeline already handles.
    @discardableResult
    static func importLUT(from source: URL, input: LogInputSpace) -> LUTItem? {
        let base = source.deletingPathExtension().lastPathComponent
        invalidateCache(source.lastPathComponent)
        invalidateAll()   // a new file lands in userLUTDir — rescan next all()
        do {
            if input == .rec709 || input == .appleLog {
                // Display-referred: copy + ensure the header declares Rec.709 (classifier reads it).
                let dest = userLUTDir.appendingPathComponent(source.lastPathComponent)
                let text = (try? String(contentsOf: source, encoding: .utf8)) ?? ""
                guard text.contains("LUT_3D_SIZE") else { return nil }   // must be a 3D cube
                try stampedRec709(text).write(to: dest, atomically: true, encoding: .utf8)
                invalidateCache(dest.lastPathComponent)
                return LUTItem(id: dest.lastPathComponent, displayName: prettyName(dest),
                               url: dest, isUserImported: true)
            } else {
                // Scene-referred log LUT: bake into a display-referred Look.
                guard let text = FilmLookBaker.bakeLookText(baseURL: source, input: input,
                                                            title: "\(base) Look") else { return nil }
                let dest = userLUTDir.appendingPathComponent("\(base) Look.cube")
                try text.write(to: dest, atomically: true, encoding: .utf8)
                invalidateCache(dest.lastPathComponent)
                return LUTItem(id: dest.lastPathComponent, displayName: prettyName(dest),
                               url: dest, isUserImported: true)
            }
        } catch {
            AppLog.lut.error("[LUTLibrary] import failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Ensures a cube's header declares `# Input: Rec.709` (prepended if absent) so the
    /// classifier routes it through the processed feed.
    private static func stampedRec709(_ text: String) -> String {
        if LUTInputClassifier.inputSpace(fromHeaderText: text) == .rec709 { return text }
        return "# Input: Rec.709\n" + text
    }

    // Parsed-cube cache keyed by filename. `cube(for:)` runs off the main thread (capture,
    // thumbnail actor, live pipeline) and imports mutate it, so all access is lock-guarded —
    // an unguarded dict race corrupted lookups (a graded capture silently rendered clean).
    private static var cache: [String: CubeLUT] = [:]
    private static let cacheLock = NSLock()

    static func cube(for item: LUTItem) -> CubeLUT? {
        if item.id == none.id { return nil }
        cacheLock.lock()
        let hit = cache[item.id]
        cacheLock.unlock()
        if let hit { return hit }
        guard let parsed = LUTLoader.parseCube(at: item.url) else { return nil }
        cacheLock.lock()
        cache[item.id] = parsed
        cacheLock.unlock()
        return parsed
    }

    /// Drops a cached cube (call when re-importing a LUT with the same filename). Thread-safe.
    private static func invalidateCache(_ id: String) {
        cacheLock.lock()
        cache.removeValue(forKey: id)
        cacheLock.unlock()
    }

    /// Applies a LUT item to an image; returns the original if "None"/parse fails.
    static func apply(_ item: LUTItem, to image: CIImage) -> CIImage {
        guard let cube = cube(for: item) else { return image }
        return LUTLoader.apply(cube, to: image)
    }

    private static func prettyName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            // strip a leading numeric sort prefix like "01 "
            .replacingOccurrences(of: #"^\d+\s+"#, with: "", options: .regularExpression)
    }
}
