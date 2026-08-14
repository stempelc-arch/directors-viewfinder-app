//
//  WhiteBalancePreset.swift
//  DirectorsViewfinder
//
//  (Removed.) White balance is now fully AUTOMATIC and per-shot: RAWDeveloper
//  leaves CIRAWFilter's as-shot per-frame neutral untouched, so every develop is
//  neutralized to its own scene and the film-print LUT always receives a neutral
//  signal. Same-scene captures match with zero user intervention.
//
//  The earlier manual WhiteBalancePreset picker + WhiteBalancePickerSheet were
//  intentionally removed (see report_open_items memory): a manual WB control was
//  unnecessary because the LUT only needs a consistent neutral input, which the
//  automatic per-frame neutral already provides. This file is intentionally empty
//  to keep the build clean under synchronized-folder project groups.
//

import Foundation
