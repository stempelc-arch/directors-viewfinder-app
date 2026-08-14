//
//  LensFavoritesTests.swift
//  DirectorsViewfinderTests
//
//  Covers the unified Lenses tab data model:
//    • LensSet favorite / catalog-provenance defaults
//    • Favoriting a full or partial catalog family materializes the right lenses
//    • LensCatalog.makeLens carries an image circle through
//    • Custom-lens minimum-spec validation
//

import Testing
import Foundation
import SwiftData
@testable import DirectorsViewfinder

@Suite("LensSet favorite & provenance")
struct LensSetFavoriteTests {

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            Project.self, LensSet.self, Lens.self,
            Capture.self, CameraBody.self, ProjectLocation.self
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: config)
        return ModelContext(container)
    }

    @Test("A fresh set defaults to not-favorite, custom (no catalog provenance)")
    func defaults() {
        let set = LensSet(name: "My Set")
        #expect(set.isFavorite == false)
        #expect(set.catalogFamilyID == nil)
        #expect(set.isCustom == true)
    }

    @Test("A set with a catalogFamilyID is not custom")
    func catalogDerivedNotCustom() {
        let set = LensSet(name: "Primes", isFavorite: true, catalogFamilyID: "fam.123")
        #expect(set.isCustom == false)
        #expect(set.isFavorite == true)
    }

    @Test("Favorite flag round-trips through SwiftData")
    func favoritePersists() throws {
        let ctx = try makeContext()
        let set = LensSet(name: "Kit")
        ctx.insert(set)
        try ctx.save()

        set.isFavorite = true
        try ctx.save()

        let fetched = try ctx.fetch(FetchDescriptor<LensSet>())
        #expect(fetched.count == 1)
        #expect(fetched.first?.isFavorite == true)
    }
}

@Suite("Heart-based favoriting of a catalog family")
struct CatalogFavoriteHeartTests {

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            Project.self, LensSet.self, Lens.self,
            Capture.self, CameraBody.self, ProjectLocation.self
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: config)
        return ModelContext(container)
    }

    /// A family with at least two focals, so partial selection is meaningful.
    private var sampleFamily: LensFamily {
        get throws {
            try #require(LensCatalog.families.first { $0.focals.count >= 2 && !$0.isZoom }
                         ?? LensCatalog.families.first { $0.focals.count >= 2 })
        }
    }

    private func sets(_ ctx: ModelContext) throws -> [LensSet] {
        try ctx.fetch(FetchDescriptor<LensSet>())
    }

    @Test("Hearting one focal creates a partial favorite set scoped to that family")
    func heartSingleFocal() throws {
        let ctx = try makeContext()
        let family = try sampleFamily

        LensFavoriteStore.toggleFocal(family.focals[0], family: family,
                                      sets: try sets(ctx), context: ctx)

        let all = try sets(ctx)
        #expect(all.count == 1)
        let set = try #require(all.first)
        #expect(set.isFavorite)
        #expect(set.catalogFamilyID == family.id)
        #expect(set.lenses.count == 1)
        #expect(LensFavoriteStore.heartState(for: family, in: all) == .partial)
    }

    @Test("Hearting the whole family materializes every focal as full")
    func heartWholeFamily() throws {
        let ctx = try makeContext()
        let family = try sampleFamily

        LensFavoriteStore.toggleWholeFamily(family, sets: try sets(ctx), context: ctx)

        let all = try sets(ctx)
        let set = try #require(all.first)
        #expect(set.lenses.count == family.focals.count)
        #expect(LensFavoriteStore.heartState(for: family, in: all) == .full)
    }

    @Test("Un-hearting the last focal removes the set entirely")
    func unheartLastFocalRemovesSet() throws {
        let ctx = try makeContext()
        let family = try sampleFamily

        LensFavoriteStore.toggleFocal(family.focals[0], family: family,
                                      sets: try sets(ctx), context: ctx)
        #expect(try sets(ctx).count == 1)

        // Toggle the same focal off again.
        LensFavoriteStore.toggleFocal(family.focals[0], family: family,
                                      sets: try sets(ctx), context: ctx)
        #expect(try sets(ctx).isEmpty)
    }

    @Test("Whole-family heart toggles off when already full")
    func wholeFamilyTogglesOff() throws {
        let ctx = try makeContext()
        let family = try sampleFamily

        LensFavoriteStore.toggleWholeFamily(family, sets: try sets(ctx), context: ctx)
        #expect(try sets(ctx).count == 1)
        LensFavoriteStore.toggleWholeFamily(family, sets: try sets(ctx), context: ctx)
        #expect(try sets(ctx).isEmpty)
    }

    @Test("Retired family IDs retain their favorite state after catalog consolidation")
    func retiredFamilyIDMatchesCanonicalFamily() throws {
        let family = try #require(LensCatalog.family(id: "dzo-pictor"))
        let saved = LensSet(
            name: family.name,
            isFavorite: true,
            catalogFamilyID: "dzo-pictor-50-125"
        )

        let resolved = LensFavoriteStore.favoriteSet(for: family.id, in: [saved])
        #expect(resolved?.id == saved.id)
        #expect(LensFavoriteStore.favoriteSet(
            for: "dzo-pictor-50-125",
            in: [LensSet(name: family.name, catalogFamilyID: family.id)]
        ) != nil)
    }

    @Test("makeLens carries an image circle (focal value, else family fallback)")
    func makeLensImageCircle() throws {
        let family = try sampleFamily
        let focal = try #require(family.focals.first)
        let lens = LensCatalog.makeLens(family: family, focal: focal)
        let expected = focal.imageCircleMM ?? family.imageCircleMM
        #expect(lens.imageCircleMM == expected)
        #expect((lens.imageCircleMM ?? 0) > 0)
    }
}

@Suite("Custom-lens spec validation")
struct LensSpecValidatorTests {

    @Test("Focal length + image circle is sufficient for a spherical lens")
    func sphericalValid() {
        #expect(LensSpecValidator.isValid(focalLengthMM: 35, imageCircleMM: 31.5,
                                          isAnamorphic: false, anamorphicSqueeze: 1.0))
    }

    @Test("Missing image circle is invalid")
    func missingImageCircle() {
        #expect(!LensSpecValidator.isValid(focalLengthMM: 35, imageCircleMM: nil,
                                           isAnamorphic: false, anamorphicSqueeze: 1.0))
    }

    @Test("Non-positive focal length is invalid")
    func zeroFocal() {
        #expect(!LensSpecValidator.isValid(focalLengthMM: 0, imageCircleMM: 31.5,
                                           isAnamorphic: false, anamorphicSqueeze: 1.0))
    }

    @Test("Anamorphic requires a real squeeze (>= 1.25x)")
    func anamorphicNeedsSqueeze() {
        #expect(!LensSpecValidator.isValid(focalLengthMM: 50, imageCircleMM: 31.5,
                                           isAnamorphic: true, anamorphicSqueeze: 1.0))
        #expect(LensSpecValidator.isValid(focalLengthMM: 50, imageCircleMM: 31.5,
                                          isAnamorphic: true, anamorphicSqueeze: 2.0))
    }
}
