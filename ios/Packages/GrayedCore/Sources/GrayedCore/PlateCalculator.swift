import Foundation

public struct PlateConfig: Codable, Sendable, Equatable, Hashable {
    /// Empty bar weight in hundredths of the config's unit.
    public var barHundredths: Int64
    /// Plate denominations in hundredths, largest first.
    public var platesHundredths: [Int64]

    public init(barHundredths: Int64, platesHundredths: [Int64]) {
        self.barHundredths = barHundredths
        self.platesHundredths = platesHundredths
    }

    public init(bar: Double, plates: [Double]) {
        self.barHundredths = Int64((bar * 100.0).rounded())
        self.platesHundredths = plates.map { Int64(($0 * 100.0).rounded()) }
    }

    public var bar: Double {
        Double(barHundredths) / 100.0
    }

    public var plates: [Double] {
        platesHundredths.map { Double($0) / 100.0 }
    }
}

public enum StandardPlates {
    public static let lb = PlateConfig(
        barHundredths: 4500,
        platesHundredths: [4500, 3500, 2500, 1000, 500, 250]
    )

    public static let kg = PlateConfig(
        barHundredths: 2000,
        platesHundredths: [2500, 2000, 1500, 1000, 500, 250, 125]
    )

    public static func config(for unit: WeightUnit) -> PlateConfig {
        switch unit {
        case .lb: lb
        case .kg: kg
        }
    }

    public static func barPresetsHundredths(for unit: WeightUnit) -> [Int64] {
        switch unit {
        case .lb: [0, 1500, 2500, 3500, 4500]
        case .kg: [0, 500, 1000, 1500, 2000]
        }
    }
}

/// A denomination loaded `count` times on each side of the bar.
public struct PlateCount: Codable, Sendable, Equatable, Hashable {
    public var plateHundredths: Int64
    public var count: Int

    public init(plateHundredths: Int64, count: Int) {
        self.plateHundredths = plateHundredths
        self.count = count
    }

    public init(plate: Double, count: Int) {
        self.plateHundredths = Int64((plate * 100.0).rounded())
        self.count = count
    }

    public var plate: Double {
        Double(plateHundredths) / 100.0
    }
}

public struct WeightToPlates: Codable, Sendable, Equatable, Hashable {
    /// False when the target is below the bar weight.
    public var feasible: Bool
    /// Plates per side (or once for a single stack), largest first.
    public var perSide: [PlateCount]
    /// Starting resistance plus plates on one stack or both sides.
    public var loadedTotalHundredths: Int64
    /// How far short of the target in hundredths (>= 0).
    public var remainderHundredths: Int64
    /// True when the target is loadable exactly.
    public var exact: Bool

    public var loadedTotal: Double { Double(loadedTotalHundredths) / 100.0 }
    public var remainder: Double { Double(remainderHundredths) / 100.0 }
}

public enum PlateCalculator {
    /// Greedily load the largest plates that fit on each side.
    /// Uses fixed-point hundredths to avoid floating-point drift.
    public static func solveWeightToPlates(
        targetHundredths: Int64,
        config: PlateConfig = StandardPlates.lb,
        loading: PlateLoading = .barbell
    ) -> WeightToPlates {
        if targetHundredths < config.barHundredths {
            return WeightToPlates(
                feasible: false,
                perSide: [],
                loadedTotalHundredths: config.barHundredths,
                remainderHundredths: 0,
                exact: false
            )
        }

        var remaining = targetHundredths - config.barHundredths
        var perSide: [PlateCount] = []
        for plate in config.platesHundredths where plate > 0 {
            let increment = plate * loading.multiplier
            let count = Int(remaining / increment)
            if count > 0 {
                perSide.append(PlateCount(plateHundredths: plate, count: count))
                remaining -= Int64(count) * increment
            }
        }

        let loadedTotal = targetHundredths - remaining
        let remainder = targetHundredths - loadedTotal
        return WeightToPlates(
            feasible: true,
            perSide: perSide,
            loadedTotalHundredths: loadedTotal,
            remainderHundredths: remainder,
            exact: remainder == 0
        )
    }

    public static func solveWeightToPlates(
        target: Weight,
        config: PlateConfig? = nil
    ) -> WeightToPlates {
        solveWeightToPlates(
            targetHundredths: target.hundredths,
            config: config ?? StandardPlates.config(for: target.unit)
        )
    }

    public static func solveWeightToPlates(
        target: Double,
        config: PlateConfig = StandardPlates.lb
    ) -> WeightToPlates {
        solveWeightToPlates(
            targetHundredths: Int64((target * 100.0).rounded()),
            config: config
        )
    }

