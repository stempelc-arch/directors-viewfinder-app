//
//  FormatPreservationTests.swift
//  DirectorsViewfinderTests
//
//  Regression guard for the format-stomp bug: when the viewfinder syncs to a
//  project's camera on open, the selectedCamera.id change must NOT blindly reset
//  the recording format to formats[0] — it has to keep the project's chosen
//  format when the camera still offers it. Otherwise the report recorded the
//  wrong (first) format no matter what was picked.
//

import Testing
@testable import DirectorsViewfinder

@Suite("Format preservation on camera sync")
struct FormatPreservationTests {

    private func camera(_ id: String) throws -> CinemaCamera {
        try #require(CinemaLibrary.all.first { $0.id == id }, "missing camera \(id)")
    }

    @Test("Keeps a non-first format the camera still offers")
    func keepsValidFormat() throws {
        let cam = try camera("alexaminilf")
        try #require(cam.formats.count > 1, "need a multi-format camera")
        // A format OTHER than formats[0] — the exact case the stomp clobbered.
        let chosen = try #require(cam.formats.last)
        #expect(chosen.id != cam.formats[0].id)

        let resolved = QuickViewfinderView.resolvedFormat(for: cam, keeping: chosen)
        #expect(resolved.id == chosen.id, "chosen format was stomped to a different one")
    }

    @Test("Falls back to formats[0] when the new camera lacks the format")
    func fallsBackForForeignFormat() throws {
        let camA = try camera("alexamini")
        let camB = try camera("alexaminilf")
        // A format that belongs to camB but not camA.
        let foreign = try #require(camB.formats.first { fmt in
            !camA.formats.contains { $0.id == fmt.id }
        }, "expected disjoint format ids between the two cameras")

        let resolved = QuickViewfinderView.resolvedFormat(for: camA, keeping: foreign)
        #expect(resolved.id == camA.formats[0].id, "should reset to first format")
    }

    @Test("Identity: keeping the current format returns it unchanged")
    func keepsFirstFormat() throws {
        let cam = try camera("alexamini")
        let resolved = QuickViewfinderView.resolvedFormat(for: cam, keeping: cam.formats[0])
        #expect(resolved.id == cam.formats[0].id)
    }
}
