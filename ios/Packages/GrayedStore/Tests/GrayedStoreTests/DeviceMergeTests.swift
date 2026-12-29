import Foundation
import GRDB
import GrayedCore
import Testing
@testable import GrayedStore

@Suite("Device to account merge")
struct DeviceMergeTests {
    let owner = SampleData.ownerId

    private func deviceLibrary() throws -> GrayedStore {
        let old = GrayedStore(database: try .inMemory())
        _ = try old.saveExercise(SampleData.customBeltSquat, accountId: owner)
        _ = try old.savePlace(SampleData.homeGym, accountId: owner)
        _ = try old.saveMachine(SampleData.cornerRack, accountId: owner)
        var plan = SampleData.pushTemplate
        plan.exercises[0].exerciseId = SampleData.customBeltSquat.id
        plan.exercises[0].machineByPlace = [SampleData.homeGym.id: SampleData.cornerRack.id]
        try old.saveTemplateAggregate(plan, accountId: owner)
        var workout = SampleData.completedWorkout
        workout.exercises[0].exercise.exerciseId = SampleData.customBeltSquat.id
        try old.saveWorkoutAggregate(workout, accountId: owner)
        let data = try DeviceBackup.export(from: old, ownerId: owner)
        let local = GrayedStore(database: try .inMemory())
        _ = try JSONDecoder().decode(DeviceBackup.self, from: data).restore(to: local)
        return local
    }

