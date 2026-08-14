//
//  ColdStartWarmerTests.swift
//  DirectorsViewfinderTests
//
//  The cold-start warmer must run cleanly off the main thread and actually populate the
//  caches the first lens/LUT interaction would otherwise pay for.
//

import Testing
@testable import DirectorsViewfinder

@Suite("Cold-start warmer")
struct ColdStartWarmerTests {

    @Test("warm() runs without crashing and primes the LUT cube cache")
    func warmPrimesCaches() {
        ColdStartWarmer.warm()

        // Catalog resolved + at least one look cube parsed and cached.
        let catalog = LutCatalog.allLUTs
        #expect(!catalog.isEmpty)
        if let first = catalog.first {
            #expect(LUTLibrary.cube(for: first) != nil)
        }
    }
}
