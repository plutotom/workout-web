import Foundation
import GRDB
import GrayedCore
import Testing
@testable import GrayedStore

@Suite("Machine variants and completed template targets")
struct VariantAndTargetTests {
    let owner = SampleData.ownerId
    let first = SetTarget(reps: 10, weight: Weight(hundredths: 6000, unit: .lb))
    let second = SetTarget(reps: 8, weight: Weight(hundredths: 2925, unit: .kg))
    let load = Weight(hundredths: 6500, unit: .lb)

    @Test func addingLoggingAndCorrectingSpecificRowsPreservesOtherTargets() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        var source = SampleData.pushTemplate
        source.exercises[0].replaceTargets([first, second])
        try store.saveTemplateAggregate(source, accountId: owner)
        let start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: source.template.id)
        let id = start.workout.id
        let row = start.exercises[0]
        func append() throws -> WorkoutExerciseAggregate {
            try store.addPendingSet(workoutId: id, ownerId: owner, workoutExerciseId: row.exercise.id,
                                    unit: .lb, accountId: owner).exercises[0]
        }
        func log(_ setId: String, _ reps: Int) throws -> WorkoutExerciseAggregate {
            try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: row.exercise.id,
                             setId: setId, weight: load, reps: reps, accountId: owner).exercises[0]
        }
        let extra = try append()
        #expect(extra.sets.count == 3)
        #expect(extra.sets[2].templateSlot == nil)
        #expect(!extra.sets[2].isCompleted)
        let logged = try log(row.sets[1].id, 7)
        #expect(logged.sets[0] == row.sets[0])
        #expect(logged.sets[2] == extra.sets[2])
        let corrected = try log(row.sets[1].id, 9)
        #expect(corrected.sets[1].completedAt == logged.sets[1].completedAt)
        #expect(corrected.sets[1].templateSlot == row.sets[1].templateSlot)
        #expect(throws: WorkoutCommandError.notFound) { try log("missing", 4) }
        let copy = try append()
        #expect(copy.sets[3].weight == load && copy.sets[3].reps == 9)
        #expect(!copy.sets[3].isCompleted)
        #expect(try store.fetchActiveWorkout(ownerId: owner)?.exercises[0] == copy)
        let done = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner)
        #expect(done.exercises[0].sets.map(\.position) == [0])
        #expect(done.exercises[0].sets[0].templateSlot?.position == 1)
        #expect(try store.updateTemplateTargets(workoutId: id, ownerId: owner))
        let updated = try store.fetchTemplateAggregate(id: source.template.id)
        #expect(updated?.exercises[0].resolvedTargets == [first, SetTarget(reps: 9, weight: load)])
    }

    @Test func librarySelectionKeepsTemplateIdentityAndEditableTargets() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        var source = SampleData.pushTemplate
        source.template.name = "test 1"
        source.exercises[0].stickyNote = "Seat 4"
        source.exercises[0].replaceTargets([first, second])
        try store.saveTemplateAggregate(source, accountId: owner)

        let library = try store.fetchTemplates(ownerId: owner)
        var selected = try #require(library.first { $0.template.name == "test 1" })
        #expect(selected == source)
        #expect(selected.exercises[0].resolvedTargets.map(SetDraft.init) == [SetDraft(first), SetDraft(second)])
        selected.exercises[0].replaceTargets([second, first])
        try store.saveTemplateAggregate(selected, accountId: owner)
        #expect(try store.fetchTemplates(ownerId: owner) == [selected])
        #expect(selected.template.id == source.template.id)
        #expect(selected.exercises[0].stickyNote == "Seat 4")
    }

    @Test func distinctStationsRetainTheirOwnHistoryAndRejectWrongLiftOrGym() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        try store.savePlace(SampleData.homeGym, accountId: owner)
        var gym = SampleData.homeGym
        gym.id = "wheaton"
        gym.isDefault = false
        try store.savePlace(gym, accountId: owner)

        func begin() throws -> WorkoutAggregate {
            let workout = try store.activeOrNewWorkout(ownerId: owner, accountId: owner)
            return try store.addExercise(workoutId: workout.workout.id, ownerId: owner,
                                         exerciseId: "builtin:face-pull", accountId: owner)
        }
        func record(_ name: String, weight: Weight) throws -> String {
            let start = try begin()
            let id = start.workout.id
            let row = start.exercises[0].exercise.id
            let selected = try store.addAndSelectMachine(workoutId: id, workoutExerciseId: row,
                placeId: SampleData.homeGym.id, name: name, ownerId: owner)
            let machineId = try #require(selected.exercises[0].exercise.machineId)
            _ = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: row,
                                 weight: weight, reps: 10, accountId: owner)
            _ = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner,
                                        now: name == "Cybex" ? 2000 : 1000)
            return machineId
        }
        let a = try record("Life Fitness", weight: load)
        let b = try record("Cybex", weight: .zero(.kg))
        #expect(a != b)
        let start = try begin()
        let id = start.workout.id
        let row = start.exercises[0].exercise.id
        let added = try store.addExercise(workoutId: id, ownerId: owner, exerciseId: "builtin:bench", accountId: owner)
        #expect(throws: WorkoutCommandError.notFound) {
            try store.selectMachine(workoutId: id, workoutExerciseId: added.exercises[1].exercise.id,
                                    machineId: a, ownerId: owner)
        }
        func select(_ machine: String?) throws -> WorkoutAggregate {
            try store.selectMachine(workoutId: id, workoutExerciseId: row, machineId: machine, ownerId: owner)
        }
        func suggestion(_ workout: WorkoutAggregate, draft: SetDraft = SetDraft()) throws -> Weight? {
            RememberedWeightSelector.suggestion(in: try store.completedWorkouts(ownerId: owner),
                workout: workout.workout, section: workout.exercises[0], defaultPlaceId: nil,
                hasDraft: !draft.isEmpty)?.weight
        }
        #expect(try suggestion(select(a)) == load)
        #expect(try suggestion(select(b)) == .zero(.kg))
        #expect(try suggestion(select(nil)) == .zero(.kg))
        let logged = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: row,
                                       weight: load, reps: 5, accountId: owner)
        var draft = SetDraft()
        draft.weight = "12."
        let changed = try select(a)
        #expect(try suggestion(changed, draft: draft) == nil)
        #expect(changed.exercises[0].sets == logged.exercises[0].sets)
        let moved = try store.switchPlace(workoutId: id, placeId: gym.id, ownerId: owner)
        #expect(try suggestion(moved) == .zero(.kg))
        #expect(moved.exercises[0].sets == logged.exercises[0].sets)
        #expect(moved.exercises[0].exercise.machineId == nil)
        #expect(throws: WorkoutCommandError.notFound) { try select(b) }
        #expect(throws: WorkoutCommandError.notFound) {
            try store.addAndSelectMachine(workoutId: id, workoutExerciseId: row,
                                          placeId: SampleData.homeGym.id, name: "Stale", ownerId: owner)
        }
        #expect(try store.fetchMachines(ownerId: owner).count == 2)
    }

    @Test func linkingLegacyStationAndWorkoutCommitTogether() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        try store.savePlace(SampleData.homeGym, accountId: owner)
        try store.saveMachine(SampleData.cornerRack, accountId: owner)
        try store.saveTemplateAggregate(SampleData.pushTemplate, accountId: owner)
        let start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: SampleData.pushTemplate.template.id)
        let before = try store.fetchAllOutbox()
        func link() throws -> WorkoutAggregate {
            try store.addAndSelectMachine(workoutId: start.workout.id, workoutExerciseId: start.exercises[0].exercise.id,
                placeId: SampleData.homeGym.id, name: SampleData.cornerRack.name,
                existingId: SampleData.cornerRack.id, ownerId: owner)
        }
        try store.database.writer.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_workout BEFORE INSERT ON outbox WHEN NEW.aggregateType = 'workout'
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        #expect(throws: DatabaseError.self) { try link() }
        #expect(try store.fetchMachine(id: SampleData.cornerRack.id) == SampleData.cornerRack)
        #expect(try store.fetchActiveWorkout(ownerId: owner) == start)
        #expect(try store.fetchAllOutbox() == before)
        try store.database.writer.write { db in try db.execute(sql: "DROP TRIGGER fail_workout") }
        let selected = try link()
        #expect(selected.exercises[0].exercise.machineId == SampleData.cornerRack.id)
        #expect(try store.fetchMachine(id: SampleData.cornerRack.id)?.exerciseId == SampleData.builtInBench.id)
        #expect(try store.fetchAllOutbox().count == before.count + 2)
    }

    @Test func partialUpdateAfterRestartProtectsEditsAndOriginalSlots() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        var source = SampleData.pushTemplate
        let templateId = source.template.id
        source.exercises[0].setTargets = [first, second, SetTarget(reps: 6)]
        var duplicate = source.exercises[0]
        duplicate.id = "duplicate"
        duplicate.position = 1
        source.exercises.append(duplicate)
        let start: WorkoutAggregate
        do {
            let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: path.path))
            try store.saveTemplateAggregate(source, accountId: owner)
            start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: templateId)
            let sets = start.exercises[0].sets
            #expect(sets.map(\.reps) == [10, 8, 6])
            #expect(sets.map(\.weight) == [first.weight!, second.weight!, .zero(.lb)])
            #expect(SetDraft(pending: sets[1]) == SetDraft(second))
            #expect(SetDraft(pending: sets[2]).weight.isEmpty)
            #expect(throws: WorkoutCommandError.notCompleted) {
                try store.updateTemplateTargets(workoutId: start.workout.id, ownerId: owner)
            }
        }

        let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: path.path))
        #expect(try store.fetchActiveWorkout(ownerId: owner) == start)
        let id = start.workout.id
        let row = start.exercises[0].exercise.id
        func log(_ exercise: String, reps: Int) throws {
            _ = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: exercise,
                                 weight: load, reps: reps, accountId: owner)
        }
        try log(row, reps: 11)
        try log(row, reps: 9)
        _ = try store.removeSet(workoutId: id, ownerId: owner, setId: start.exercises[0].sets[0].id, accountId: owner)
        try log(start.exercises[1].exercise.id, reps: 7)
        let added = try store.addExercise(workoutId: id, ownerId: owner, exerciseId: duplicate.exerciseId, accountId: owner)
        try log(added.exercises[2].exercise.id, reps: 18)
        let completed = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner)
        #expect(completed.exercises[0].sets[0].id == start.exercises[0].sets[1].id)
        // Finishing alone (including declining the offer) has no template side effect.
        #expect(try store.fetchTemplateAggregate(id: templateId) == source)
        #expect(try store.fetchAllOutbox().filter { $0.aggregateType == .template }.count == 1)

        source.template.name = "Renamed"
        source.exercises[0].stickyNote = "Keep me"
        source.exercises[0].position = 1
        source.exercises[1].position = 0
        source.exercises[1].setTargets = [SetTarget(reps: 12), second, SetTarget(reps: 6)]
        try store.saveTemplateAggregate(source, accountId: owner)
        #expect(try store.updateTemplateTargets(workoutId: id, ownerId: owner))
        let updated = try #require(try store.fetchTemplateAggregate(id: templateId))
        #expect(updated.template.name == "Renamed")
        #expect(updated.exercises[0] == source.exercises[1])
        #expect(updated.exercises[1].stickyNote == "Keep me")
        #expect(updated.exercises[1].resolvedTargets == [first, SetTarget(reps: 9, weight: load), SetTarget(reps: 6)])
        let queue = try store.fetchAllOutbox()
        let op = try #require(queue.last { $0.aggregateType == .template })
        #expect(try JSONDecoder().decode(TemplateAggregate.self, from: Data(op.payload.utf8)) == updated)
        #expect(try !store.updateTemplateTargets(workoutId: id, ownerId: owner))
        #expect(try store.fetchAllOutbox() == queue)
        let next = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: templateId)
        #expect(next.exercises[1].sets[1].weight == load)
        #expect(next.exercises[1].sets[1].reps == 9)
    }

    @Test func failedOrUnavailableTemplateUpdateLeavesSavedWorkoutAlone() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        var source = SampleData.pushTemplate
        source.exercises[0].setCount = 1
        try store.saveTemplateAggregate(source, accountId: owner)
        let start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: source.template.id)
        let id = start.workout.id
        for reps in [10, 12] {
            _ = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: start.exercises[0].exercise.id,
                                 weight: load, reps: reps, accountId: owner)
        }
        let saved = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner)
        let before = try store.fetchAllOutbox()
        try store.database.writer.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_template BEFORE INSERT ON outbox WHEN NEW.aggregateType = 'template'
                BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END
                """)
        }
        #expect(throws: DatabaseError.self) { try store.updateTemplateTargets(workoutId: id, ownerId: owner) }
        #expect(try store.fetchAllOutbox() == before)
        #expect(try store.fetchTemplateAggregate(id: source.template.id) == source)
        try store.database.writer.write { db in try db.execute(sql: "DROP TRIGGER fail_template") }
        // A later template expansion must not make a workout-only set eligible.
        source.exercises[0].setCount = 2
        try store.saveTemplateAggregate(source, accountId: owner)
        #expect(try store.updateTemplateTargets(workoutId: id, ownerId: owner))
        let updated = try #require(try store.fetchTemplateAggregate(id: source.template.id))
        #expect(updated.exercises[0].resolvedTargets == [SetTarget(reps: 10, weight: load), source.exercises[0].resolvedTargets[1]])
        source.template.deletedAt = 100
        try store.saveTemplateAggregate(source, accountId: owner)
        #expect(try !store.updateTemplateTargets(workoutId: id, ownerId: owner))
        #expect(try store.fetchTemplateAggregate(id: source.template.id) == source)
        #expect(try store.fetchWorkoutAggregate(id: id) == saved)
    }
}

extension VariantAndTargetTests {
    @Test func machineDefaultsFollowGymAndTemplateRowOnlyWhenExplicitlySaved() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        let home = SampleData.homeGym
        try store.savePlace(home, accountId: owner)
        var away = home
        away.id = "away"
        away.isDefault = false
        try store.savePlace(away, accountId: owner)
        var rack = SampleData.cornerRack
        rack.exerciseId = SampleData.builtInBench.id
        try store.saveMachine(rack, accountId: owner)
        var other = rack
        other.id = "second-rack"
        other.placeId = away.id
        try store.saveMachine(other, accountId: owner)
        var template = SampleData.pushTemplate
        var duplicate = template.exercises[0]
        duplicate.id = "duplicate"
        duplicate.position = 1
        template.exercises.append(duplicate)
        template.exercises[0].machineByPlace = [home.id: rack.id, away.id: other.id]
        try store.saveTemplateAggregate(template, accountId: owner)
        let tid = template.template.id
        let start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: tid)
        let id = start.workout.id
        let row = start.exercises[0].exercise.id
        #expect(start.exercises.map(\.exercise.machineId) == [rack.id, nil])
        let cleared = try store.selectMachine(workoutId: id, workoutExerciseId: row, machineId: nil, ownerId: owner)
        #expect(cleared.exercises[0].exercise.machineId == nil)
        #expect(try store.fetchTemplateAggregate(id: tid) == template)
        try store.saveMachinePreference(workoutId: id, workoutExerciseId: row, ownerId: owner)
        let saved = try #require(try store.fetchTemplateAggregate(id: tid))
        #expect(saved.exercises[0].machineByPlace == [away.id: other.id])
        let op = try #require(try store.fetchPendingOutbox(accountId: owner).last { $0.aggregateType == .template })
        #expect(try JSONDecoder().decode(TemplateAggregate.self, from: Data(op.payload.utf8)) == saved)
        let switched = try store.switchPlace(workoutId: id, placeId: away.id, ownerId: owner)
        #expect(switched.exercises.map(\.exercise.machineId) == [other.id, nil])
        #expect(switched.exercises[0].sets == start.exercises[0].sets)
        let back = try store.switchPlace(workoutId: id, placeId: home.id, ownerId: owner)
        #expect(back.exercises[0].exercise.machineId == nil)
        _ = try store.selectMachine(workoutId: id, workoutExerciseId: row, machineId: rack.id, ownerId: owner)
        try store.saveMachinePreference(workoutId: id, workoutExerciseId: row, ownerId: owner)
        let restarted = try store.replaceActiveWorkout(ownerId: owner, accountId: owner, templateId: tid)
        #expect(restarted.exercises.map(\.exercise.machineId) == [rack.id, nil])
        #expect(try store.fetchTemplateAggregate(id: tid)?.exercises[0].machineByPlace == template.exercises[0].machineByPlace)
    }

    @Test func unavailableTemplateMachinesAreIgnored() throws {
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        try store.savePlace(SampleData.homeGym, accountId: owner)
        var template = SampleData.pushTemplate
        var wrongLift = SampleData.cornerRack
        wrongLift.exerciseId = "builtin:face-pull"
        try store.saveMachine(wrongLift, accountId: owner)
        var archived = SampleData.cornerRack
        archived.id = "archived"
        archived.exerciseId = SampleData.builtInBench.id
        archived.archivedAt = 1
        try store.saveMachine(archived, accountId: owner)
        for id in ["missing", wrongLift.id, archived.id] {
            template.exercises[0].machineByPlace = [SampleData.homeGym.id: id]
            try store.saveTemplateAggregate(template, accountId: owner)
            let start = try store.replaceActiveWorkout(ownerId: owner, accountId: owner, templateId: template.template.id)
            #expect(start.exercises[0].exercise.machineId == nil)
        }
    }
}