    @Test("Only finished manual records are copied, with original IDs, links and correctly scoped outbox")
    func additive() throws {
        let device = try deviceLibrary()
        let account = GrayedStore(database: try .inMemory())
        let active = try device.activeOrNewWorkout(ownerId: "local", accountId: "local")
        var details = WorkoutDetails(title: "Private", notes: nil, countsTowardGoals: nil, distanceMeters: nil, energyKcal: nil)
        details.externalProvider = "apple_health"
        let health = Workout(id: "private", ownerId: "local", status: .completed, details: details,
                             startedAt: 10, endedAt: 40, createdAt: 10, updatedAt: 40)
        try device.saveWorkoutAggregate(.init(workout: health, exercises: []), accountId: "local")
        let pending = try device.fetchAllOutbox()
        let plan = try DeviceMerge.preview(device: device, account: account, accountId: owner)
        #expect(plan.workoutCount == 1 && plan.skippedWorkouts == 2)
        #expect(plan.templateCount == 1 && plan.machineCount == 1 && plan.exerciseCount == 1 && plan.placeCount == 1)
        #expect(throws: WorkoutCommandError.wrongOwner) {
            try plan.apply(device: device, account: account, accountId: SampleData.otherOwnerId)
        }
        #expect(try account.fetchAllOutbox().isEmpty)
        try plan.apply(device: device, account: account, accountId: owner)
        let entries = try account.fetchPendingOutbox(accountId: owner)
        #expect(entries.map(\.aggregateType) == [.exercise, .place, .machine, .template, .workout])
        #expect(!entries.contains { $0.payload.contains("private") || $0.payload.contains("\"local\"") })
        let row = try #require(try account.completedWorkouts(ownerId: owner).first)
        #expect(row.workout == SampleData.completedWorkout.workout)
        #expect(row.exercises[0].sets == SampleData.completedWorkout.exercises[0].sets)
        #expect(row.exercises[0].exercise.ownerId == owner)
        #expect(row.exercises[0].exercise.exerciseId == SampleData.customBeltSquat.id)
        #expect(try account.fetchTemplates(ownerId: owner).first?.exercises.first?.machineByPlace == ["place-home": "machine-rack-1"])
        #expect(try device.fetchActiveWorkout(ownerId: "local") == active)
        #expect(try device.completedWorkouts(ownerId: "local").count == 2)
        #expect(try device.fetchAllOutbox() == pending)
        #expect(throws: DeviceMerge.MergeError.self) { try plan.apply(device: device, account: account, accountId: owner) }
        #expect(try DeviceMerge.preview(device: device, account: account, accountId: owner).isEmpty)
        #expect(try account.fetchAllOutbox() == entries)
    }

    @Test("Different IDs with overlapping times require explicit opt-in", arguments: [true, false])
    func matches(keep: Bool) throws {
        let device = try deviceLibrary()
        let account = GrayedStore(database: try .inMemory())
        var other = SampleData.completedWorkout.workout
        other.id = "other"
        other.startedAt += 301_000
        try account.saveWorkoutAggregate(.init(workout: other, exercises: []), accountId: owner)
        var template = SampleData.pushTemplate.template
        template.id = "another-template"
        try account.saveTemplateAggregate(.init(template: template, exercises: []), accountId: owner)
        let plan = try DeviceMerge.preview(device: device, account: account, accountId: owner)
        #expect(plan.matches.count == 1 && plan.workoutCount == 0)
        #expect(plan.matches.first?.account.workout == other)
        try plan.apply(device: device, account: account, accountId: owner,
                       includeMatches: keep ? [SampleData.completedWorkout.workout.id] : [])
        #expect(try account.completedWorkouts(ownerId: owner).count == (keep ? 2 : 1))
        #expect(try account.fetchWorkoutAggregate(id: other.id)?.workout == other)
        #expect(try Set(account.fetchTemplates(ownerId: owner).map(\.template.name)) == ["Upper Push", "Upper Push (2)"])
    }

    @Test("A concurrent tombstone invalidates the review and cannot be revived")
    func deleted() throws {
        let device = try deviceLibrary()
        let account = GrayedStore(database: try .inMemory())
        let plan = try DeviceMerge.preview(device: device, account: account, accountId: owner)
        var row = SampleData.completedWorkout
        row.workout.deletedAt = row.workout.updatedAt
        try account.saveWorkoutAggregate(row, accountId: owner)
        #expect(throws: DeviceMerge.MergeError.self) { try plan.apply(device: device, account: account, accountId: owner) }
        let refreshed = try DeviceMerge.preview(device: device, account: account, accountId: owner)
        #expect(refreshed.workoutCount == 0)
        try refreshed.apply(device: device, account: account, accountId: owner)
        #expect(try account.fetchWorkoutAggregate(id: row.workout.id) == row)
    }

    @Test("Changes after review require another preview and preserve account gym defaults")
    func changedSource() throws {
        let device = try deviceLibrary()
        let account = GrayedStore(database: try .inMemory())
        var favorite = SampleData.homeGym
        favorite.id = "account-gym"
        _ = try account.savePlace(favorite, accountId: owner)
        let plan = try DeviceMerge.preview(device: device, account: account, accountId: owner)
        var edited = try #require(try device.fetchTemplates(ownerId: "local").first)
        edited.template.name = "Latest"
        try device.saveTemplateAggregate(edited, accountId: "local")
        #expect(throws: DeviceMerge.MergeError.self) { try plan.apply(device: device, account: account, accountId: owner) }
        let refreshed = try DeviceMerge.preview(device: device, account: account, accountId: owner)
        #expect(refreshed.templateNames == ["Latest"])
        try refreshed.apply(device: device, account: account, accountId: owner)
        #expect(try account.fetchPlace(id: favorite.id) == favorite)
        #expect(try account.fetchPlace(id: SampleData.homeGym.id)?.isDefault == false)
    }

    @Test("Late outbox failure rolls back the entire merge")
    func rollback() throws {
        let device = try deviceLibrary()
        let account = GrayedStore(database: try .inMemory())
        try account.database.writer.write { db in
            try db.execute(sql: """
                CREATE TRIGGER stop_workout BEFORE INSERT ON outbox WHEN NEW.aggregateType = 'workout'
                BEGIN SELECT RAISE(ABORT, 'simulated failure'); END
                """)
        }
        let plan = try DeviceMerge.preview(device: device, account: account, accountId: owner)
        #expect(throws: DatabaseError.self) { try plan.apply(device: device, account: account, accountId: owner) }
        #expect(try account.fetchAllOutbox().isEmpty)
        #expect(try DeviceMerge.preview(device: device, account: account, accountId: owner) == plan)
    }

    @Test("A lost acknowledgment survives offline restart and retries the same operations")
    func retry() async throws {
        let device = try deviceLibrary()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let transport = RetryTransport()
        do {
            let account = GrayedStore(database: try .openQueue(atPath: file.path))
            let plan = try DeviceMerge.preview(device: device, account: account, accountId: owner)
            try plan.apply(device: device, account: account, accountId: owner)
            let engine = SyncEngine(store: account, transport: transport)
            await #expect(throws: URLError.self) { _ = try await engine.sync(accountId: owner) }
        }
        let reopened = GrayedStore(database: try .openQueue(atPath: file.path))
        #expect(try DeviceMerge.preview(device: device, account: reopened, accountId: owner).isEmpty)
        let engine = SyncEngine(store: reopened, transport: transport)
        #expect(try await engine.sync(accountId: SampleData.otherOwnerId).flush.attemptedCount == 0)
        #expect(try await engine.sync(accountId: owner).flush.acknowledgedCount == 5)
        #expect(try reopened.fetchAllOutbox().isEmpty)
        #expect(try reopened.completedWorkouts(ownerId: owner).count == 1)
    }
}

private actor RetryTransport: SyncTransport {
    private var accepted: [SyncPushOp]?
    func push(_ request: SyncPushRequest) async throws -> SyncPushResponse {
        if accepted == nil {
            accepted = request.ops
            throw URLError(.timedOut)
        }
        #expect(accepted == request.ops)
        #expect(request.ops.allSatisfy { $0.updatedAt == 0 && $0.baseVersion == 0 })
        return SyncPushResponse(results: request.ops.map {
            SyncPushResult(opId: $0.opId, aggregateType: $0.aggregateType, aggregateId: $0.aggregateId,
                           status: .duplicate, version: 1, seq: 1)
        })
    }
    func pull(cursor: Int64) async throws -> SyncPullResponse { .init(cursor: cursor, items: []) }
}
