import Foundation
import Testing
@testable import GrayedCore

@Suite("PlateCalculator solver (ported from solver.test.ts)")
struct PlateCalculatorSolverTests {
    let lb = StandardPlates.lb
    let kg = StandardPlates.kg

    @Test("loads 225 lb as two 45s per side")
    func loads225Lb() {
        let r = PlateCalculator.solveWeightToPlates(target: 225, config: lb)
        #expect(r.exact == true)
        #expect(r.loadedTotal == 225)
        #expect(r.perSide == [PlateCount(plate: 45, count: 2)])
    }

    @Test("loads 135 lb as one 45 per side")
    func loads135Lb() {
        let r = PlateCalculator.solveWeightToPlates(target: 135, config: lb)
        #expect(r.exact == true)
        #expect(r.perSide == [PlateCount(plate: 45, count: 1)])
    }

    @Test("returns no plates for an empty bar")
    func emptyBar() {
        let r = PlateCalculator.solveWeightToPlates(target: 45, config: lb)
        #expect(r.feasible == true)
        #expect(r.exact == true)
        #expect(r.perSide.isEmpty)
    }

    @Test("uses 25 + 2.5 per side for 100 lb")
    func loads100Lb() {
        let r = PlateCalculator.solveWeightToPlates(target: 100, config: lb)
        #expect(r.exact == true)
        #expect(r.perSide == [
            PlateCount(plate: 25, count: 1),
            PlateCount(plate: 2.5, count: 1),
        ])
    }

    @Test("reports closest load and remainder for 137 lb")
    func reportsRemainderFor137Lb() {
        let r = PlateCalculator.solveWeightToPlates(target: 137, config: lb)
        #expect(r.exact == false)
        #expect(r.loadedTotal == 135)
        #expect(r.remainder == 2)
    }

    @Test("is infeasible below the bar")
    func infeasibleBelowBar() {
        let r = PlateCalculator.solveWeightToPlates(target: 30, config: lb)
        #expect(r.feasible == false)
        #expect(r.perSide.isEmpty)
    }

    @Test("loads dumbbell weight with no bar")
    func loadsDumbbellWithNoBar() {
        let r = PlateCalculator.solveWeightToPlates(
            target: 50,
            config: PlateConfig(barHundredths: 0, platesHundredths: lb.platesHundredths)
        )
        #expect(r.exact == true)
        #expect(r.loadedTotal == 50)
        #expect(r.perSide == [PlateCount(plate: 25, count: 1)])
    }

    @Test("loads 100 kg as 25 + 15 per side")
    func loads100Kg() {
        let r = PlateCalculator.solveWeightToPlates(target: 100, config: kg)
        #expect(r.exact == true)
        #expect(r.perSide == [
            PlateCount(plate: 25, count: 1),
            PlateCount(plate: 15, count: 1),
        ])
    }

    @Test("handles 1.25 kg microplates exactly")
    func handlesMicroplatesKg() {
        let r = PlateCalculator.solveWeightToPlates(target: Weight(value: 22.5, unit: .kg))
        #expect(r.exact == true)
        #expect(r.loadedTotalHundredths == 2250)
        #expect(r.perSide == [PlateCount(plateHundredths: 125, count: 1)])
    }

    @Test("platesToWeight totals two 45s per side on a 45 bar to 225")
    func platesToWeight225() {
        let perSide = [PlateCount(plate: 45, count: 2)]
        #expect(PlateCalculator.platesToWeightDouble(perSide: perSide, config: lb) == 225)
        #expect(PlateCalculator.platesToWeight(perSide: perSide, unit: .lb) == Weight(hundredths: 22500, unit: .lb))
    }

    @Test("round-trips platesToWeight with the solver")
    func roundTripsWithSolver() {
        let r = PlateCalculator.solveWeightToPlates(target: 185, config: lb)
        #expect(PlateCalculator.platesToWeightHundredths(perSide: r.perSide, config: lb) == r.loadedTotalHundredths)
    }
}

@Suite("PlateComposition session reducer (ported from composition.test.ts)")
struct PlateCompositionTests {
    let lbPlates = StandardPlates.lb.platesHundredths

