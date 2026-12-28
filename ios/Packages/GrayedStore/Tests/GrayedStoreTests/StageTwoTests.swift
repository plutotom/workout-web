import Foundation
import GRDB
import GrayedCore
import Testing
@testable import GrayedStore

@Suite("Template and gym workflows")
struct StageTwoTests {
    let owner = SampleData.ownerId
    let other = SampleData.otherOwnerId

    @Test func duplicateLiftNotesAndPartialLoggingSurviveRestart() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        var template = SampleData.pushTemplate
        var second = template.exercises[0]
        second.id = "duplicate"
        second.position = 1
        template.exercises.append(second)
        let start: WorkoutAggregate
        do {
            let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: path.path))
            try store.saveTemplateAggregate(template, accountId: owner)
            start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: template.template.id)
            #expect(start.exercises.map { $0.sets.count } == [3, 3])
            #expect(start.exercises[0].sets.allSatisfy { !$0.isCompleted && $0.weight == second.presetWeight })
            #expect(throws: WorkoutCommandError.noLoggedSets) {
                try store.finishWorkout(workoutId: start.workout.id, ownerId: owner, accountId: owner)
            }
            // Remove one occurrence and reorder the template independently.
            _ = try store.removeExercise(workoutId: start.workout.id, ownerId: owner,
                                         workoutExerciseId: start.exercises[0].exercise.id, accountId: owner)
            template.exercises[0].position = 1
            template.exercises[1].position = 0
            try store.saveTemplateAggregate(template, accountId: owner)
            var settings = SampleData.settings
            settings.weeklyGoal = 6
            try store.saveSettings(settings, accountId: owner)
        }
        let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: path.path))
        #expect(try store.fetchSettings(ownerId: owner)?.weeklyGoal == 6)
        #expect(try store.fetchSettings(ownerId: other) == nil)
        let row = start.exercises[1]
        let id = start.workout.id
        try store.updateStickyNote(workoutId: id, workoutExerciseId: row.exercise.id, note: "New note", ownerId: owner)
        let saved = try #require(try store.fetchTemplateAggregate(id: template.template.id))
        #expect(saved.exercises.map(\.stickyNote) == ["New note", second.stickyNote])
        let op = try #require(try store.fetchPendingOutbox(accountId: owner).last { $0.aggregateType == .template })
        #expect(try JSONDecoder().decode(TemplateAggregate.self, from: Data(op.payload.utf8)) == saved)
        let load = Weight(hundredths: 1234, unit: .kg)
        let logged = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: row.exercise.id,
                                      weight: load, reps: 4, accountId: owner)
        #expect(logged.exercises[0].sets.map(\.id) == row.sets.map(\.id))
        let finished = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner)
        #expect(finished.exercises[0].sets.map(\.weight) == [load])
        #expect(finished.exercises[0].sets[0].id == row.sets[0].id)
    }

    @Test func gymSwitchRetainsSetsAndScopesMemory() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        try SampleData.populateRepresentativeV1Data(in: store)
        let start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner,
                                                  templateId: SampleData.pushTemplate.template.id)
        #expect(start.workout.placeId == SampleData.homeGym.id)
        let id = start.workout.id
        let row = start.exercises[0].exercise
        let rack = SampleData.cornerRack.id
        _ = try store.selectMachine(workoutId: id, workoutExerciseId: row.id, machineId: rack, ownerId: owner)
        let logged = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: row.id,
                                      weight: Weight(hundredths: 5025, unit: .kg), reps: 8, accountId: owner)
        func memory(_ workout: WorkoutAggregate, hasDraft: Bool = false) throws -> RememberedSet? {
            RememberedWeightSelector.suggestion(
                in: try store.completedWorkouts(ownerId: owner), workout: workout.workout,
                section: workout.exercises[0], defaultPlaceId: nil, hasDraft: hasDraft)
        }
        #expect(try memory(logged)?.weight == SampleData.completedWorkout.exercises[0].sets[1].weight)
        #expect(try memory(logged, hasDraft: true) == nil)
        var gym = SampleData.homeGym
        gym.id = "second"
        try store.savePlace(gym, accountId: owner)
        #expect(try store.fetchPlaces(ownerId: owner).filter(\.isDefault).map(\.id) == [gym.id])
        let changed = try store.switchPlace(workoutId: id, placeId: gym.id, ownerId: owner)
        #expect(changed.exercises[0].sets == logged.exercises[0].sets)
        #expect(changed.exercises[0].exercise.machineId == nil)
        #expect(try memory(changed)?.weight == SampleData.completedWorkout.exercises[0].sets[1].weight)
        #expect(throws: WorkoutCommandError.notFound) {
            try store.selectMachine(workoutId: id, workoutExerciseId: row.id, machineId: rack, ownerId: owner)
        }
        #expect(try store.fetchActiveWorkout(ownerId: owner) == changed)
        let op = try #require(try store.fetchPendingOutbox(accountId: owner).last { $0.aggregateType == .workout })
        #expect(try JSONDecoder().decode(WorkoutAggregate.self, from: Data(op.payload.utf8)) == changed)
    }

    @Test func foreignTemplateCannotReplaceActiveAndDefaultChangeRollsBack() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        try SampleData.populateRepresentativeV1Data(in: store)
        let quick = try store.activeOrNewWorkout(ownerId: other, accountId: other)
        #expect(quick.workout.placeId == nil && quick.workout.templateId == nil)
        let before = try store.fetchAllOutbox()
        #expect(throws: WorkoutCommandError.wrongOwner) {
            try store.replaceActiveWorkout(ownerId: other, accountId: other, templateId: SampleData.pushTemplate.template.id)
        }
        #expect(throws: WorkoutCommandError.notFound) {
            try store.switchPlace(workoutId: quick.workout.id, placeId: SampleData.homeGym.id, ownerId: other)
        }
        #expect(throws: WorkoutCommandError.wrongOwner) {
            try store.saveSettings(SampleData.settings, accountId: other)
        }
        var gym = SampleData.homeGym
        gym.id = "replacement"
        #expect(throws: DatabaseError.self) {
            try store.savePlace(gym, accountId: owner, opId: "op-place-1")
        }
        #expect(try store.fetchActiveWorkout(ownerId: other) == quick)
        #expect(try store.fetchPlaces(ownerId: owner) == [SampleData.homeGym])
        #expect(try store.fetchAllOutbox() == before)
    }

    @Test func dashboardUsesDistinctStartsAndCalendarCompletions() {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_700_004_600)
        let templates = ["a", "b", "c", "d", "unused"].map { id in
            var template = SampleData.pushTemplate
            template.template.id = id
            return template
        }
        var history = ["a", "d", "c", "b", "d", "unused", "a"].enumerated().map { index, id in
            var workout = SampleData.completedWorkout
            workout.workout.startedAt += Int64(index)
            workout.workout.templateId = id
            return workout
        }
        for index in history.indices {
            history[index].workout.endedAt = history[index].workout.startedAt + 1_800_000
        }
        history[0].workout.endedAt = 0
        history[4].workout.status = .active
        history[5].workout.deletedAt = 1
        history[6].workout.ownerId = other
        let dashboard = WorkoutDashboard(ownerId: owner, templates: templates, workouts: history,
                                         now: now, calendar: calendar)
        #expect(dashboard.recent.map(\.template.id) == ["d", "b", "c"])
        #expect(dashboard.weeklyCount == 3)
        #expect(dashboard.weeklyDuration == 5_400)
        let sets = SampleData.completedWorkout.exercises.flatMap(\.sets).filter(\.isCompleted)
        #expect(dashboard.weeklySets == sets.count * 3)
        #expect(dashboard.days.count == 7)
        #expect(dashboard.days.map(\.count) == [0, 3, 0, 0, 0, 0, 0])
    }
}

