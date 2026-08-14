//
//  ColorDebugView.swift
//  DirectorsViewfinder
//
//  (Removed.) Dev-only screen that rendered every grade-pipeline stage on-device
//  for color debugging. It did its job — confirmed the wash-out was the
//  synthesized-Apple-Log → LogC3 transform — and the color pipeline is now
//  resolved. The backing `LogPipeline.stages(...)` is kept (with tests) as a
//  regression guard that the staged pipeline matches `apply(...)`. This view is
//  intentionally emptied; remove from the Xcode project when convenient.
//

import SwiftUI