    @Test("isolates unrelated lifts that reuse a set id")
    func compositionIdentity() {
        #expect(PlateComposition.compositionId(exerciseId: "bench-press", setId: "set-1") == "bench-press:set-1")
        #expect(PlateComposition.compositionId(exerciseId: "squat", setId: "set-1") == "squat:set-1")
    }

    @Test("opens 185 lb as a 45 bar plus 45 and 25 per side")
    func seeds185Lb() {
        let counts = PlateComposition.seedPlateCounts(
            targetHundredths: 18500,
            unit: .lb,
            barHundredths: 4500,
            countBar: true,
            platesHundredths: lbPlates
        )
        #expect(counts == [4500: 1, 2500: 1])
    }

    @Test("restores a non-greedy load when it still matches the target")
    func restoresNonGreedyStored() {
        let stored = StoredPlateComposition(
            counts: [3500: 1, 1000: 1],
            barHundredths: 4500,
            countBar: true,
            unit: .lb
        )
        let counts = PlateComposition.seedPlateCounts(
            targetHundredths: 13500,
            unit: .lb,
            barHundredths: 4500,
            countBar: true,
            platesHundredths: lbPlates,
            stored: stored
        )
        #expect(counts == [3500: 1, 1000: 1])
    }

    @Test("re-solves when stored plates belong to a different weight")
    func resolvesWhenStoredMismatch() {
        let stored = StoredPlateComposition(
            counts: [3500: 1, 1000: 1],
            barHundredths: 4500,
            countBar: true,
            unit: .lb
        )
        let counts = PlateComposition.seedPlateCounts(
            targetHundredths: 22500,
            unit: .lb,
            barHundredths: 4500,
            countBar: true,
            platesHundredths: lbPlates,
            stored: stored
        )
        #expect(counts == [4500: 2])
    }

    @Test("lets either mode edit plates while keeping the same bar")
    func sessionEditingAcrossModes() {
        var state = PlateComposition.createSession(
            targetHundredths: 18500,
            unit: .lb,
            barWeightHundredths: 4500
        )
        #expect(state.counts == [4500: 1, 2500: 1])
        #expect(state.barHundredths == 4500)
        #expect(PlateComposition.sessionTotalHundredths(state) == 18500)
        #expect(PlateComposition.hasLoadedPlates(state.counts) == true)

        state = PlateComposition.reduce(state, action: .changeCount(plateHundredths: 2500, delta: -1))
        #expect(state.counts == [4500: 1])
        #expect(state.draft == "135")
        #expect(PlateComposition.sessionTotalHundredths(state) == 13500)

        state = PlateComposition.reduce(state, action: .setMode(.toWeight))
        state = PlateComposition.reduce(state, action: .changeCount(plateHundredths: 1000, delta: 1))
        #expect(state.mode == .toWeight)
        #expect(state.counts == [4500: 1, 1000: 1])
        #expect(state.draft == "155")

        state = PlateComposition.reduce(state, action: .setMode(.toPlates))
        #expect(state.counts == [4500: 1, 1000: 1])
        #expect(PlateComposition.sessionTotalHundredths(state) == 15500)
    }

    @Test("re-solves from target field without losing bar setup")
    func reSolvesFromTargetDraft() {
        var state = PlateComposition.createSession(
            targetHundredths: 18500,
            unit: .lb,
            barWeightHundredths: 4500
        )
        state = PlateComposition.reduce(state, action: .setTargetDraft("225"))
        #expect(state.counts == [4500: 2])
        #expect(state.draft == "225")
        #expect(state.barHundredths == 4500)
    }

    @Test("keeps actual plates when bar preset changes")
    func keepsPlatesOnBarChange() {
        var state = PlateComposition.createSession(
            targetHundredths: 18500,
            unit: .lb,
            barWeightHundredths: 4500
        )
        state = PlateComposition.reduce(state, action: .selectBar(barHundredths: 3500))
        #expect(state.counts == [4500: 1, 2500: 1])
        #expect(PlateComposition.sessionTotalHundredths(state) == 17500)
        #expect(state.draft == "175")
    }