    /// Starting resistance is always counted once.
    public static func platesToWeightHundredths(
        perSide: [PlateCount],
        config: PlateConfig = StandardPlates.lb,
        loading: PlateLoading = .barbell
    ) -> Int64 {
        let perSideSum = perSide.reduce(Int64(0)) { $0 + $1.plateHundredths * Int64($1.count) }
        return config.barHundredths + loading.multiplier * perSideSum
    }

    public static func platesToWeight(
        perSide: [PlateCount],
        unit: WeightUnit,
        config: PlateConfig? = nil
    ) -> Weight {
        let resolved = config ?? StandardPlates.config(for: unit)
        return Weight(
            hundredths: platesToWeightHundredths(perSide: perSide, config: resolved),
            unit: unit
        )
    }

    public static func platesToWeightDouble(
        perSide: [PlateCount],
        config: PlateConfig = StandardPlates.lb
    ) -> Double {
        Double(platesToWeightHundredths(perSide: perSide, config: config)) / 100.0
    }
}

// MARK: - Plate Session Composition (Pure Reducer)

public typealias PlateCounts = [Int64: Int]

public enum PlateCalculatorMode: String, Codable, Sendable, Equatable {
    case toPlates
    case toWeight
}

public enum PlateLoading: String, Codable, Sendable, CaseIterable {
    case barbell, machine, stack

    var multiplier: Int64 { self == .stack ? 1 : 2 }
}

public struct StoredPlateComposition: Codable, Sendable, Hashable {
    public var loading: PlateLoading
    public var counts: PlateCounts
    public var barHundredths: Int64
    public var countBar: Bool
    public var unit: WeightUnit

    public init(counts: PlateCounts, barHundredths: Int64, countBar: Bool, unit: WeightUnit,
                loading: PlateLoading = .barbell) {
        self.loading = loading
        self.counts = counts
        self.barHundredths = barHundredths
        self.countBar = countBar
        self.unit = unit
    }
}

public struct PlateSessionState: Sendable, Equatable {
    public var loading: PlateLoading = .barbell
    public var mode: PlateCalculatorMode
    public var draft: String
    public var countBar: Bool
    public var barHundredths: Int64
    public var barDraft: String
    public var counts: PlateCounts
    public var unit: WeightUnit

    public init(
        mode: PlateCalculatorMode,
        draft: String,
        countBar: Bool,
        barHundredths: Int64,
        barDraft: String,
        counts: PlateCounts,
        unit: WeightUnit
    ) {
        self.mode = mode
        self.draft = draft
        self.countBar = countBar
        self.barHundredths = barHundredths
        self.barDraft = barDraft
        self.counts = counts
        self.unit = unit
    }
}

public enum PlateSessionAction: Sendable, Equatable {
    case setMode(PlateCalculatorMode)
    case setTargetDraft(String)
    case changeCount(plateHundredths: Int64, delta: Int)
    case clearPlates
    case setCountBar(Bool)
    case selectBar(barHundredths: Int64)
    case setBarDraft(String)
}

public enum PlateComposition {
    public static func compositionId(exerciseId: String, setId: String) -> String {
        "\(exerciseId):\(setId)"
    }

    public static func sanitizeDecimal(_ value: String) -> String {
        let filtered = value.filter { $0.isNumber || $0 == "." }
        let parts = filtered.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 1 else { return filtered }
        return "\(parts[0]).\(parts.dropFirst().joined())"
    }

    public static func plateCounts(from perSide: [PlateCount]) -> PlateCounts {
        var counts: PlateCounts = [:]
        for entry in perSide where entry.count > 0 {
            counts[entry.plateHundredths] = entry.count
        }
        return counts
    }

    public static func perSide(from counts: PlateCounts, platesHundredths: [Int64]) -> [PlateCount] {
        platesHundredths.compactMap { plate in
            guard let count = counts[plate], count > 0 else { return nil }
            return PlateCount(plateHundredths: plate, count: count)
        }
    }

    public static func changePlateCount(
        _ counts: PlateCounts,
        plateHundredths: Int64,
        delta: Int
    ) -> PlateCounts {
        var next = counts
        let updated = max(0, (counts[plateHundredths] ?? 0) + delta)
        if updated == 0 {
            next.removeValue(forKey: plateHundredths)
        } else {
            next[plateHundredths] = updated
        }
        return next
    }

    public static func sessionConfig(
        barHundredths: Int64,
        countBar: Bool,
        platesHundredths: [Int64]
    ) -> PlateConfig {
        PlateConfig(
            barHundredths: countBar ? barHundredths : 0,
            platesHundredths: platesHundredths
        )
    }

