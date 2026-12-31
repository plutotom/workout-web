import Foundation
import GRDB
import GrayedCore

public enum WorkoutCommandError: Error, Equatable, LocalizedError {
    case notFound
    case wrongOwner
    case deleted
    case notActive
    case notCompleted
    case resumeUnavailable
    case alreadyActive
    case noLoggedSets
    case templateDeleted
    case invalidSet

    public var errorDescription: String? {
        switch self {
        case .notFound: "That workout is not on this phone."
        case .wrongOwner: "That workout belongs to another account."
        case .deleted: "That workout was discarded."
        case .notActive: "That workout is already finished."
        case .notCompleted: "Finish the workout before editing it."
        case .resumeUnavailable: "You can resume a workout for one hour after finishing it."
        case .alreadyActive: "Finish or discard the workout in progress first."
        case .noLoggedSets: "Log at least one set first."
        case .templateDeleted: "This template has already been deleted."
        case .invalidSet: "Check the weight and enter valid reps or seconds."
        }
    }
}

extension WorkoutAggregate {
    static let recoveryWindow: Int64 = 60 * 60 * 1_000

    public var resumeDeadline: Date {
        Date(timeIntervalSince1970: (Double(workout.endedAt ?? 0) + Double(Self.recoveryWindow)) / 1000)
    }

    public func canResume(at now: Int64) -> Bool {
        guard workout.status == .completed, workout.deletedAt == nil,
              workout.details?.sessionKind != "health_summary", !exercises.isEmpty,
              let end = workout.endedAt, end >= workout.startedAt, now >= end
        else { return false }
        let (elapsed, overflow) = now.subtractingReportingOverflow(end)
        return !overflow && elapsed < Self.recoveryWindow
    }
}

extension GrayedStore {
    /// Returns the owner's active workout, creating one when none exists.
    public func activeOrNewWorkout(
        ownerId: String,
        accountId: String,
        templateId: String? = nil,
        now: Int64 = GrayedStore.nowMilliseconds()
    ) throws -> WorkoutAggregate {
        try database.writer.write { db in
            if let active = try Self.loadActiveWorkout(ownerId: ownerId, in: db) {
                return active
            }
            let created = try Self.makeActiveWorkout(ownerId: ownerId, templateId: templateId, now: now, in: db)
            _ = try Self.commitWorkoutAggregate(
                created,
                accountId: accountId,
                opId: UUID().uuidString,
                baseVersion: nil,
                createdAt: now,
                beforeOutboxCommit: nil,
                in: db
            )
            return created
        }
    }

    /// Tombstones the active workout and starts another in the same transaction.
    public func replaceActiveWorkout(
        ownerId: String,
        accountId: String,
        templateId: String? = nil,
        now: Int64 = GrayedStore.nowMilliseconds()
    ) throws -> WorkoutAggregate {
        try replaceActiveWorkout(ownerId: ownerId, accountId: accountId, templateId: templateId, now: now, beforeNewInsert: nil)
    }

    func replaceActiveWorkout(
        ownerId: String,
        accountId: String,
        templateId: String? = nil,
        now: Int64 = GrayedStore.nowMilliseconds(),
        beforeNewInsert: ((Database) throws -> Void)?
    ) throws -> WorkoutAggregate {
        try database.writer.write { db in
            if let active = try Self.loadActiveWorkout(ownerId: ownerId, in: db) {
                var tombstone = active
                tombstone.workout.deletedAt = now
                tombstone.workout.updatedAt = now
                _ = try Self.commitWorkoutAggregate(
                    tombstone,
                    accountId: accountId,
                    opId: UUID().uuidString,
                    baseVersion: nil,
                    createdAt: now,
                    beforeOutboxCommit: nil,
                    in: db
                )
            }
            if let beforeNewInsert {
                try beforeNewInsert(db)
            }
            let created = try Self.makeActiveWorkout(ownerId: ownerId, templateId: templateId, now: now, in: db)
            _ = try Self.commitWorkoutAggregate(
                created,
                accountId: accountId,
                opId: UUID().uuidString,
                baseVersion: nil,
                createdAt: now,
                beforeOutboxCommit: nil,
                in: db
            )
            return created
        }
    }

    private static func mode(for id: String, owner: String, in db: Database) throws -> TrackingMode {
        try SettingsRecord.fetchOne(db, key: owner)?.toModel().mode(for: id) ?? .defaultMode(for: id)
    }