    @Test("round-trips plate counts and drops zeroed denominations")
    func plateCountHelpers() {
        let counts = PlateComposition.plateCounts(from: [
            PlateCount(plate: 45, count: 1),
            PlateCount(plate: 25, count: 1),
        ])
        #expect(PlateComposition.perSide(from: counts, platesHundredths: lbPlates) == [
            PlateCount(plate: 45, count: 1),
            PlateCount(plate: 25, count: 1),
        ])
        #expect(PlateComposition.changePlateCount(counts, plateHundredths: 2500, delta: -1) == [4500: 1])
    }
}

extension PlateCalculatorSolverTests {
    @Test func calculatorBarPicks() {
        #expect(StandardPlates.barPresetsHundredths(for: .lb) == [0, 1500, 2500, 3500, 4500])
        #expect(StandardPlates.barPresetsHundredths(for: .kg) == [0, 500, 1000, 1500, 2000])
        var state = PlateComposition.createSession(targetHundredths: 9000, unit: .lb, barWeightHundredths: 4500)
        state = PlateComposition.changingBar(in: state, to: 0)
        #expect(state.draft == "90")
        #expect(state.counts == [4500: 1])
        state = PlateComposition.reduce(state, action: .setMode(.toWeight))
        state = PlateComposition.changingBar(in: state, to: 2275)
        #expect(state.counts == [4500: 1])
        #expect(PlateComposition.sessionTotalHundredths(state) == 11275)
        #expect(state.draft == "112.75")
    }
}

extension PlateCalculatorSolverTests {
    @Test func exactCompositionAndGuidance() throws {
        let setup = StoredPlateComposition(counts: [3500: 1, 1000: 1], barHundredths: 4500,
                                           countBar: true, unit: .lb)
        let load = Weight(hundredths: 13500, unit: .lb)
        var state = PlateComposition.createSession(targetHundredths: load.hundredths, unit: .lb,
                                                    barWeightHundredths: 3500, stored: setup)
        #expect(state.mode == .toWeight)
        #expect(PlateComposition.snapshot(state) == setup)
        state = PlateComposition.reduce(state, action: .changeCount(plateHundredths: 1000, delta: 1))
        #expect(PlateComposition.snapshot(state).changes(from: setup) == "Add 10 lb per side")
        #expect(PlateComposition.sessionTotalHundredths(state) == 15500)
        var draft = SetDraft(SetTarget(reps: 8))
        draft.suggest(load, plates: setup)
        #expect(draft.plates == setup && draft.reps == "8")
        draft.unit = .kg
        #expect(draft.plates == nil)
        draft.suggest(load, plates: setup)
        #expect(draft.unit == .kg && draft.plates == nil)
        draft.unit = .lb
        draft.suggest(load, plates: setup)
        draft.weight = "12."
        #expect(draft.plates == nil)
        draft.suggest(load, plates: setup)
        #expect(draft.weight == "12." && draft.plates == nil)
    }

    @Test func machineAndStackUseOneStartingResistance() {
        for loading in [PlateLoading.machine, .stack] {
            var state = PlateComposition.createSession(targetHundredths: 0, unit: .kg, barWeightHundredths: 375)
            state.loading = loading
            state = PlateComposition.reduce(state, action: .setTargetDraft("53.75"))
            #expect(state.counts == [2500: loading == .stack ? 2 : 1])
            #expect(PlateComposition.sessionTotalHundredths(state) == 5375)
            let stored = PlateComposition.snapshot(state)
            #expect(stored.matches(Weight(hundredths: 5375, unit: .kg)))
            #expect(!stored.matches(Weight(hundredths: 5375, unit: .lb)))
            let restored = PlateComposition.createSession(targetHundredths: 5375, unit: .kg,
                                                           barWeightHundredths: 2000, stored: stored)
            #expect(PlateComposition.snapshot(restored) == stored)
            let next = PlateComposition.createSession(targetHundredths: 6375, unit: .kg,
                                                       barWeightHundredths: 2000, previous: stored)
            #expect(next.loading == loading && next.barHundredths == 375)
            #expect(PlateComposition.sessionTotalHundredths(next) == 6375)
            #expect(PlateComposition.snapshot(next).changes(from: stored) ==
                    (loading == .stack ? "Add 10 kg" : "Add 5 kg per side"))
        }
    }
}
