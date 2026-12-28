import Foundation
import GRDB
import GrayedCore
import Testing
@testable import GrayedStore

struct SetPlatesTests {
    @Test func selectionSurvivesOfflineLifecycle() async throws {
        let owner = SampleData.ownerId
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let setup = StoredPlateComposition(counts: [3500: 1, 1000: 1], barHundredths: 4500,
                                           countBar: true, unit: .lb, loading: .machine)
        let load = Weight(hundredths: 13500, unit: .lb)
        let applied: WorkoutAggregate
        do {
            let store = GrayedStore(database: try .openQueue(atPath: path.path))
            try store.saveTemplateAggregate(SampleData.pushTemplate, accountId: owner)
            let start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner,
                                                     templateId: SampleData.pushTemplate.template.id)
            func apply() throws -> WorkoutAggregate {
                try store.applyPlates(workoutId: start.workout.id, ownerId: owner, setId: start.exercises[0].sets[0].id,
                                      weight: load, plates: setup, accountId: owner)
            }
            try await store.database.writer.write { db in
                try db.execute(sql: "CREATE TRIGGER fail_plate BEFORE INSERT ON outbox BEGIN SELECT RAISE(ABORT, 'fail'); END")
            }
            #expect(throws: DatabaseError.self) { try apply() }
            #expect(try store.fetchActiveWorkout(ownerId: owner) == start)
            try await store.database.writer.write { db in try db.execute(sql: "DROP TRIGGER fail_plate") }
            applied = try apply()
            let op = try #require(try store.fetchPendingOutbox(accountId: owner).last { $0.aggregateType == .workout })
            #expect(try JSONDecoder().decode(WorkoutAggregate.self, from: Data(op.payload.utf8)) == applied)
        }
        let store = GrayedStore(database: try .openQueue(atPath: path.path))
        let active = try #require(try store.fetchActiveWorkout(ownerId: owner))
        #expect(active == applied)
        let row = active.exercises[0]
        let id = active.workout.id
        #expect(!row.sets[0].isCompleted)
        #expect(SetDraft(pending: row.sets[0]).plates == setup)
        _ = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: row.exercise.id,
                             weight: load, reps: 7, plates: setup, accountId: owner)
        let extra = try store.addPendingSet(workoutId: id, ownerId: owner, workoutExerciseId: row.exercise.id,
                                            unit: .kg, accountId: owner)
        #expect(extra.exercises[0].sets.last?.plates == setup)
        let finished = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner)
        let resumed = try store.resumeWorkout(workoutId: id, ownerId: owner, accountId: owner)
        #expect(resumed.exercises == extra.exercises)
        #expect(RememberedWeightSelector.suggestion(in: [finished], workout: resumed.workout, section: row,
                                                    defaultPlaceId: nil, hasDraft: false)?.plates == setup)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try DeviceBackup.export(from: store, ownerId: owner).write(to: file)
        let restored = GrayedStore(database: try .inMemory())
        _ = try DeviceBackup.read(file).restore(to: restored)
        #expect(try restored.fetchActiveWorkout(ownerId: "local")?.exercises[0].sets.last?.plates == setup)
        let server = InMemorySyncServer()
        _ = try await SyncEngine(store: store, transport: server).flushOutbox(accountId: owner)
        let fresh = GrayedStore(database: try .inMemory())
        _ = try await SyncEngine(store: fresh, transport: server).pull(accountId: owner)
        #expect(try fresh.fetchActiveWorkout(ownerId: owner) == resumed)
        let changed = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: row.exercise.id,
            setId: row.sets[0].id, weight: Weight(hundredths: 13500, unit: .kg), reps: 8, accountId: owner)
        #expect(changed.exercises[0].sets[0].plates == nil)
    }
}
