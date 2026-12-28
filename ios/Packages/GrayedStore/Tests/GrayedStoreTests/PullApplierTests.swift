import Foundation
import GrayedCore
import Testing
@testable import GrayedStore

@Suite("PullApplier and end-to-end fake sync round-trip")
struct PullApplierTests {
    @Test("applies aggregates, tombstones, and advances pullCursor in one transaction; idempotent on replay")
    func pullAppliesAggregatesTombstonesAndIsIdempotent() async throws {
        let db = try DatabaseManager.inMemory()
        let store = GrayedStore(database: db)
        let transport = FakeSyncTransport()
        let engine = SyncEngine(store: store, transport: transport)

        var deletedPlace = SampleData.homeGym
        deletedPlace.deletedAt = 1_700_009_000_000
        deletedPlace.updatedAt = 1_700_009_000_000

        let pullResponse = SyncPullResponse(
            cursor: 7,
            items: [
                SyncPullItem(
                    aggregateType: .workout,
                    aggregateId: SampleData.completedWorkout.workout.id,
                    version: 2,
                    seq: 5,
                    updatedAt: SampleData.completedWorkout.workout.updatedAt,
                    deletedAt: nil,
                    doc: try JSONValue.fromEncodable(SampleData.completedWorkout)
                ),
                SyncPullItem(
                    aggregateType: .template,
                    aggregateId: SampleData.pushTemplate.template.id,
                    version: 1,
                    seq: 6,
                    updatedAt: SampleData.pushTemplate.template.updatedAt,
                    deletedAt: nil,
                    doc: try JSONValue.fromEncodable(SampleData.pushTemplate)
                ),
                SyncPullItem(
                    aggregateType: .place,
                    aggregateId: deletedPlace.id,
                    version: 3,
                    seq: 7,
                    updatedAt: deletedPlace.updatedAt,
                    deletedAt: deletedPlace.deletedAt,
                    doc: try JSONValue.fromEncodable(deletedPlace)
                ),
            ],
            hasMore: false
        )

        await transport.setPullResponse(pullResponse, forCursor: 0)

        let summary = try await engine.pull(accountId: SampleData.ownerId)
        #expect(summary.pagesFetched == 1)
        #expect(summary.itemsApplied == 3)
        #expect(summary.finalCursor == 7)

        #expect(try store.fetchWorkoutAggregate(id: SampleData.completedWorkout.workout.id) == SampleData.completedWorkout)
        #expect(try store.fetchTemplateAggregate(id: SampleData.pushTemplate.template.id) == SampleData.pushTemplate)
        #expect(try store.fetchPlace(id: deletedPlace.id)?.deletedAt == 1_700_009_000_000)
        #expect(try store.fetchSyncState(accountId: SampleData.ownerId).pullCursor == 7)

        // Replay the exact same response: must be idempotent without duplicating child rows or regressing cursor.
        try PullApplier.apply(response: pullResponse, accountId: SampleData.ownerId, in: db, now: 1_700_010_000_000)
        #expect(try store.fetchWorkoutAggregate(id: SampleData.completedWorkout.workout.id) == SampleData.completedWorkout)
        #expect(try store.fetchTemplateAggregate(id: SampleData.pushTemplate.template.id) == SampleData.pushTemplate)
        #expect(try store.fetchSyncState(accountId: SampleData.ownerId).pullCursor == 7)
    }

