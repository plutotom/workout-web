import Foundation
import GrayedCore
import Testing
@testable import GrayedStore

@Suite("Workout log lifecycle")
struct WorkoutLogTests {
    @Test("a second start returns the workout already in progress")
    func competingStartsReturnTheActiveWorkout() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        let first = try store.activeOrNewWorkout(
            ownerId: SampleData.ownerId,
            accountId: SampleData.ownerId,
            now: 1_000
        )
        let second = try store.activeOrNewWorkout(
            ownerId: SampleData.ownerId,
            accountId: SampleData.ownerId,
            now: 2_000
        )
        #expect(first.workout.id == second.workout.id)
        #expect(try store.fetchWorkouts(ownerId: SampleData.ownerId).count == 1)
    }

    @Test("a logged set is still there after the database is closed and reopened")
    func loggedSetSurvivesReopen() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("grayed-log-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("grayed.sqlite").path

        let workoutId: String
        do {
            let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: path))
            var workout = try store.activeOrNewWorkout(
                ownerId: SampleData.ownerId,
                accountId: SampleData.ownerId,
                now: 5_000
            )
            workout = try store.addExercise(
                workoutId: workout.workout.id,
                ownerId: SampleData.ownerId,
                exerciseId: "builtin:bench",
                accountId: SampleData.ownerId,
                now: 5_100
            )
            workout = try store.logSet(
                workoutId: workout.workout.id,
                ownerId: SampleData.ownerId,
                workoutExerciseId: workout.exercises[0].exercise.id,
                weight: Weight(hundredths: 22_500, unit: .lb),
                reps: 5,
                accountId: SampleData.ownerId,
                now: 5_200
            )
            workoutId = workout.workout.id
        }

        let reopened = GrayedStore(database: try DatabaseManager.openQueue(atPath: path))
        let loaded = try #require(try reopened.fetchOwnedWorkout(id: workoutId, ownerId: SampleData.ownerId))
        let set = try #require(loaded.exercises.first?.sets.first)
        #expect(set.weight.hundredths == 22_500)
        #expect(set.weight.unit == .lb)
        #expect(set.reps == 5)
        #expect(loaded.exercises[0].exercise.exerciseId == "builtin:bench")
    }

    @Test("finishing requires a set and then shows up in history")
    func finishMovesTheWorkoutIntoHistory() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        var workout = try store.activeOrNewWorkout(
            ownerId: SampleData.ownerId,
            accountId: SampleData.ownerId,
            now: 10_000
        )
        #expect(throws: WorkoutCommandError.noLoggedSets) {
            try store.finishWorkout(
                workoutId: workout.workout.id,
                ownerId: SampleData.ownerId,
                accountId: SampleData.ownerId,
                now: 10_100
            )
        }
        #expect(try store.fetchActiveWorkout(ownerId: SampleData.ownerId)?.workout.id == workout.workout.id)

        workout = try store.addExercise(
            workoutId: workout.workout.id,
            ownerId: SampleData.ownerId,
            exerciseId: "builtin:bench",
            accountId: SampleData.ownerId,
            now: 10_200
        )
        workout = try store.logSet(
            workoutId: workout.workout.id,
            ownerId: SampleData.ownerId,
            workoutExerciseId: workout.exercises[0].exercise.id,
            weight: Weight(hundredths: 13_250, unit: .kg),
            reps: 8,
            accountId: SampleData.ownerId,
            now: 10_300
        )
        let finished = try store.finishWorkout(
            workoutId: workout.workout.id,
            ownerId: SampleData.ownerId,
            accountId: SampleData.ownerId,
            now: 10_400
        )
        #expect(finished.workout.status == .completed)
        #expect(finished.workout.endedAt == 10_400)
        #expect(try store.fetchActiveWorkout(ownerId: SampleData.ownerId) == nil)
        #expect(try store.completedWorkouts(ownerId: SampleData.ownerId).map(\.workout.id) == [finished.workout.id])
    }

    @Test("editing and deleting a finished workout keep identity and enqueue the exact payload")
    func editAndDeletePreserveIdentity() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        var workout = try store.activeOrNewWorkout(
            ownerId: SampleData.ownerId,
            accountId: SampleData.ownerId,
            now: 20_000
        )
        workout = try store.addExercise(
            workoutId: workout.workout.id,
            ownerId: SampleData.ownerId,
            exerciseId: "builtin:bench",
            accountId: SampleData.ownerId,
            now: 20_100
        )
        workout = try store.logSet(
            workoutId: workout.workout.id,
            ownerId: SampleData.ownerId,
            workoutExerciseId: workout.exercises[0].exercise.id,
            weight: Weight(hundredths: 22_500, unit: .lb),
            reps: 5,
            accountId: SampleData.ownerId,
            now: 20_200
        )
        let finished = try store.finishWorkout(
            workoutId: workout.workout.id,
            ownerId: SampleData.ownerId,
            accountId: SampleData.ownerId,
            now: 20_300
        )

        var edited = finished
        edited.workout.startedAt = 1
        edited.workout.endedAt = 2
        edited.workout.status = .active
        edited.exercises[0].sets[0].weight = Weight(hundredths: 22_750, unit: .lb)
        edited.exercises[0].sets[0].reps = 3
        let saved = try store.saveFinishedWorkout(
            edited,
            ownerId: SampleData.ownerId,
            accountId: SampleData.ownerId,
            now: 20_400
        )
        #expect(saved.workout.id == finished.workout.id)
        #expect(saved.workout.status == .completed)
        #expect(saved.workout.startedAt == 20_000)
        #expect(saved.workout.endedAt == 20_300)
        #expect(saved.exercises[0].sets[0].weight == Weight(hundredths: 22_750, unit: .lb))
        #expect(saved.exercises[0].sets[0].reps == 3)

        let editEntry = try #require(try store.fetchAllOutbox().last)
        let editPayload = try JSONDecoder().decode(WorkoutAggregate.self, from: Data(editEntry.payload.utf8))
        #expect(editEntry.accountId == SampleData.ownerId)
        #expect(editEntry.aggregateId == finished.workout.id)
        #expect(editPayload.workout.status == .completed)
        #expect(editPayload.workout.startedAt == 20_000)
        #expect(editPayload.workout.endedAt == 20_300)
        #expect(editPayload.exercises[0].sets[0].weight.hundredths == 22_750)
        #expect(editPayload.exercises[0].sets[0].weight.unit == .lb)
        #expect(editPayload.exercises[0].sets[0].reps == 3)

        try store.deleteWorkout(
            workoutId: finished.workout.id,
            ownerId: SampleData.ownerId,
            accountId: SampleData.ownerId,
            now: 20_500
        )
        #expect(try store.fetchOwnedWorkout(id: finished.workout.id, ownerId: SampleData.ownerId) == nil)
        #expect(try store.completedWorkouts(ownerId: SampleData.ownerId).isEmpty)
        #expect(try store.fetchWorkoutAggregate(id: finished.workout.id)?.workout.deletedAt == 20_500)
        let deletePayload = try JSONDecoder().decode(
            WorkoutAggregate.self,
            from: Data((try #require(try store.fetchAllOutbox().last)).payload.utf8)
        )
        #expect(deletePayload.workout.deletedAt == 20_500)
        #expect(deletePayload.exercises[0].sets[0].weight.unit == .lb)
    }
}

