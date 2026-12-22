import Foundation
import Testing
@testable import GrayedCore

@Suite("Built-in catalog and weight entry")
struct CatalogAndWeightInputTests {
    @Test("catalog ids are unique and bench keeps the legacy slug")
    func catalogIds() throws {
        let catalog = try BuiltInExerciseCatalog.load(from: .module)
        let ids = catalog.exercises.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ids.count == 284)
        #expect(catalog.exercise(id: "builtin:bench")?.name == "Bench Press (Barbell)")
        #expect(catalog.exercise(id: "builtin:bench")?.usesBar == true)
        #expect(catalog.exercise(id: "builtin:bench-press") == nil)
        #expect(catalog.displayName(for: "builtin:bench-press") == "Bench Press")
        let dumbbells = catalog.exercises.filter { $0.name.contains("(Dumbbell)") }
        #expect(!dumbbells.isEmpty)
        #expect(dumbbells.allSatisfy { $0.usesBar == false })
    }

    @Test func suggestedWeightRoundTripsInCommaLocale() {
        let locale = Locale(identifier: "de_DE")
        let weight = Weight(hundredths: 5012, unit: .kg)
        let text = WeightInput.text(for: weight, locale: locale)
        #expect(text == "50,12")
        #expect(WeightInput.hundredths(from: text, locale: locale) == weight.hundredths)
    }

    @Test("parses decimals, comma locales, and rejects oversized input")
    func parsesWeight() {
        #expect(WeightInput.hundredths(from: "225", locale: Locale(identifier: "en_US")) == 22_500)
        #expect(WeightInput.hundredths(from: "132.5", locale: Locale(identifier: "en_US")) == 13_250)
        #expect(WeightInput.hundredths(from: "1.25", locale: Locale(identifier: "en_US")) == 125)
        #expect(WeightInput.hundredths(from: "1.225", locale: Locale(identifier: "en_US")) == 123)
        #expect(WeightInput.hundredths(from: "132,5", locale: Locale(identifier: "de_DE")) == 13_250)
        #expect(WeightInput.hundredths(from: "100000", locale: Locale(identifier: "en_US")) == WeightInput.maximumHundredths)
        #expect(WeightInput.hundredths(from: "100000.01", locale: Locale(identifier: "en_US")) == nil)
        #expect(WeightInput.hundredths(from: "999999999999", locale: Locale(identifier: "en_US")) == nil)
        #expect(WeightInput.hundredths(from: "", locale: Locale(identifier: "en_US")) == nil)
        #expect(WeightInput.hundredths(from: "-5", locale: Locale(identifier: "en_US")) == nil)
        #expect(WeightInput.hundredths(from: "12.5.1", locale: Locale(identifier: "en_US")) == nil)
    }
}

extension CatalogAndWeightInputTests {
    @Test func movementSearchPreservesVariationIDs() throws {
        let custom = CatalogExercise(id: "custom:1", name: "My lift", shortName: "My lift",
                                     muscleGroup: "other", usesBar: false, loadType: .weighted)
        let catalog = BuiltInExerciseCatalog(exercises: [custom] + BuiltInExerciseCatalog.shared.exercises)
        let pulldown = try #require(catalog.movements(query: "pulldown").first)
        #expect(pulldown.id == "Pulldown")
        #expect(pulldown.variations.contains { $0.id == "builtin:lat-pulldown" })
        #expect(pulldown.variations.contains { $0.id == "builtin:lat-pulldown-band" })
        let row = try #require(catalog.movements(query: "row").first)
        #expect(row.variations.contains { $0.name == "Row (Dumbbell)" })
        #expect(row.variations.contains { $0.name == "Seated Row (Cable)" })
        #expect(catalog.movements(query: "my lift").first?.variations == [custom])
        #expect(catalog.movements(query: "").flatMap(\.variations).count == catalog.exercises.count)
    }
}