    @Test("bad item inside pull response rolls back both earlier items and pullCursor")
    func pullAtomicityOnInvalidPayload() throws {
        let db = try DatabaseManager.inMemory()
        let store = GrayedStore(database: db)

        let badResponse = SyncPullResponse(
            cursor: 10,
            items: [
                SyncPullItem(
                    aggregateType: .place,
                    aggregateId: SampleData.homeGym.id,
                    version: 1,
                    seq: 9,
                    updatedAt: SampleData.homeGym.updatedAt,
                    deletedAt: nil,
                    doc: try JSONValue.fromEncodable(SampleData.homeGym)
                ),
                SyncPullItem(
                    aggregateType: .workout,
                    aggregateId: "corrupt-wk",
                    version: 1,
                    seq: 10,
                    updatedAt: 1_000,
                    deletedAt: nil,
                    doc: .object(["broken": .bool(true)])
                ),
            ],
            hasMore: false
        )

        #expect(throws: Error.self) {
            try PullApplier.apply(response: badResponse, accountId: SampleData.ownerId, in: db)
        }

        // Neither the first place nor the cursor advance should have committed.
        #expect(try store.fetchPlace(id: SampleData.homeGym.id) == nil)
        #expect(try store.fetchSyncState(accountId: SampleData.ownerId).pullCursor == 0)
    }

    @Test("offline log -> reopen (force-quit) -> reconnect arrives once -> fresh install pulls back")
    func offlineForceQuitAndFreshInstallRoundTrip() async throws {
        let deviceAPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("device-a-\(UUID().uuidString).sqlite")
        let deviceBPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("device-b-\(UUID().uuidString).sqlite")
        defer {
            try? FileManager.default.removeItem(at: deviceAPath)
            try? FileManager.default.removeItem(at: deviceBPath)
        }

        // 1. Device A logs a workout while completely offline.
        do {
            let dbA = try DatabaseManager.openQueue(atPath: deviceAPath.path)
            let storeA = GrayedStore(database: dbA)
            try storeA.saveWorkoutAggregate(
                SampleData.completedWorkout,
                accountId: SampleData.ownerId,
                opId: "op-offline-1"
            )
            #expect(try storeA.fetchPendingOutbox(accountId: SampleData.ownerId).count == 1)
        }

        // 2. Simulate force-quit and cold reopen on Device A; reconnect and push to fake server.
        let server = InMemorySyncServer()
        do {
            let dbAReopened = try DatabaseManager.openQueue(atPath: deviceAPath.path)
            let storeA = GrayedStore(database: dbAReopened)
            let engineA = SyncEngine(store: storeA, transport: server)

            let flush = try await engineA.flushOutbox(accountId: SampleData.ownerId)
            #expect(flush.acknowledgedCount == 1)
            #expect(try storeA.fetchPendingOutbox(accountId: SampleData.ownerId).isEmpty)

            // Re-pushing the exact same opId directly to the server deduplicates it.
            let dupResponse = try await server.push(
                SyncPushRequest(ops: [
                    SyncPushOp(
                        opId: "op-offline-1",
                        aggregateType: .workout,
                        aggregateId: SampleData.completedWorkout.workout.id,
                        baseVersion: 0,
                        updatedAt: SampleData.completedWorkout.workout.updatedAt,
                        doc: try JSONValue.fromEncodable(SampleData.completedWorkout)
                    ),
                ])
            )
            #expect(dupResponse.results.first?.status == .duplicate)
            #expect(await server.storedDocCount == 1)
        }

        // 3. Fresh install on Device B pulls everything back from cursor 0.
        do {
            let dbB = try DatabaseManager.openQueue(atPath: deviceBPath.path)
            let storeB = GrayedStore(database: dbB)
            let engineB = SyncEngine(store: storeB, transport: server)

            let pulled = try await engineB.pull(accountId: SampleData.ownerId)
            #expect(pulled.itemsApplied == 1)
            #expect(pulled.finalCursor == 1)

            let restored = try storeB.fetchWorkoutAggregate(id: SampleData.completedWorkout.workout.id)
            #expect(restored == SampleData.completedWorkout)
        }
    }
}