extension WorkoutLogTests {
    @Test func reorderAndReplaceSurviveOfflineRestart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("log.sqlite").path
        let owner = SampleData.ownerId
        let expected: WorkoutAggregate
        do {
            let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: path))
            let id = try store.activeOrNewWorkout(ownerId: owner, accountId: owner).workout.id
            _ = try store.addExercise(workoutId: id, ownerId: owner, exerciseId: "builtin:bench", accountId: owner)
            let added = try store.addExercise(workoutId: id, ownerId: owner, exerciseId: "custom:row",
                                              initialSetUnit: .kg, accountId: owner)
            let row = added.exercises[1].exercise.id
            let logged = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: row,
                setId: added.exercises[1].sets[0].id, weight: Weight(hundredths: 1250, unit: .kg),
                reps: 8, accountId: owner)
            _ = try store.addPendingSet(workoutId: id, ownerId: owner, workoutExerciseId: row, unit: .kg, accountId: owner)
            let moved = try store.moveExercise(row, in: id, to: 0, ownerId: owner, accountId: owner)
            #expect(moved.exercises.first?.exercise.id == row)
            expected = try store.replaceExercise(row, in: id, with: "builtin:lat-pulldown", unit: .lb,
                                                 ownerId: owner, accountId: owner)
            #expect(expected.exercises.map(\.exercise.exerciseId) == ["builtin:lat-pulldown", "custom:row", "builtin:bench"])
            #expect(expected.exercises.map(\.exercise.position) == [0, 1, 2])
            #expect(expected.exercises[1].sets == logged.exercises[1].sets)
            #expect(expected.exercises[0].sets.first?.isCompleted == false)
            #expect(expected.workout.updatedAt > moved.workout.updatedAt)
        }
        let reopened = GrayedStore(database: try DatabaseManager.openQueue(atPath: path))
        #expect(try reopened.fetchActiveWorkout(ownerId: owner) == expected)
        let op = try #require(try reopened.fetchAllOutbox().max { a, b in
            try JSONDecoder().decode(WorkoutAggregate.self, from: Data(a.payload.utf8)).workout.updatedAt <
                JSONDecoder().decode(WorkoutAggregate.self, from: Data(b.payload.utf8)).workout.updatedAt
        })
        #expect(try JSONDecoder().decode(WorkoutAggregate.self, from: Data(op.payload.utf8)) == expected)
    }
}