extension StageTwoTests {
    @Test func resumeAfterRestartRestoresPendingSlotsAtomically() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let logged: WorkoutAggregate
        let finished: WorkoutAggregate
        do {
            let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: file.path))
            let template = SampleData.pushTemplate
            try store.saveTemplateAggregate(template, accountId: owner)
            let start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner,
                templateId: template.template.id, now: 1000)
            let id = start.workout.id
            let row = start.exercises[0].exercise.id
            _ = try store.addExercise(workoutId: id, ownerId: owner, exerciseId: "builtin:squat",
                                      accountId: owner, now: 1100)
            logged = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: row,
                weight: Weight(hundredths: 9000, unit: .kg), reps: 8, accountId: owner, now: 1200)
            finished = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner, now: 1300)
        }
        let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: file.path))
        let id = finished.workout.id
        let before = try store.fetchAllOutbox()
        try store.database.writer.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_resume BEFORE INSERT ON outbox
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        #expect(throws: DatabaseError.self) {
            try store.resumeWorkout(workoutId: id, ownerId: owner, accountId: owner, now: 1500)
        }
        #expect(try store.fetchAllOutbox() == before)
        #expect(try store.completedWorkouts(ownerId: owner) == [finished])
        try store.database.writer.write { db in try db.execute(sql: "DROP TRIGGER fail_resume") }
        let active = try store.resumeWorkout(workoutId: id, ownerId: owner, accountId: owner, now: 3_601_299)
        #expect(active.exercises == logged.exercises)
        #expect(try store.fetchActiveWorkout(ownerId: owner) == active)
        let op = try #require(try store.fetchPendingOutbox(accountId: owner).last { $0.aggregateId == id })
        #expect(try JSONDecoder().decode(WorkoutAggregate.self, from: Data(op.payload.utf8)) == active)
    }

    @Test func resumeGuardsAreEnforcedInsideTheWrite() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        let row = SampleData.completedWorkout
        let end = try #require(row.workout.endedAt)
        try store.saveWorkoutAggregate(row, accountId: owner)
        let id = row.workout.id
        for time in [end - 1, end + 3_600_000] {
            #expect(throws: WorkoutCommandError.resumeUnavailable) {
                try store.resumeWorkout(workoutId: id, ownerId: owner, accountId: owner, now: time)
            }
        }
        #expect(throws: WorkoutCommandError.wrongOwner) {
            try store.resumeWorkout(workoutId: id, ownerId: other, accountId: other, now: end)
        }
        let current = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, now: end)
        #expect(throws: WorkoutCommandError.alreadyActive) {
            try store.resumeWorkout(workoutId: id, ownerId: owner, accountId: owner, now: end)
        }
        #expect(try store.fetchActiveWorkout(ownerId: owner) == current)
        #expect(try store.completedWorkouts(ownerId: owner) == [row])
        #expect(try store.fetchAllOutbox().count == 2)
    }
}

extension HealthLedgerTests {
    @Test func resumingPreservesWatchLinkAndHistoryEdits() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        let owner = lift.workout.ownerId
        let id = lift.workout.id
        let end = try #require(lift.workout.endedAt)
        let watch = try #require(sample())
        var ledger = initial
        ledger.reconcile([watch], workouts: [lift])
        try store.saveWorkoutAggregate(lift, accountId: owner)
        var edit = lift
        edit.exercises[0].sets[0].reps = 12
        let edited = try store.saveFinishedWorkout(edit, ownerId: owner, accountId: owner, now: end + 1)
        let active = try store.resumeWorkout(workoutId: id, ownerId: owner, accountId: owner, now: end + 2)
        #expect(active.exercises == edited.exercises)
        ledger.reconcile([], workouts: [active])
        #expect(ledger.linked(to: id)?.id == watch.id)
        let done = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner, now: end + 300_000)
        ledger.reconcile([watch], workouts: [done])
        #expect(ledger.linked(to: id)?.id == watch.id)
        #expect(ledger.entries.count == 1)
        #expect(ledger.entries.values.allSatisfy { !$0.visible })
    }
}