actor InMemorySyncServer: SyncTransport {
    private var appliedOps: [String: SyncPushResult] = [:]
    private var docs: [String: SyncPullItem] = [:]
    private var seq: Int64 = 0

    var storedDocCount: Int { docs.count }

    func push(_ request: SyncPushRequest) async throws -> SyncPushResponse {
        var results: [SyncPushResult] = []
        for op in request.ops {
            if let existing = appliedOps[op.opId] {
                results.append(
                    SyncPushResult(
                        opId: op.opId,
                        aggregateType: existing.aggregateType,
                        aggregateId: existing.aggregateId,
                        status: .duplicate,
                        version: existing.version,
                        seq: existing.seq
                    )
                )
                continue
            }
            let key = "\(op.aggregateType.rawValue):\(op.aggregateId)"
            let current = docs[key]
            seq += 1
            let nextVersion = (current?.version ?? 0) + 1
            let item = SyncPullItem(
                aggregateType: op.aggregateType,
                aggregateId: op.aggregateId,
                version: nextVersion,
                seq: seq,
                updatedAt: op.updatedAt,
                deletedAt: op.deletedAt,
                doc: op.doc
            )
            docs[key] = item
            let result = SyncPushResult(
                opId: op.opId,
                aggregateType: op.aggregateType,
                aggregateId: op.aggregateId,
                status: .applied,
                version: nextVersion,
                seq: seq
            )
            appliedOps[op.opId] = result
            results.append(result)
        }
        return SyncPushResponse(results: results)
    }

    func pull(cursor: Int64) async throws -> SyncPullResponse {
        let items = docs.values
            .filter { $0.seq > cursor }
            .sorted { $0.seq < $1.seq }
        let nextCursor = items.last?.seq ?? cursor
        return SyncPullResponse(cursor: nextCursor, items: items, hasMore: false)
    }
}

extension StageTwoTests {
    @Test func offlineTemplateAndEquipmentRoundTrip() async throws {
        let server = InMemorySyncServer()
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        try store.savePlace(SampleData.homeGym, accountId: owner)
        try store.saveMachine(SampleData.cornerRack, accountId: owner)
        try store.saveTemplateAggregate(SampleData.pushTemplate, accountId: owner)
        let start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner,
                                                 templateId: SampleData.pushTemplate.template.id)
        let exerciseId = start.exercises[0].exercise.id
        let active = try store.selectMachine(workoutId: start.workout.id, workoutExerciseId: exerciseId,
                                              machineId: SampleData.cornerRack.id, ownerId: owner)
        try store.updateStickyNote(workoutId: start.workout.id, workoutExerciseId: exerciseId,
                                   note: "New note", ownerId: owner)
        let engine = SyncEngine(store: store, transport: server)
        let sent = try await engine.flushOutbox(accountId: owner)
        #expect(sent.acknowledgedCount == 6)
        let fresh = GrayedStore(database: try DatabaseManager.inMemory())
        _ = try await SyncEngine(store: fresh, transport: server).pull(accountId: owner)
        #expect(try fresh.fetchActiveWorkout(ownerId: owner) == active)
        #expect(try fresh.fetchTemplates(ownerId: owner).first?.exercises.first?.stickyNote == "New note")
        #expect(try fresh.fetchMachines(ownerId: owner) == [SampleData.cornerRack])
        #expect(try fresh.fetchPlaces(ownerId: owner) == [SampleData.homeGym])
    }
}

