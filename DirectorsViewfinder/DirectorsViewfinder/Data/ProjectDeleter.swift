//
//  ProjectDeleter.swift
//  DirectorsViewfinder
//
//  Shared project deletion: the SwiftData cascade removes the Capture and
//  ProjectLocation rows, but NOT the image files CaptureStore wrote to disk —
//  those must be cleaned up per capture before the row goes away.
//

import SwiftData

enum ProjectDeleter {

    /// Deletes projects, removing each capture's on-disk files (and cached
    /// thumbnails) first, then saves the context.
    static func delete(_ projects: [Project], context: ModelContext) {
        for project in projects {
            for capture in project.captures {
                CaptureRenderer.invalidateThumbnail(capture)
                CaptureStore.deleteCapture(capture)
            }
            context.delete(project)
        }
        try? context.save()
    }
}