    public static func sessionTotalHundredths(
        _ state: PlateSessionState,
        platesHundredths: [Int64]? = nil
    ) -> Int64 {
        let plates = platesHundredths ?? StandardPlates.config(for: state.unit).platesHundredths
        return PlateCalculator.platesToWeightHundredths(
            perSide: perSide(from: state.counts, platesHundredths: plates),
            config: sessionConfig(
                barHundredths: state.barHundredths,
                countBar: state.countBar,
                platesHundredths: plates
            ), loading: state.loading
        )
    }

    public static func hasLoadedPlates(_ counts: PlateCounts) -> Bool {
        counts.values.contains { $0 > 0 }
    }

    public static func snapshot(_ state: PlateSessionState) -> StoredPlateComposition {
        StoredPlateComposition(
            counts: state.counts,
            barHundredths: state.barHundredths,
            countBar: state.countBar,
            unit: state.unit, loading: state.loading
        )
    }

    public static func storedCompositionMatchesTarget(
        _ stored: StoredPlateComposition,
        targetHundredths: Int64,
        platesHundredths: [Int64]
    ) -> Bool {
        guard (0...WeightInput.maximumHundredths).contains(stored.barHundredths),
              stored.counts.allSatisfy({ platesHundredths.contains($0.key) && (1...100000).contains($0.value) })
        else { return false }
        let total = PlateCalculator.platesToWeightHundredths(
            perSide: perSide(from: stored.counts, platesHundredths: platesHundredths),
            config: PlateConfig(
                barHundredths: stored.countBar ? stored.barHundredths : 0,
                platesHundredths: platesHundredths
            ), loading: stored.loading
        )
        return total == targetHundredths
    }

    public static func seedPlateCounts(
        targetHundredths: Int64,
        unit: WeightUnit,
        barHundredths: Int64,
        countBar: Bool,
        platesHundredths: [Int64],
        stored: StoredPlateComposition? = nil
    ) -> PlateCounts {
        if let stored,
           stored.unit == unit,
           stored.countBar == countBar,
           stored.barHundredths == barHundredths,
           storedCompositionMatchesTarget(
               stored,
               targetHundredths: targetHundredths,
               platesHundredths: platesHundredths
           )
        {
            return stored.counts
        }
        let solved = PlateCalculator.solveWeightToPlates(
            targetHundredths: targetHundredths,
            config: PlateConfig(
                barHundredths: countBar ? barHundredths : 0,
                platesHundredths: platesHundredths
            )
        )
        return solved.feasible ? plateCounts(from: solved.perSide) : [:]
    }

    public static func createSession(
        targetHundredths: Int64,
        unit: WeightUnit,
        barWeightHundredths: Int64,
        countBar: Bool = true,
        stored: StoredPlateComposition? = nil,
        previous: StoredPlateComposition? = nil
    ) -> PlateSessionState {
        let plates = StandardPlates.config(for: unit).platesHundredths
        let targetDraft = draftForTotal(targetHundredths, unit: unit)
        if let stored,
           stored.unit == unit,
           storedCompositionMatchesTarget(
               stored,
               targetHundredths: targetHundredths,
               platesHundredths: plates
           )
        {
            var restored = PlateSessionState(
                mode: .toWeight,
                draft: targetDraft,
                countBar: stored.countBar,
                barHundredths: stored.barHundredths,
                barDraft: Weight(hundredths: stored.barHundredths, unit: unit).formattedValue,
                counts: stored.counts,
                unit: unit
            )
            restored.loading = stored.loading
            return restored
        }

        // A changed target keeps the equipment, but gets a fresh plate calculation.
        let prior = previous?.unit == unit ? previous : nil
        let base = prior?.barHundredths ?? barWeightHundredths
        var state = PlateSessionState(
            mode: .toPlates,
            draft: targetDraft,
            countBar: prior?.countBar ?? countBar,
            barHundredths: base,
            barDraft: Weight(hundredths: base, unit: unit).formattedValue,
            counts: [:],
            unit: unit
        )
        state.loading = prior?.loading ?? .barbell
        return reduce(state, action: .setTargetDraft(targetDraft))
    }

    /// Keep the user's input fixed and recalculate the other side of the calculator.
    public static func changingBar(in state: PlateSessionState, to hundredths: Int64) -> PlateSessionState {
        var next = reduce(state, action: .selectBar(barHundredths: hundredths))
        guard state.mode == .toPlates else { return next }
        next.counts = [:]
        return reduce(next, action: .setTargetDraft(state.draft))
    }