extension VariantAndTargetTests {
    @Test func offlineFinishAndUpdateRestoreOnFreshInstall() async throws {
        let server = InMemorySyncServer()
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        var template = SampleData.pushTemplate
        template.exercises[0].setTargets = [first, second, SetTarget()]
        try store.saveTemplateAggregate(template, accountId: owner)
        try store.savePlace(SampleData.homeGym, accountId: owner)
        let start = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: template.template.id)
        let id = start.workout.id
        let row = start.exercises[0].exercise.id
        let selected = try store.addAndSelectMachine(workoutId: id, workoutExerciseId: row,
            placeId: SampleData.homeGym.id, name: "North rack", ownerId: owner)
        let machineId = try #require(selected.exercises[0].exercise.machineId)
        let time = selected.workout.updatedAt
        let logged = try store.logSet(workoutId: id, ownerId: owner, workoutExerciseId: row,
                                       weight: load, reps: 7, accountId: owner, now: time)
        let finished = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner, now: time)
        #expect(finished.workout.updatedAt > logged.workout.updatedAt)
        #expect(finished.workout.endedAt == time)
        #expect(try store.updateTemplateTargets(workoutId: id, ownerId: owner))
        let engine = SyncEngine(store: store, transport: server)
        _ = try await engine.flushOutbox(accountId: owner)
        #expect(try store.fetchPendingOutbox(accountId: owner).isEmpty)
        let fresh = GrayedStore(database: try DatabaseManager.inMemory())
        _ = try await SyncEngine(store: fresh, transport: server).pull(accountId: owner)
        #expect(try fresh.fetchWorkoutAggregate(id: id) == finished)
        #expect(try fresh.fetchMachine(id: machineId)?.exerciseId == template.exercises[0].exerciseId)
        let restored = try #require(try fresh.fetchTemplateAggregate(id: template.template.id))
        #expect(restored.exercises[0].setTargets == [SetTarget(reps: 7, weight: load), second, SetTarget()])
        #expect(try fresh.fetchAllOutbox().isEmpty)
    }
}

@Suite("Account imports")
struct AccountImportTests {
    @Test("A synthetic Convex legacy pull restores named exercises, notes, targets and events without echoing uploads")
    func legacyResponse() throws {
        let url = try #require(Bundle.module.url(forResource: "legacy-page", withExtension: "json", subdirectory: "Fixtures"))
        let page = try JSONDecoder().decode(SyncPullResponse.self, from: Data(contentsOf: url))
        let db = try DatabaseManager.inMemory()
        let store = GrayedStore(database: db)
        let owner = "user_one"
        for _ in 0..<2 {
            try PullApplier.apply(response: page, accountId: owner, in: db)
        }
        let history = try store.completedWorkouts(ownerId: owner)
        #expect(history.count == 2)
        #expect(history.first?.workout.details?.title == "Running")
        #expect(history.first?.workout.details?.countsTowardGoals == false)
        let exercise = try #require(history.last?.exercises.first)
        #expect(exercise.sets.first?.weight.hundredths == 4550)
        #expect(try store.fetchExercise(id: exercise.exercise.exerciseId)?.name == "Belt squat")
        let machineId = try #require(exercise.exercise.machineId)
        #expect(try store.fetchMachine(id: machineId)?.name == "Left")
        let templates = try store.fetchTemplates(ownerId: owner)
        #expect(templates.count == 1)
        let row = try #require(templates.first?.exercises.first)
        #expect(row.stickyNote == "Low pulley")
        #expect(row.resolvedTargets.first?.weight?.hundredths == 4550)
        #expect(row.resolvedTargets.last == SetTarget())
        #expect(try store.fetchAllOutbox().isEmpty)
    }

