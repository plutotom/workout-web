import Foundation
import GrayedCore
import Testing
@testable import GrayedStore

@Suite("Reps and time")
struct TimedTrackingTests {
    let owner = SampleData.ownerId

    @Test func offlineWeightedHold() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let finished: WorkoutAggregate
        let lift = "custom:dead-hang"
        do {
            let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: path.path))
            let id = try store.activeOrNewWorkout(ownerId: owner, accountId: owner).workout.id
            let added = try store.addExercise(workoutId: id, ownerId: owner, exerciseId: lift,
                                              initialSetUnit: .lb, accountId: owner)
            let row = added.exercises[0].exercise.id
            #expect(added.exercises[0].exercise.mode == .reps)
            _ = try store.changeTracking(.time, exerciseId: row, workoutId: id, ownerId: owner)
            #expect(throws: WorkoutCommandError.invalidSet) {
                _ = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: row,
                                     weight: .zero(.lb), reps: 30, accountId: owner)
            }
            _ = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: row,
                                 weight: Weight(hundredths: 2000, unit: .lb), durationSeconds: 90, accountId: owner)
            #expect(throws: WorkoutCommandError.invalidSet) {
                _ = try store.changeTracking(.reps, exerciseId: row, workoutId: id, ownerId: owner)
            }
            finished = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner)
        }
        let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: path.path))
        #expect(try store.fetchWorkoutAggregate(id: finished.workout.id) == finished)
        let server = InMemorySyncServer()
        let engine = SyncEngine(store: store, transport: server)
        _ = try await engine.flushOutbox(accountId: owner)
        _ = try await engine.flushOutbox(accountId: owner)
        let fresh = GrayedStore(database: try DatabaseManager.inMemory())
        _ = try await SyncEngine(store: fresh, transport: server).pull(accountId: owner)
        #expect(try fresh.fetchWorkoutAggregate(id: finished.workout.id) == finished)
        let id = try fresh.activeOrNewWorkout(ownerId: owner, accountId: owner).workout.id
        let next = try fresh.addExercise(workoutId: id, ownerId: owner, exerciseId: lift, accountId: owner)
        var section = next.exercises[0]
        #expect(section.exercise.mode == .time)
        #expect(try fresh.fetchSettings(ownerId: "other") == nil)
        let set = finished.exercises[0].sets[0]
        #expect(set.measurementText == "1m 30s" && set.reps == nil && set.weight.hundredths == 2000)
        let sessions = ExerciseLibrary(ownerId: owner, custom: [], workouts: [finished]).sessions[lift] ?? []
        #expect(sessions.count == 1)
        for metric in [ProgressMetric.estimatedMax, .volume, .mostReps] {
            #expect(metric.series(sessions, unit: .lb).isEmpty)
        }
        func suggestion(_ row: WorkoutExerciseAggregate) -> RememberedSet? {
            RememberedWeightSelector.suggestion(in: [finished], workout: next.workout, section: row,
                                                defaultPlaceId: nil, hasDraft: false)
        }
        #expect(suggestion(section)?.durationSeconds == 90)
        section.exercise.trackingMode = .reps
        #expect(suggestion(section) == nil)
    }

    @Test func savedTemplateOverridesNewDefault() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        var plan = SampleData.pushTemplate
        let plank = "builtin:plank"
        #expect(TrackingMode.defaultMode(for: plank) == .time)
        #expect(TrackingMode.defaultMode(for: "builtin:wall-sit") == .time)
        plan.exercises[0].exerciseId = plank
        #expect(plan.exercises[0].mode == .reps)
        plan.exercises[0].trackingMode = .time
        plan.exercises[0].replaceTargets([SetTarget(durationSeconds: 30)])
        try store.saveTemplateAggregate(plan, accountId: owner, trackingChanges: [plank: .reps])
        let workout = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: plan.template.id)
        let row = workout.exercises[0]
        #expect(row.exercise.mode == .time)
        #expect(row.sets[0].measurementText == "30s" && row.sets[0].reps == nil)
        #expect(SetDraft(pending: row.sets[0]).reps == "30")
        let next = try store.addExercise(workoutId: workout.workout.id, ownerId: owner,
                                         exerciseId: plank, accountId: owner)
        #expect(next.exercises[1].exercise.mode == .reps)
        _ = try store.logSet(workoutId: workout.workout.id, ownerId: owner, workoutExerciseId: row.exercise.id,
                             weight: .zero(.lb), durationSeconds: 45, accountId: owner)
        _ = try store.finishWorkout(workoutId: workout.workout.id, ownerId: owner, accountId: owner)
        #expect(try store.updateTemplateTargets(workoutId: workout.workout.id, ownerId: owner))
        let updated = try #require(try store.fetchTemplateAggregate(id: plan.template.id))
        #expect(updated.exercises[0].resolvedTargets[0].durationSeconds == 45)
    }
}
