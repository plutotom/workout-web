import Testing
@testable import GrayedCore

@Suite("Exercise library and progress")
struct ExerciseProgressTests {
    private func session(_ id: String, at time: Int64, exercise: String = "builtin:bench",
                         weight: Double = 100, unit: WeightUnit = .lb, reps: Int = 6) -> WorkoutAggregate {
        let workout = Workout(id: id, ownerId: "me", status: .completed, startedAt: 0,
                              endedAt: time, createdAt: 0, updatedAt: time)
        let row = WorkoutExercise(id: "row-\(id)", ownerId: "me", workoutId: id, position: 0,
                                  exerciseId: exercise, createdAt: 0, updatedAt: time)
        let set = WorkoutSet(id: "set-\(id)", ownerId: "me", workoutExerciseId: row.id, position: 0,
                             weight: Weight(value: weight, unit: unit), reps: reps,
                             completedAt: time, createdAt: 0, updatedAt: time)
        return WorkoutAggregate(workout: workout, exercises: [.init(exercise: row, sets: [set])])
    }

    @Test func completedSetsOnly() {
        let good = session("good", at: 1)
        var invalid = Array(repeating: good, count: 12)
        invalid[0].workout.ownerId = "other"
        invalid[1].workout.status = .active
        invalid[2].workout.deletedAt = 2
        invalid[3].exercises[0].exercise.deletedAt = 2
        invalid[4].exercises[0].sets[0].deletedAt = 2
        invalid[5].exercises[0].sets[0].completedAt = nil
        invalid[6].exercises[0].sets[0].ownerId = "other"
        invalid[7].exercises[0].exercise.ownerId = "other"
        invalid[8].exercises[0].sets[0].reps = 0
        invalid[9].workout.details = WorkoutDetails(title: nil, notes: nil, countsTowardGoals: nil,
                                                    distanceMeters: nil, energyKcal: nil)
        invalid[9].workout.details?.sessionKind = "health_summary"
        invalid[10].exercises[0].sets[0].weight = Weight(hundredths: .max, unit: .kg)
        invalid[11].exercises[0].sets[0].reps = .max
        let library = ExerciseLibrary(ownerId: "me", custom: [], workouts: invalid + [good])
        #expect(library.sessions["builtin:bench"]?.map(\.id) == ["good"])
    }

    @Test func mergedRowsAndMixedUnits() throws {
        var old = session("old", at: 1)
        old.workout.updatedAt = 99
        var extra = session("extra", at: 1, weight: 50, unit: .kg, reps: 2).exercises[0]
        extra.exercise.workoutId = "old"
        old.exercises.append(extra)
        let latest = session("new", at: 2, weight: 105, reps: 1)
        let library = ExerciseLibrary(ownerId: "me", custom: [], workouts: [latest, old])
        let sessions = try #require(library.sessions["builtin:bench"])
        #expect(sessions.map(\.id) == ["old", "new"])
        #expect(sessions[0].sets[1].weight.unit == .kg)
        let weights = ProgressMetric.heaviest.series(sessions, unit: .lb)
        #expect(weights.map(\.value) == [110.23, 105])
        #expect(ProgressMetric.heaviest.record(in: weights)?.id == "old")
        #expect(ProgressMetric.estimatedMax.series(sessions, unit: .lb).map(\.value) == [120, 105])
        #expect(ProgressMetric.volume.series(sessions, unit: .lb).map(\.value) == [820.46, 105])
    }

    @Test func assistanceAndBodyweight() throws {
        let library = ExerciseLibrary(ownerId: "me", custom: [], workouts: [
            session("a", at: 1, weight: 25), session("b", at: 2, weight: 0, reps: 9)
        ])
        let sessions = try #require(library.sessions["builtin:bench"])
        let metric = ProgressMetric.leastAssistance
        #expect(metric.record(in: metric.series(sessions, unit: .lb))?.id == "b")
        #expect(ProgressMetric.mostReps.series(sessions, unit: .lb).map(\.value) == [6, 9])
        #expect(ProgressMetric.available(for: .bodyweight) == [.mostReps, .addedWeight])
        #expect(ProgressMetric.available(for: .assisted) == [.leastAssistance, .mostReps])
    }

    @Test func archivedHistoryAndVariantIsolation() {
        func custom(_ id: String, owner: String = "me") -> Exercise {
            Exercise(id: id, ownerId: owner, source: .custom, name: "Bench Press (\(id))",
                     muscleGroups: ["chest"], archivedAt: 1, createdAt: 0, updatedAt: 1)
        }
        let library = ExerciseLibrary(ownerId: "me", custom: [custom("cable"), custom("unused"),
                                      custom("foreign", owner: "other")],
                                      workouts: [session("a", at: 1, exercise: "cable")])
        #expect(library.archivedIDs == ["cable"])
        #expect(library.catalog.exercise(id: "foreign") == nil)
        #expect(library.catalog.exercise(id: "unused") == nil)
        #expect(library.sessions["builtin:bench"] == nil)
        #expect(library.movements(query: "bench press", loggedOnly: true).first?.variations.map(\.id) == ["cable"])
        #expect(library.movements(query: "bench press", loggedOnly: false).first?.variations
            .contains { $0.id == "builtin:bench" } == true)
    }
}