    public func changeTracking(_ mode: TrackingMode, exerciseId: String, workoutId: String,
                               ownerId: String, now: Int64 = GrayedStore.nowMilliseconds()) throws -> WorkoutAggregate {
        try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: ownerId, now: now) { workout, db in
            guard let index = workout.exercises.firstIndex(where: { $0.exercise.id == exerciseId }) else {
                throw WorkoutCommandError.notFound
            }
            var row = workout.exercises[index]
            guard row.exercise.mode != mode else { return }
            guard !row.sets.contains(where: \.isCompleted) else { throw WorkoutCommandError.invalidSet }
            row.exercise.trackingMode = mode
            row.exercise.updatedAt = now
            for i in row.sets.indices {
                row.sets[i].reps = mode == .reps ? 0 : nil
                row.sets[i].durationSeconds = nil
                row.sets[i].templateSlot = nil
                row.sets[i].updatedAt = now
            }
            workout.exercises[index] = row
            try Self.remember([row.exercise.exerciseId: mode], owner: ownerId, now: now, in: db)
        }
    }

    public func addExercise(
        workoutId: String,
        ownerId: String,
        exerciseId: String,
        initialSetUnit: WeightUnit? = nil,
        accountId: String,
        now: Int64 = GrayedStore.nowMilliseconds()
    ) throws -> WorkoutAggregate {
        try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: accountId, now: now) { aggregate, db in
            let mode = try Self.mode(for: exerciseId, owner: ownerId, in: db)
            let exercise = WorkoutExercise(
                id: UUID().uuidString,
                ownerId: ownerId,
                workoutId: workoutId,
                position: aggregate.exercises.count,
                exerciseId: exerciseId,
                trackingMode: mode, createdAt: now,
                updatedAt: now
            )
            let sets = initialSetUnit.map { unit in
                [WorkoutSet(id: UUID().uuidString, ownerId: ownerId, workoutExerciseId: exercise.id,
                            position: 0, weight: .zero(unit), reps: mode == .time ? nil : 0, createdAt: now, updatedAt: now)]
            } ?? []
            aggregate.exercises.append(WorkoutExerciseAggregate(exercise: exercise, sets: sets))
        }
    }

    public func moveExercise(_ id: String, in workoutId: String, to position: Int,
                             ownerId: String, accountId: String, now: Int64 = GrayedStore.nowMilliseconds()
    ) throws -> WorkoutAggregate {
        try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: accountId, now: now) { workout, _ in
            guard let index = workout.exercises.firstIndex(where: { $0.exercise.id == id }),
                  workout.exercises.indices.contains(position) else { throw WorkoutCommandError.notFound }
            let row = workout.exercises.remove(at: index)
            workout.exercises.insert(row, at: position)
            Self.renumber(&workout, now: now)
        }
    }

    public func replaceExercise(_ id: String, in workoutId: String, with exerciseId: String,
                                unit: WeightUnit, ownerId: String, accountId: String,
                                now: Int64 = GrayedStore.nowMilliseconds()) throws -> WorkoutAggregate {
        try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: accountId, now: now) { workout, db in
            guard let index = workout.exercises.firstIndex(where: { $0.exercise.id == id }),
                  workout.exercises[index].exercise.exerciseId != exerciseId else { throw WorkoutCommandError.notFound }
            var original = workout.exercises.remove(at: index)
            let pending = original.sets.filter { !$0.isCompleted }
            original.sets.removeAll { !$0.isCompleted }
            if !original.sets.isEmpty {
                for i in original.sets.indices { original.sets[i].position = i }
                workout.exercises.insert(original, at: index)
            }
            // A different lift must not inherit a machine, template slot or prescribed load.
            let mode = try Self.mode(for: exerciseId, owner: ownerId, in: db)
            let lift = WorkoutExercise(id: UUID().uuidString, ownerId: ownerId, workoutId: workoutId,
                position: index, exerciseId: exerciseId, trackingMode: mode, createdAt: now, updatedAt: now)
            let sets = (0..<max(1, pending.count)).map { position in
                WorkoutSet(id: UUID().uuidString, ownerId: ownerId, workoutExerciseId: lift.id,
                    position: position, weight: .zero(unit), reps: mode == .time ? nil : 0, createdAt: now, updatedAt: now)
            }
            workout.exercises.insert(WorkoutExerciseAggregate(exercise: lift, sets: sets), at: index)
            Self.renumber(&workout, now: now)
        }
    }

    private static func renumber(_ workout: inout WorkoutAggregate, now: Int64) {
        for i in workout.exercises.indices where workout.exercises[i].exercise.position != i {
            workout.exercises[i].exercise.position = i
            workout.exercises[i].exercise.updatedAt = now
        }
    }

    /// Extra sets have no template origin, even when planned rows are still open.
    public func addPendingSet(
        workoutId: String, ownerId: String, workoutExerciseId: String,
        unit: WeightUnit, accountId: String, now: Int64 = GrayedStore.nowMilliseconds()
    ) throws -> WorkoutAggregate {
        try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: accountId, now: now) { aggregate, _ in
            guard let index = aggregate.exercises.firstIndex(where: { $0.exercise.id == workoutExerciseId }) else {
                throw WorkoutCommandError.notFound
            }
            let sets = aggregate.exercises[index].sets
            let previous = sets.last(where: \.isCompleted)
            let row = WorkoutSet(id: UUID().uuidString, ownerId: ownerId, workoutExerciseId: workoutExerciseId,
                                 position: sets.count, weight: previous?.weight ?? .zero(unit),
                                 reps: aggregate.exercises[index].exercise.mode == .time ? nil : previous?.reps ?? 0,
                                 plates: previous?.plates, durationSeconds: previous?.durationSeconds, createdAt: now, updatedAt: now)
            aggregate.exercises[index].sets.append(row)
        }
    }

    /// Save a calculator selection without marking a pending row complete.
    public func applyPlates(workoutId: String, ownerId: String, setId: String, weight: Weight,
                            plates: StoredPlateComposition, accountId: String,
                            now: Int64 = GrayedStore.nowMilliseconds()) throws -> WorkoutAggregate {
        guard plates.matches(weight), weight.hundredths <= WeightInput.maximumHundredths
        else { throw WorkoutCommandError.invalidSet }
        return try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: accountId, now: now) { workout, _ in
            for i in workout.exercises.indices {
                guard let j = workout.exercises[i].sets.firstIndex(where: { $0.id == setId }) else { continue }
                workout.exercises[i].sets[j].weight = weight
                workout.exercises[i].sets[j].plates = plates
                workout.exercises[i].sets[j].updatedAt = now
                return
            }
            throw WorkoutCommandError.notFound
        }
    }

    public func logSet(
        workoutId: String,
        ownerId: String,
        workoutExerciseId: String,
        setId: String? = nil,
        weight: Weight,
        reps: Int? = nil, durationSeconds: Int? = nil,
        plates: StoredPlateComposition? = nil,
        accountId: String,
        now: Int64 = GrayedStore.nowMilliseconds()
    ) throws -> WorkoutAggregate {
        guard weight.hundredths >= 0, weight.hundredths <= WeightInput.maximumHundredths else {
            throw WorkoutCommandError.invalidSet
        }
        return try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: accountId, now: now) { aggregate, _ in
            guard let index = aggregate.exercises.firstIndex(where: { $0.exercise.id == workoutExerciseId }) else {
                throw WorkoutCommandError.notFound
            }
            let mode = aggregate.exercises[index].exercise.mode
            guard mode.range.contains(durationSeconds ?? reps ?? 0),
                  mode == .time ? reps == nil : durationSeconds == nil else {
                throw WorkoutCommandError.invalidSet
            }
            let pending = aggregate.exercises[index].sets.firstIndex { row in
                if let setId { return row.id == setId }
                return !row.isCompleted
            }
            if setId != nil && pending == nil { throw WorkoutCommandError.notFound }
            if let pending {
                var set = aggregate.exercises[index].sets[pending]
                set.weight = weight
                set.plates = plates?.matches(weight) == true ? plates : nil
                set.reps = reps
                set.durationSeconds = durationSeconds
                set.completedAt = set.completedAt ?? now
                set.updatedAt = now
                aggregate.exercises[index].sets[pending] = set
                return
            }
            let set = WorkoutSet(
                id: UUID().uuidString,
                ownerId: ownerId,
                workoutExerciseId: workoutExerciseId,
                position: aggregate.exercises[index].sets.count,
                weight: weight,
                reps: reps,
                plates: plates,
                completedAt: now,
                durationSeconds: durationSeconds, createdAt: now,
                updatedAt: now
            )
            aggregate.exercises[index].sets.append(set)
        }
    }

    public func removeExercise(
        workoutId: String,
        ownerId: String,
        workoutExerciseId: String,
        accountId: String,
        now: Int64 = GrayedStore.nowMilliseconds()
    ) throws -> WorkoutAggregate {
        try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: accountId, now: now) { aggregate, _ in
            aggregate.exercises.removeAll { exercise in
                exercise.exercise.id == workoutExerciseId && !exercise.sets.contains(where: \.isCompleted)
            }
            for index in aggregate.exercises.indices {
                aggregate.exercises[index].exercise.position = index
                aggregate.exercises[index].exercise.updatedAt = now
            }
        }
    }

    public func removeSet(
        workoutId: String,
        ownerId: String,
        setId: String,
        accountId: String,
        now: Int64 = GrayedStore.nowMilliseconds()
    ) throws -> WorkoutAggregate {
        try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: accountId, now: now) { aggregate, _ in
            for index in aggregate.exercises.indices {
                aggregate.exercises[index].sets.removeAll { $0.id == setId }
                for setIndex in aggregate.exercises[index].sets.indices {
                    aggregate.exercises[index].sets[setIndex].position = setIndex
                }
            }
        }
    }

    public func finishWorkout(
        workoutId: String,
        ownerId: String,
        accountId: String,
        now: Int64 = GrayedStore.nowMilliseconds()
    ) throws -> WorkoutAggregate {
        try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: accountId, now: now) { aggregate, db in
            let logged = aggregate.exercises.contains { exercise in
                exercise.sets.contains { $0.completedAt != nil && $0.deletedAt == nil }
            }
            guard logged else { throw WorkoutCommandError.noLoggedSets }
            // History and sync contain logged sets only. Keep unused slots locally for Undo.
            try db.execute(sql: "DELETE FROM workoutRecovery WHERE endedAt <= ? OR workoutId = ?",
                           arguments: [now - WorkoutAggregate.recoveryWindow, workoutId])
            let pending = aggregate.exercises.flatMap(\.sets).filter { !$0.isCompleted }
            if !pending.isEmpty {
                try db.execute(sql: "INSERT INTO workoutRecovery VALUES (?, ?, ?)",
                               arguments: [workoutId, now, try JSONEncoder().encode(pending)])
            }
            for index in aggregate.exercises.indices {
                aggregate.exercises[index].sets.removeAll { !$0.isCompleted }
                for position in aggregate.exercises[index].sets.indices {
                    aggregate.exercises[index].sets[position].position = position
                }
            }
            aggregate.workout.status = .completed
            aggregate.workout.endedAt = now
        }
    }

    public func resumeWorkout(
        workoutId: String, ownerId: String, accountId: String,
        now: Int64 = GrayedStore.nowMilliseconds()
    ) throws -> WorkoutAggregate {
        try database.writer.write { db in
            var row = try Self.requireWorkout(id: workoutId, ownerId: ownerId, in: db)
            guard row.canResume(at: now) else { throw WorkoutCommandError.resumeUnavailable }
            guard try Self.loadActiveWorkout(ownerId: ownerId, in: db) == nil else {
                throw WorkoutCommandError.alreadyActive
            }
            if let data = try Data.fetchOne(db,
                sql: "SELECT pendingSets FROM workoutRecovery WHERE workoutId = ? AND endedAt = ?",
                arguments: [workoutId, row.workout.endedAt]) {
                // Merge into the latest saved exercises, preserving any subsequent history edits.
                let pending = try JSONDecoder().decode([WorkoutSet].self, from: data)
                for index in row.exercises.indices {
                    var exercise = row.exercises[index]
                    for set in pending where set.workoutExerciseId == exercise.exercise.id
                        && !exercise.sets.contains(where: { $0.id == set.id }) {
                        exercise.sets.insert(set, at: min(max(0, set.position), exercise.sets.count))
                    }
                    for i in exercise.sets.indices { exercise.sets[i].position = i }
                    row.exercises[index] = exercise
                }
                try db.execute(sql: "DELETE FROM workoutRecovery WHERE workoutId = ?", arguments: [workoutId])
            }
            row.workout.status = .active
            row.workout.endedAt = nil
            row.workout.updatedAt = max(now, row.workout.updatedAt + 1)
            _ = try Self.commitWorkoutAggregate(row, accountId: accountId, opId: UUID().uuidString,
                baseVersion: nil, createdAt: now, beforeOutboxCommit: nil, in: db)
            return row
        }
    }

    public func discardWorkout(
        workoutId: String,
        ownerId: String,
        accountId: String,
        now: Int64 = GrayedStore.nowMilliseconds()
    ) throws {
        _ = try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: accountId, now: now) { aggregate, _ in
            aggregate.workout.deletedAt = now
        }
    }

    /// Replaces a finished workout's exercises and sets. Identity, status, and times stay as stored.
    public func saveFinishedWorkout(
        _ edited: WorkoutAggregate,
        ownerId: String,
        accountId: String,
        now: Int64 = GrayedStore.nowMilliseconds()
    ) throws -> WorkoutAggregate {
        let logged = edited.exercises.contains { exercise in
            exercise.sets.contains { $0.completedAt != nil && $0.deletedAt == nil && $0.matches(exercise.exercise.mode) }
        }
        guard logged else { throw WorkoutCommandError.noLoggedSets }
        return try database.writer.write { db in
            let stored = try Self.requireWorkout(id: edited.workout.id, ownerId: ownerId, in: db)
            guard stored.workout.status == .completed else { throw WorkoutCommandError.notCompleted }
            var next = edited
            next.workout = stored.workout
            next.workout.updatedAt = now
            next.exercises = edited.exercises.enumerated().map { index, exerciseAggregate in
                var exercise = exerciseAggregate.exercise
                exercise.ownerId = ownerId
                exercise.workoutId = stored.workout.id
                exercise.position = index
                exercise.deletedAt = nil
                let sets = exerciseAggregate.sets.enumerated().map { setIndex, set in
                    var set = set
                    set.ownerId = ownerId
                    set.workoutExerciseId = exercise.id
                    set.position = setIndex
                    return set
                }
                return WorkoutExerciseAggregate(exercise: exercise, sets: sets)
            }
            _ = try Self.commitWorkoutAggregate(
                next,
                accountId: accountId,
                opId: UUID().uuidString,
                baseVersion: nil,
                createdAt: now,
                beforeOutboxCommit: nil,
                in: db
            )
            return next
        }
    }

    public func deleteWorkout(
        workoutId: String,
        ownerId: String,
        accountId: String,
        now: Int64 = GrayedStore.nowMilliseconds()
    ) throws {
        _ = try database.writer.write { db in
            var stored = try Self.requireWorkout(id: workoutId, ownerId: ownerId, in: db)
            guard stored.workout.status == .completed else { throw WorkoutCommandError.notCompleted }
            stored.workout.deletedAt = now
            stored.workout.updatedAt = now
            _ = try Self.commitWorkoutAggregate(
                stored,
                accountId: accountId,
                opId: UUID().uuidString,
                baseVersion: nil,
                createdAt: now,
                beforeOutboxCommit: nil,
                in: db
            )
            return stored
        }
    }

    public func fetchOwnedWorkout(id: String, ownerId: String) throws -> WorkoutAggregate? {
        try database.reader.read { db in
            guard let aggregate = try Self.loadWorkout(id: id, in: db) else { return nil }
            guard aggregate.workout.ownerId == ownerId, aggregate.workout.deletedAt == nil else { return nil }
            return aggregate
        }
    }

    public func completedWorkouts(ownerId: String) throws -> [WorkoutAggregate] {
        try fetchWorkouts(ownerId: ownerId).filter { $0.workout.status == .completed }
    }

    private func mutateActive(
        workoutId: String,
        ownerId: String,
        accountId: String,
        now: Int64,
        change: (inout WorkoutAggregate, Database) throws -> Void
    ) throws -> WorkoutAggregate {
        try database.writer.write { db in
            var aggregate = try Self.requireWorkout(id: workoutId, ownerId: ownerId, in: db)
            guard aggregate.workout.status == .active else { throw WorkoutCommandError.notActive }
            try change(&aggregate, db)
            // The server resolves queued snapshots with the same base version
            // by updatedAt. Logging the last draft and finishing can share a millisecond.
            aggregate.workout.updatedAt = max(now, aggregate.workout.updatedAt + 1)
            _ = try Self.commitWorkoutAggregate(
                aggregate,
                accountId: accountId,
                opId: UUID().uuidString,
                baseVersion: nil,
                createdAt: now,
                beforeOutboxCommit: nil,
                in: db
            )
            return aggregate
        }
    }

    private static func requireWorkout(id: String, ownerId: String, in db: Database) throws -> WorkoutAggregate {
        guard let aggregate = try loadWorkout(id: id, in: db) else { throw WorkoutCommandError.notFound }
        guard aggregate.workout.ownerId == ownerId else { throw WorkoutCommandError.wrongOwner }
        guard aggregate.workout.deletedAt == nil else { throw WorkoutCommandError.deleted }
        return aggregate
    }

    private static func loadWorkout(id: String, in db: Database) throws -> WorkoutAggregate? {
        guard let record = try WorkoutRecord.fetchOne(db, key: id) else { return nil }
        return try hydrateWorkoutAggregate(record, in: db)
    }

    private static func loadActiveWorkout(ownerId: String, in db: Database) throws -> WorkoutAggregate? {
        guard let record = try WorkoutRecord.fetchOne(
            db,
            sql: "SELECT * FROM workout WHERE ownerId = ? AND status = 'active' AND deletedAt IS NULL LIMIT 1",
            arguments: [ownerId]
        ) else { return nil }
        return try hydrateWorkoutAggregate(record, in: db)
    }

    private static func startingPlaceId(ownerId: String, templateId: String?, in db: Database) throws -> String? {
        // Validate the last completion's gym before falling back to the account default.
        if let templateId, let remembered = try String.fetchOne(db, sql: """
            SELECT id FROM place WHERE ownerId = ? AND archivedAt IS NULL AND deletedAt IS NULL
            AND id = (
                SELECT placeId FROM workout
                WHERE ownerId = ? AND templateId = ? AND status = 'completed' AND deletedAt IS NULL
                ORDER BY endedAt DESC, startedAt DESC, id LIMIT 1
            )
            """, arguments: [ownerId, ownerId, templateId]) {
            return remembered
        }
        return try String.fetchOne(db, sql: """
            SELECT id FROM place WHERE ownerId = ? AND isDefault AND archivedAt IS NULL
            AND deletedAt IS NULL ORDER BY updatedAt DESC, id LIMIT 1
            """, arguments: [ownerId])
    }

    private static func makeActiveWorkout(
        ownerId: String, templateId: String?, now: Int64, in db: Database
    ) throws -> WorkoutAggregate {
        let placeId = try startingPlaceId(ownerId: ownerId, templateId: templateId, in: db)
        let workout = Workout(id: UUID().uuidString, ownerId: ownerId, status: .active, startedAt: now,
                              placeId: placeId, templateId: templateId, createdAt: now, updatedAt: now)
        guard let templateId else { return WorkoutAggregate(workout: workout, exercises: []) }
        let template = try ownedTemplate(templateId, ownerId: ownerId, in: db)
        let unit = try SettingsRecord.fetchOne(db, key: ownerId)?.toModel().defaultUnit ?? .lb
        let rows = try template.exercises.filter { $0.deletedAt == nil }.enumerated().map { index, row in
            guard (1...100).contains(row.setCount) else { throw WorkoutCommandError.invalidSet }
            let exercise = WorkoutExercise(id: UUID().uuidString, ownerId: ownerId, workoutId: workout.id,
                position: index, exerciseId: row.exerciseId,
                machineId: try presetMachine(for: row, workout: workout, in: db),
                templateExerciseId: row.id, trackingMode: row.mode, createdAt: now, updatedAt: now)
            let sets = row.resolvedTargets.enumerated().map { position, target in
                WorkoutSet(id: UUID().uuidString, ownerId: ownerId, workoutExerciseId: exercise.id,
                    position: position, weight: target.weight ?? .zero(unit), reps: row.mode == .time ? nil : target.reps ?? 0,
                    templateSlot: TemplateSlot(position: position, target: target),
                    durationSeconds: target.durationSeconds, createdAt: now, updatedAt: now)
            }
            return WorkoutExerciseAggregate(exercise: exercise, sets: sets)
        }
        guard !rows.isEmpty else { throw WorkoutCommandError.notFound }
        return WorkoutAggregate(workout: workout, exercises: rows)
    }

    // Template and machine aggregates may arrive out of order. A stale or
    // unavailable reference must never prevent the workout from starting.
    private static func presetMachine(for row: TemplateExercise, workout: Workout, in db: Database) throws -> String? {
        guard let gym = workout.placeId, let id = row.machineByPlace?[gym],
              let machine = try MachineRecord.fetchOne(db, key: id)?.toModel() else { return nil }
        let previous = machine.exerciseId == nil
            ? try legacyMachineLifts(ownerId: workout.ownerId, in: db)[id] ?? [] : []
        return machine.isAvailable(for: row.exerciseId, in: workout, previousLifts: previous) ? id : nil
    }

    /// Only an explicit request changes the template. Ordinary selections stay in this workout.
    public func saveMachinePreference(workoutId: String, workoutExerciseId: String, ownerId: String) throws {
        try database.writer.write { db in
            let active = try Self.requireWorkout(id: workoutId, ownerId: ownerId, in: db)
            guard active.workout.status == .active else { throw WorkoutCommandError.notActive }
            guard let gym = active.workout.placeId, let templateId = active.workout.templateId,
                  let exercise = active.exercises.first(where: { $0.exercise.id == workoutExerciseId })?.exercise,
                  let origin = exercise.templateExerciseId else { throw WorkoutCommandError.notFound }
            var template = try Self.ownedTemplate(templateId, ownerId: ownerId, in: db)
            guard let index = template.exercises.firstIndex(where: {
                $0.id == origin && $0.exerciseId == exercise.exerciseId && $0.deletedAt == nil
            }) else { throw WorkoutCommandError.notFound }
            var row = template.exercises[index]
            var preferences = row.machineByPlace ?? [:]
            preferences[gym] = exercise.machineId
            row.machineByPlace = preferences.isEmpty ? nil : preferences
            guard try Self.presetMachine(for: row, workout: active.workout, in: db) == exercise.machineId else {
                throw WorkoutCommandError.notFound
            }
            let now = max(Self.nowMilliseconds(), template.template.updatedAt + 1)
            row.updatedAt = now
            template.exercises[index] = row
            template.template.updatedAt = now
            _ = try Self.commitTemplate(template, accountId: ownerId, createdAt: now, in: db)
        }
    }

    public func deleteTemplate(id: String, ownerId: String, now: Int64 = GrayedStore.nowMilliseconds()) throws {
        try database.writer.write { db in
            guard let record = try TemplateRecord.fetchOne(db, key: id) else { throw WorkoutCommandError.notFound }
            guard record.ownerId == ownerId else { throw WorkoutCommandError.wrongOwner }
            guard record.deletedAt == nil else { return }
            var aggregate = try Self.hydrateTemplateAggregate(record, in: db)
            let timestamp = max(now, aggregate.template.updatedAt + 1)
            aggregate.template.deletedAt = timestamp
            aggregate.template.updatedAt = timestamp
            _ = try Self.commitTemplate(aggregate, accountId: ownerId, createdAt: timestamp, in: db)
        }
    }

    private static func ownedTemplate(_ id: String, ownerId: String, in db: Database) throws -> TemplateAggregate {
        guard let row = try TemplateRecord.fetchOne(db, key: id), row.deletedAt == nil else {
            throw WorkoutCommandError.notFound
        }
        guard row.ownerId == ownerId else { throw WorkoutCommandError.wrongOwner }
        let template = try hydrateTemplateAggregate(row, in: db)
        guard template.exercises.allSatisfy({ $0.ownerId == ownerId }) else { throw WorkoutCommandError.wrongOwner }
        return template
    }

    /// A separate, opt-in transaction after finish. Re-read both aggregates so
    /// an old prompt cannot restore a deleted template or overwrite newer edits.
    @discardableResult
    public func updateTemplateTargets(workoutId: String, ownerId: String,
                                      now: Int64 = GrayedStore.nowMilliseconds()) throws -> Bool {
        try database.writer.write { db in
            let completed = try Self.requireWorkout(id: workoutId, ownerId: ownerId, in: db)
            guard completed.workout.status == .completed else { throw WorkoutCommandError.notCompleted }
            guard let id = completed.workout.templateId,
                  let record = try TemplateRecord.fetchOne(db, key: id),
                  record.ownerId == ownerId, record.deletedAt == nil else { return false }
            let current = try Self.hydrateTemplateAggregate(record, in: db)
            guard let next = current.updatingTargets(from: completed, now: max(now, current.template.updatedAt + 1))
            else { return false }
            _ = try Self.commitTemplate(next, accountId: ownerId, createdAt: now, in: db)
            return true
        }
    }

    public func updateStickyNote(workoutId: String, workoutExerciseId: String, note: String, ownerId: String) throws {
        let now = Self.nowMilliseconds()
        _ = try database.writer.write { db in
            let workout = try Self.requireWorkout(id: workoutId, ownerId: ownerId, in: db)
            guard workout.workout.status == .active else { throw WorkoutCommandError.notActive }
            guard let templateId = workout.workout.templateId,
                  let exercise = workout.exercises.first(where: { $0.exercise.id == workoutExerciseId })?.exercise,
                  let origin = exercise.templateExerciseId else { throw WorkoutCommandError.notFound }
            var template = try Self.ownedTemplate(templateId, ownerId: ownerId, in: db)
            guard let index = template.exercises.firstIndex(where: {
                $0.id == origin && $0.exerciseId == exercise.exerciseId && $0.deletedAt == nil
            }) else { throw WorkoutCommandError.notFound }
            let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
            template.exercises[index].stickyNote = trimmed.isEmpty ? nil : trimmed
            template.exercises[index].updatedAt = now
            template.template.updatedAt = now
            return try Self.commitTemplate(template, accountId: ownerId, createdAt: now, in: db)
        }
    }

    public func fetchPlaces(ownerId: String) throws -> [Place] {
        try database.reader.read { db in
            try PlaceRecord.fetchAll(db, sql: """
                SELECT * FROM place WHERE ownerId = ? AND archivedAt IS NULL AND deletedAt IS NULL
                ORDER BY isDefault DESC, name COLLATE NOCASE
                """, arguments: [ownerId]).map { $0.toModel() }
        }
    }

    public func fetchMachines(ownerId: String) throws -> [Machine] {
        try database.reader.read { db in
            try MachineRecord.fetchAll(db, sql: """
                SELECT * FROM machine WHERE ownerId = ? AND archivedAt IS NULL AND deletedAt IS NULL
                ORDER BY name COLLATE NOCASE
                """, arguments: [ownerId]).map { $0.toModel() }
        }
    }

    public func switchPlace(workoutId: String, placeId: String?, ownerId: String) throws -> WorkoutAggregate {
        let now = Self.nowMilliseconds()
        return try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: ownerId, now: now) { aggregate, db in
            if let placeId {
                guard let place = try PlaceRecord.fetchOne(db, key: placeId), place.ownerId == ownerId,
                      place.deletedAt == nil, place.archivedAt == nil else { throw WorkoutCommandError.notFound }
            }
            guard aggregate.workout.placeId != placeId else { return }
            aggregate.workout.placeId = placeId
            var presets: [String: TemplateExercise] = [:]
            if placeId != nil, let templateId = aggregate.workout.templateId,
               let template = try TemplateRecord.fetchOne(db, key: templateId),
               template.ownerId == ownerId, template.deletedAt == nil {
                for row in try Self.hydrateTemplateAggregate(template, in: db).exercises
                    where row.ownerId == ownerId && row.deletedAt == nil {
                    presets[row.id] = row
                }
            }
            for i in aggregate.exercises.indices {
                let exercise = aggregate.exercises[i].exercise
                var machineId: String?
                if let origin = exercise.templateExerciseId, let row = presets[origin],
                   row.exerciseId == exercise.exerciseId {
                    machineId = try Self.presetMachine(for: row, workout: aggregate.workout, in: db)
                }
                guard exercise.machineId != machineId else { continue }
                aggregate.exercises[i].exercise.machineId = machineId
                aggregate.exercises[i].exercise.updatedAt = now
            }
        }
    }

    /// Older machines have no exercise scope. Only offer them on lifts where
    /// they were used, including a still-active selection after an upgrade.
    public func legacyMachineLifts(ownerId: String) throws -> [String: Set<String>] {
        try database.reader.read { db in try Self.legacyMachineLifts(ownerId: ownerId, in: db) }
    }

    private static func legacyMachineLifts(ownerId: String, in db: Database) throws -> [String: Set<String>] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT DISTINCT m.id, e.exerciseId FROM machine m
            JOIN workout_exercise e ON e.machineId = m.id AND e.ownerId = m.ownerId
            JOIN workout w ON w.id = e.workoutId AND w.ownerId = m.ownerId AND w.placeId = m.placeId
            WHERE m.ownerId = ? AND m.exerciseId IS NULL AND w.deletedAt IS NULL AND e.deletedAt IS NULL
            """, arguments: [ownerId])
        var result: [String: Set<String>] = [:]
        for row in rows { result[row["id"], default: []].insert(row["exerciseId"]) }
        return result
    }

    /// Create a distinct station (or explicitly link an unused legacy row) and
    /// select it together, including both outbox entries, even while offline.
    public func addAndSelectMachine(workoutId: String, workoutExerciseId: String, placeId: String,
                                    name: String, existingId: String? = nil, ownerId: String) throws -> WorkoutAggregate {
        let now = Self.nowMilliseconds()
        return try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: ownerId, now: now) { aggregate, db in
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, aggregate.workout.placeId == placeId,
                  let index = aggregate.exercises.firstIndex(where: {
                      $0.exercise.id == workoutExerciseId && $0.exercise.deletedAt == nil
                  }) else { throw WorkoutCommandError.notFound }
            let lift = aggregate.exercises[index].exercise.exerciseId
            var machine = Machine(id: UUID().uuidString, ownerId: ownerId, placeId: placeId,
                                  exerciseId: lift, name: trimmed, createdAt: now, updatedAt: now)
            if let existingId {
                guard let old = try MachineRecord.fetchOne(db, key: existingId),
                      old.ownerId == ownerId, old.placeId == placeId, old.exerciseId == nil,
                      old.archivedAt == nil, old.deletedAt == nil,
                      try Self.legacyMachineLifts(ownerId: ownerId, in: db)[existingId] == nil
                else { throw WorkoutCommandError.notFound }
                machine = old.toModel()
                machine.exerciseId = lift
                machine.updatedAt = now
            }
            _ = try Self.commitMachine(machine, accountId: ownerId, createdAt: now, in: db)
            aggregate.exercises[index].exercise.machineId = machine.id
            aggregate.exercises[index].exercise.updatedAt = now
        }
    }

    public func selectMachine(workoutId: String, workoutExerciseId: String, machineId: String?,
                              ownerId: String) throws -> WorkoutAggregate {
        let now = Self.nowMilliseconds()
        return try mutateActive(workoutId: workoutId, ownerId: ownerId, accountId: ownerId, now: now) { aggregate, db in
            guard let index = aggregate.exercises.firstIndex(where: { $0.exercise.id == workoutExerciseId }) else {
                throw WorkoutCommandError.notFound
            }
            if let machineId {
                guard let machine = try MachineRecord.fetchOne(db, key: machineId)?.toModel(),
                      machine.ownerId == ownerId, machine.placeId == aggregate.workout.placeId,
                      machine.deletedAt == nil, machine.archivedAt == nil else { throw WorkoutCommandError.notFound }
                let lift = aggregate.exercises[index].exercise.exerciseId
                let previous = machine.exerciseId == nil
                    ? try Self.legacyMachineLifts(ownerId: ownerId, in: db)[machineId] ?? [] : []
                // Pre-v3 callers can still make the first association of an unused machine.
                guard (machine.exerciseId == nil && previous.isEmpty) ||
                      machine.isAvailable(for: lift, in: aggregate.workout, previousLifts: previous)
                else { throw WorkoutCommandError.notFound }
            }
            aggregate.exercises[index].exercise.machineId = machineId
            aggregate.exercises[index].exercise.updatedAt = now
        }
    }
}
