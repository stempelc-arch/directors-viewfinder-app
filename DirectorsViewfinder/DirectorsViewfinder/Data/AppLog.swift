//
//  AppLog.swift
//  DirectorsViewfinder
//
//  Lightweight, category-based logging built on Apple's unified logging
//  (os.Logger). Replaces scattered print() calls so output is:
//    • filterable by subsystem/category in Console.app and Xcode's console
//    • zero-cost in Release (debug/info levels are stripped or skipped)
//    • visible "early and often" during development
//
//  Usage:
//      AppLog.camera.debug("pre-selected format: \(dims)")
//      AppLog.capture.error("No image data available")
//
//  In Console.app filter by subsystem `com.colby.DirectorsViewfinder`,
//  then narrow by category (Camera, Capture, LUT, Imaging, Data, Viewfinder…).
//

import Foundation
import os

/// Namespace of pre-configured loggers, one per functional area.
///
/// Levels (lowest → highest): `debug`, `info`, `notice`/`log`, `error`, `fault`.
/// `debug` and `info` are not persisted by default and are effectively free in
/// Release builds; `error`/`fault` are always recorded — use those for things
/// you want to find after the fact.
enum AppLog {

    /// Reverse-DNS subsystem; matches the app bundle id so Console groups it cleanly.
    static let subsystem = "com.colby.DirectorsViewfinder"

    // MARK: - Categories

    static let camera     = Logger(subsystem: subsystem, category: "Camera")
    static let capture    = Logger(subsystem: subsystem, category: "Capture")
    static let lut        = Logger(subsystem: subsystem, category: "LUT")
    static let imaging    = Logger(subsystem: subsystem, category: "Imaging")
    static let data       = Logger(subsystem: subsystem, category: "Data")
    static let viewfinder = Logger(subsystem: subsystem, category: "Viewfinder")
    static let standIn    = Logger(subsystem: subsystem, category: "StandIn")
    static let sky        = Logger(subsystem: subsystem, category: "SkyFinder")
    static let general    = Logger(subsystem: subsystem, category: "General")
}
