public struct SetTarget: Codable, Hashable, Sendable {
    public var durationSeconds: Int?
    public var reps: Int?
    public var weight: Weight?

    public init(reps: Int? = nil, durationSeconds: Int? = nil, weight: Weight? = nil) {
        self.durationSeconds = durationSeconds
        self.reps = reps
        self.weight = weight
    }
}

/// The original index survives deletion and renumbering of logged sets.
/// The copied target lets us detect edits made since the workout started.
public struct TemplateSlot: Codable, Hashable, Sendable {
    public let position: Int
    public let target: SetTarget

    public init(position: Int, target: SetTarget) {
        self.position = position
        self.target = target
    }
}

extension TemplateExercise {
    /// Keep uniform fields accurate for older readers without applying a
    /// variable prescription's first weight or rep count to every set.
    public mutating func replaceTargets(_ targets: [SetTarget]) {
        setCount = targets.count
        setTargets = targets
        let first = targets.first
        targetReps = targets.allSatisfy { $0.reps == first?.reps } ? first?.reps : nil
        presetWeight = targets.allSatisfy { $0.weight == first?.weight } ? first?.weight : nil
    }

    /// Missing slots inherit the legacy uniform prescription. An explicit empty
    /// target, including a blank weight, takes precedence over either default.
    public var resolvedTargets: [SetTarget] {
        guard (1...100).contains(setCount) else { return [] }
        let uniform = SetTarget(reps: targetReps, weight: presetWeight)
        return (0..<setCount).map { index in
            if let setTargets, setTargets.indices.contains(index) { return setTargets[index] }
            return uniform
        }
    }
}

extension TemplateAggregate {
    /// Only update logged, originally planned slots still matching their starting
    /// prescription. Never infer an origin from exercise order or lift name.
    public func updatingTargets(from completed: WorkoutAggregate, now: Int64) -> Self? {
        let workout = completed.workout
        guard workout.status == .completed, workout.deletedAt == nil, template.deletedAt == nil,
              workout.templateId == template.id, workout.ownerId == template.ownerId else { return nil }
        var result = self
        var changed = false
        for section in completed.exercises {
            let exercise = section.exercise
            guard exercise.ownerId == template.ownerId, exercise.workoutId == workout.id,
                  exercise.deletedAt == nil, let origin = exercise.templateExerciseId,
                  let index = exercises.firstIndex(where: { $0.id == origin }) else { continue }
            let row = exercises[index]
            guard row.ownerId == template.ownerId, row.templateId == template.id,
                  row.mode == exercise.mode, row.exerciseId == exercise.exerciseId, row.deletedAt == nil,
                  (row.setTargets?.count ?? 0) <= row.setCount else { continue }
            var targets = row.resolvedTargets
            for set in section.sets {
                guard set.isCompleted, set.deletedAt == nil, set.ownerId == template.ownerId,
                      set.workoutExerciseId == exercise.id, set.matches(row.mode),
                      (0...WeightInput.maximumHundredths).contains(set.weight.hundredths),
                      let slot = set.templateSlot, targets.indices.contains(slot.position),
                      targets[slot.position] == slot.target else { continue }
                targets[slot.position] = set.target
            }
            guard targets != row.resolvedTargets else { continue }
            result.exercises[index].replaceTargets(targets)
            result.exercises[index].updatedAt = now
            changed = true
        }
        guard changed else { return nil }
        result.template.updatedAt = now
        return result
    }
}

/// A pending slot can prefill the editor without becoming a user edit.
/// Keep text (including incomplete decimals) intact until the user logs it.
public struct SetDraft: Equatable, Sendable {
    public var reps: String
    public var weight: String { didSet { if weight != oldValue { plates = nil } } }
    public var unit: WeightUnit? { didSet { if unit != oldValue { plates = nil } } }
    public var plates: StoredPlateComposition?

    public mutating func suggest(_ value: Weight, plates setup: StoredPlateComposition?) {
        if weight.isEmpty {
            weight = WeightInput.text(for: value)
            unit = value.unit
        }
        if unit == value.unit, WeightInput.hundredths(from: weight) == value.hundredths,
           setup?.matches(value) == true {
            plates = setup
        }
    }

    public init(_ target: SetTarget = SetTarget()) {
        reps = (target.durationSeconds ?? target.reps).map(String.init) ?? ""
        weight = target.weight.map { WeightInput.text(for: $0) } ?? ""
        unit = target.weight?.unit
    }

    public init(pending: WorkoutSet?) {
        guard let pending, !pending.isCompleted else {
            self.init()
            return
        }
        if let plates = pending.plates, plates.matches(pending.weight) {
            self.init(SetTarget(reps: pending.measurement > 0 ? pending.measurement : nil, weight: pending.weight))
            self.plates = plates
            return
        }
        // Legacy pending sets used zero for an absent preset.
        self.init(pending.templateSlot?.target ?? SetTarget(
            reps: pending.measurement > 0 ? pending.measurement : nil,
            weight: pending.weight.hundredths > 0 ? pending.weight : nil
        ))
    }

    public var isEmpty: Bool { weight.isEmpty && reps.isEmpty }
}