extension WorkoutLogTests {
    @Test func templateGymSurvivesReopenAndRespectsActiveChoices() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("log.sqlite").path
        let owner = SampleData.ownerId
        let home = SampleData.homeGym
        var away = home
        away.id = "away"
        away.isDefault = false
        let push = SampleData.pushTemplate
        let tid = push.template.id
        var other = push
        other.template.id = "other"
        other.exercises[0].id = "other-row"
        other.exercises[0].templateId = other.template.id

        do {
            let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: path))
            try store.savePlace(home, accountId: owner)
            try store.savePlace(away, accountId: owner)
            try store.saveTemplateAggregate(push, accountId: owner)
            try store.saveTemplateAggregate(other, accountId: owner)
            for (template, gym) in [(tid, away.id), (other.template.id, home.id)] {
                let start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: template)
                #expect(start.workout.placeId == home.id)
                let id = start.workout.id
                _ = try store.switchPlace(workoutId: id, placeId: gym, ownerId: owner)
                _ = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: start.exercises[0].exercise.id,
                                     weight: .zero(.lb), reps: 5, accountId: owner)
                _ = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner)
            }
        }

        let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: path))
        let start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: tid)
        #expect(start.workout.placeId == away.id)
        _ = try store.switchPlace(workoutId: start.workout.id, placeId: home.id, ownerId: owner)
        let existing = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: tid)
        #expect(existing.workout.placeId == home.id)
        let replacement = try store.replaceActiveWorkout(ownerId: owner, accountId: owner, templateId: tid)
        #expect(replacement.workout.placeId == away.id)
        away.archivedAt = GrayedStore.nowMilliseconds()
        try store.savePlace(away, accountId: owner)
        let fallback = try store.replaceActiveWorkout(ownerId: owner, accountId: owner, templateId: tid)
        #expect(fallback.workout.placeId == home.id)
    }
}