    @Test("A pull racing a local edit rolls back the entire page and retries without advancing the cursor")
    func pendingEdit() throws {
        let db = try DatabaseManager.inMemory()
        let store = GrayedStore(database: db)
        let owner = SampleData.ownerId
        let place = SampleData.homeGym
        try store.savePlace(place, accountId: owner)
        var remote = place
        remote.name = "Remote"
        let template = SampleData.pushTemplate
        let page = SyncPullResponse(cursor: 2, items: [
            SyncPullItem(aggregateType: .template, aggregateId: template.template.id, version: 1, seq: 1,
                         updatedAt: 100, doc: try .fromEncodable(template)),
            SyncPullItem(aggregateType: .place, aggregateId: place.id, version: 1, seq: 2,
                         updatedAt: 100, doc: try .fromEncodable(remote))
        ])
        #expect(throws: SyncTransportError.pendingChanges) {
            try PullApplier.apply(response: page, accountId: owner, in: db)
        }
        #expect(try store.fetchTemplateAggregate(id: template.template.id) == nil)
        #expect(try store.fetchSyncState(accountId: owner).pullCursor == 0)
        #expect(try store.fetchPlace(id: place.id) == place)
        #expect(try store.fetchPendingOutbox(accountId: owner).count == 1)
    }

    @Test("Reject a mismatched account even inside a set")
    func ownerMismatch() throws {
        let db = try DatabaseManager.inMemory()
        var workout = SampleData.completedWorkout
        workout.exercises[0].sets[0].ownerId = SampleData.otherOwnerId
        let item = SyncPullItem(aggregateType: .workout, aggregateId: workout.workout.id, version: 1,
                                seq: 1, updatedAt: 2, doc: try .fromEncodable(workout))
        #expect(throws: SyncTransportError.invalidResponse) {
            try PullApplier.apply(response: .init(cursor: 1, items: [item]), accountId: SampleData.ownerId, in: db)
        }
    }

    @Test("Offline queues larger than the server limit drain in order")
    func batchPush() async throws {
        let store = GrayedStore(database: try .inMemory())
        let server = FakeSyncTransport()
        for index in 0..<205 {
            var place = SampleData.homeGym
            place.updatedAt += Int64(index)
            try store.savePlace(place, accountId: SampleData.ownerId, opId: "edit-\(index)")
        }
        let result = try await SyncEngine(store: store, transport: server).sync(accountId: SampleData.ownerId)
        #expect(result.flush.acknowledgedCount == 205)
        let requests = await server.pushedRequests
        #expect(requests.map { $0.ops.count } == [100, 100, 5])
        #expect(try store.fetchAllOutbox().isEmpty)
    }
}

extension PullApplierTests {
    @Test func resumeAndRefinishSyncAsOneWorkout() async throws {
        let owner = SampleData.ownerId
        let store = GrayedStore(database: try DatabaseManager.inMemory())
        let server = InMemorySyncServer()
        let sync = SyncEngine(store: store, transport: server)
        var saved = SampleData.completedWorkout
        saved.workout.details = WorkoutDetails(title: "Push", notes: "Keep this", countsTowardGoals: true,
                                              distanceMeters: nil, energyKcal: nil)
        saved.workout.details?.externalId = "sample-health-id"
        let id = saved.workout.id
        let time = try #require(saved.workout.endedAt)
        try store.saveWorkoutAggregate(saved, accountId: owner, createdAt: time)
        _ = try await sync.flushOutbox(accountId: owner)
        let active = try store.resumeWorkout(workoutId: id, ownerId: owner, accountId: owner, now: time)
        #expect(active.workout.updatedAt > saved.workout.updatedAt)
        #expect(active.workout.endedAt == nil)
        #expect(active.workout.startedAt == saved.workout.startedAt)
        #expect(active.workout.details == saved.workout.details)
        #expect(active.exercises == saved.exercises)
        #expect(try store.completedWorkouts(ownerId: owner).isEmpty)
        _ = try await sync.flushOutbox(accountId: owner)
        let fresh = GrayedStore(database: try DatabaseManager.inMemory())
        let receiver = SyncEngine(store: fresh, transport: server)
        _ = try await receiver.pull(accountId: owner)
        #expect(try fresh.fetchActiveWorkout(ownerId: owner) == active)
        let done = try store.finishWorkout(workoutId: id, ownerId: owner, accountId: owner, now: time + 500)
        _ = try await sync.flushOutbox(accountId: owner)
        _ = try await receiver.pull(accountId: owner)
        #expect(await server.storedDocCount == 1)
        #expect(try fresh.fetchWorkouts(ownerId: owner) == [done])
        #expect(done.exercises == saved.exercises)
        #expect(done.workout.details == saved.workout.details)
    }
}
