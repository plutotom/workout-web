import Foundation
import GrayedCore
import Testing
import GrayedStore

struct WorkoutFoldsTests {
    @Test func scopesAndExpansionSurviveReopening() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func reopen(_ owner: String, _ workout: String) throws -> WorkoutFolds {
            WorkoutFolds(ownerId: owner, workoutId: workout, defaults: try #require(UserDefaults(suiteName: suite)))
        }

        var folds = try reopen("a.b", "c")
        #expect(folds.folded.isEmpty)
        folds.toggle("first")
        folds.toggle("second")
        #expect(try reopen("a.b", "c").folded == ["first", "second"])
        #expect(try reopen("a", "b.c").folded.isEmpty)
        #expect(try reopen("other", "c").folded.isEmpty)
        #expect(try reopen("a.b", "other").folded.isEmpty)
        folds.toggle("first")
        #expect(try reopen("a.b", "c").folded == ["second"])
        folds.toggle("second")
        #expect(try reopen("a.b", "c").folded.isEmpty)
    }

    @Test func duplicateLiftsReorderAndResumeWithoutSyncingFolds() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let owner = "local"
        let store = GrayedStore(database: try .inMemory())
        let id = try store.activeOrNewWorkout(ownerId: owner, accountId: owner).workout.id
        let first = try store.addExercise(workoutId: id, ownerId: owner, exerciseId: "bench",
                                          accountId: owner).exercises[0].exercise.id
        let before = try store.fetchPendingOutbox(accountId: owner)
        var folds = WorkoutFolds(ownerId: owner, workoutId: id, defaults: defaults)
        folds.toggle(first)
        #expect(try store.fetchPendingOutbox(accountId: owner) == before)
        _ = try store.addExercise(workoutId: id, ownerId: owner, exerciseId: "bench", accountId: owner)
        _ = try store.moveExercise(first, in: id, to: 1, ownerId: owner, accountId: owner)
        _ = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: first,
                             weight: .zero(.lb), reps: 5, accountId: owner)
        _ = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner)
        let resumed = try store.resumeWorkout(workoutId: id, ownerId: owner, accountId: owner)
        let restored = WorkoutFolds(ownerId: owner, workoutId: resumed.workout.id, defaults: defaults)
        #expect(resumed.exercises.map { restored.folded.contains($0.exercise.id) } == [false, true])
    }
}