    public static func reduce(
        _ state: PlateSessionState,
        action: PlateSessionAction
    ) -> PlateSessionState {
        let plates = StandardPlates.config(for: state.unit).platesHundredths
        switch action {
        case let .setMode(mode):
            var next = state
            next.mode = mode
            return next

        case let .setTargetDraft(value):
            var next = state
            let draft = sanitizeDecimal(value)
            next.draft = draft
            let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let target = WeightInput.hundredths(from: trimmed, locale: Locale(identifier: "en_US_POSIX")) else {
                next.counts = [:]
                return next
            }
            let solved = PlateCalculator.solveWeightToPlates(
                targetHundredths: target,
                config: sessionConfig(
                    barHundredths: state.barHundredths,
                    countBar: state.countBar,
                    platesHundredths: plates
                ), loading: state.loading
            )
            next.counts = solved.feasible ? plateCounts(from: solved.perSide) : [:]
            return next

        case let .changeCount(plateHundredths, delta):
            var next = state
            next.counts = changePlateCount(state.counts, plateHundredths: plateHundredths, delta: delta)
            next.draft = draftForTotal(sessionTotalHundredths(next, platesHundredths: plates), unit: next.unit)
            return next

        case .clearPlates:
            var next = state
            next.counts = [:]
            next.draft = draftForTotal(sessionTotalHundredths(next, platesHundredths: plates), unit: next.unit)
            return next

        case let .setCountBar(countBar):
            var next = state
            next.countBar = countBar
            next.draft = draftForTotal(sessionTotalHundredths(next, platesHundredths: plates), unit: next.unit)
            return next

        case let .selectBar(barHundredths):
            var next = state
            next.barHundredths = barHundredths
            next.barDraft = Weight(hundredths: barHundredths, unit: next.unit).formattedValue
            next.draft = draftForTotal(sessionTotalHundredths(next, platesHundredths: plates), unit: next.unit)
            return next

        case let .setBarDraft(value):
            var next = state
            let barDraft = sanitizeDecimal(value)
            next.barDraft = barDraft
            if !barDraft.isEmpty, let numeric = Double(barDraft), numeric.isFinite {
                next.barHundredths = Int64((numeric * 100.0).rounded())
            }
            next.draft = draftForTotal(sessionTotalHundredths(next, platesHundredths: plates), unit: next.unit)
            return next
        }
    }

    private static func draftForTotal(_ totalHundredths: Int64, unit: WeightUnit) -> String {
        totalHundredths > 0 ? Weight(hundredths: totalHundredths, unit: unit).formattedValue : ""
    }
}

extension StoredPlateComposition {
    public func matches(_ weight: Weight) -> Bool {
        unit == weight.unit && PlateComposition.storedCompositionMatchesTarget(
            self, targetHundredths: weight.hundredths,
            platesHundredths: StandardPlates.config(for: unit).platesHundredths)
    }

    private func describe(_ plate: Int64, count: Int) -> String {
        let value = Weight(hundredths: plate, unit: unit).formattedValue
        return count == 1 ? value : "\(count)×\(value)"
    }

    public var breakdown: String {
        let base = Weight(hundredths: countBar ? barHundredths : 0, unit: unit).formattedValue
        let label = loading == .barbell ? "bar" : loading == .machine ? "start" : "stack start"
        let plates = counts.keys.sorted(by: >).map { describe($0, count: counts[$0] ?? 0) }
        let prefix = "\(base) \(unit.rawValue) \(label)"
        guard !plates.isEmpty else { return prefix }
        return prefix + " + " + plates.joined(separator: " + ") + (loading == .stack ? "" : " per side")
    }

    public func changes(from prior: Self) -> String? {
        guard loading == prior.loading, unit == prior.unit, countBar == prior.countBar,
              barHundredths == prior.barHundredths else { return nil }
        var add = [String](), remove = [String]()
        for plate in Set(counts.keys).union(prior.counts.keys).sorted(by: >) {
            let delta = counts[plate, default: 0] - prior.counts[plate, default: 0]
            if delta > 0 { add.append(describe(plate, count: delta)) }
            if delta < 0 { remove.append(describe(plate, count: -delta)) }
        }
        var steps = [String]()
        if !remove.isEmpty { steps.append("Remove " + remove.joined(separator: " + ") + " " + unit.rawValue) }
        if !add.isEmpty { steps.append("Add " + add.joined(separator: " + ") + " " + unit.rawValue) }
        return steps.isEmpty ? nil : steps.joined(separator: " · ") + (loading == .stack ? "" : " per side")
    }
}
