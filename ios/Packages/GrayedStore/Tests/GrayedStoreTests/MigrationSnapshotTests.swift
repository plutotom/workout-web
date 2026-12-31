import Foundation
import GRDB
import GrayedCore
import Testing
@testable import GrayedStore

@Suite("Migration snapshot harness")
struct MigrationSnapshotTests {
    @Test("upgrades every committed snapshot fixture to current schema without losing data")
    func migratesAllSnapshots() throws {
        let fixturesDir = try #require(
            Bundle.module.url(forResource: "Fixtures", withExtension: nil),
            "Fixtures bundle directory must exist"
        )
        let contents = try FileManager.default.contentsOfDirectory(
            at: fixturesDir,
            includingPropertiesForKeys: nil
        )
        let snapshots = contents
            .filter { $0.pathExtension == "sqlite" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        #expect(Set(snapshots.map(\.lastPathComponent)).isSuperset(of: ["v1.sqlite", "v2.sqlite", "v3.sqlite", "v4.sqlite", "v5.sqlite", "v6.sqlite", "v7.sqlite", "v8.sqlite", "v9.sqlite"]))

        for snapshotURL in snapshots {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("migration-test-\(UUID().uuidString)-\(snapshotURL.lastPathComponent)")
            defer { try? FileManager.default.removeItem(at: tempURL) }

            try FileManager.default.copyItem(at: snapshotURL, to: tempURL)

            // Opening runs Migrations.migrator up to the latest schema version.
            let dbManager = try DatabaseManager.openQueue(atPath: tempURL.path)
            let store = GrayedStore(database: dbManager)

            // Verify SQLite integrity and foreign key constraints after migration.
            try dbManager.reader.read { db in
                let integrity = try String.fetchOne(db, sql: "PRAGMA integrity_check")
                #expect(integrity == "ok")

                let fkViolations = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check")
                #expect(fkViolations.isEmpty)

                let applied = try Migrations.migrator.appliedMigrations(db)
                #expect(applied.contains(Migrations.v1Identifier))
                #expect(applied.contains("v2_template_origin"))
                #expect(applied.contains("v3_machine_exercise_and_set_targets"))
                #expect(applied.contains("v4_template_machines"))
                #expect(applied.contains("v5_workout_details"))
                #expect(applied.contains("v6_health"))
                #expect(applied.contains("v7_workout_recovery"))
                #expect(applied.contains("v8_set_plates"))
                #expect(applied.contains("v9_tracking_mode"))
            }

            // Assert representative v1 data survived the upgrade intact.
            let builtIn = try store.fetchExercise(id: SampleData.builtInBench.id)
            #expect(builtIn == SampleData.builtInBench)

            let custom = try store.fetchExercise(id: SampleData.customBeltSquat.id)
            #expect(custom == SampleData.customBeltSquat)

            let place = try store.fetchPlace(id: SampleData.homeGym.id)
            #expect(place == SampleData.homeGym)

            let hasDetails = ["v5.sqlite", "v6.sqlite", "v7.sqlite", "v8.sqlite", "v9.sqlite"].contains(snapshotURL.lastPathComponent)
            let hasMachines = hasDetails || snapshotURL.lastPathComponent == "v4.sqlite"
            let hasTargets = hasMachines || snapshotURL.lastPathComponent == "v3.sqlite"
            var machine = SampleData.cornerRack
            var template = SampleData.pushTemplate
            var expected = SampleData.completedWorkout
            if snapshotURL.lastPathComponent != "v1.sqlite" {
                expected.exercises[0].exercise.templateExerciseId = "tplex-1"
            }
            if hasDetails {
                expected.workout.details = try JSONDecoder().decode(WorkoutDetails.self, from:
                    Data(#"{"title":"Training","notes":"Synthetic","countsTowardGoals":false}"#.utf8))
            }
            if hasMachines {
                template.exercises[0].machineByPlace = [SampleData.homeGym.id: machine.id]
            }
            if hasTargets {
                machine.exerciseId = SampleData.builtInBench.id
                template.exercises[0].setTargets = [
                    SetTarget(reps: 10, weight: Weight(hundredths: 6000, unit: .lb)),
                    SetTarget(reps: 8, weight: Weight(hundredths: 2925, unit: .kg)), SetTarget()
                ]
                for index in 0..<2 {
                    let target = template.exercises[0].resolvedTargets[index]
                    expected.exercises[0].sets[index].templateSlot = TemplateSlot(position: index, target: target)
                }
            } else {
                let usage = try store.legacyMachineLifts(ownerId: SampleData.ownerId)
                #expect(usage[machine.id] == [SampleData.builtInBench.id])
            }
            #expect(try store.fetchMachine(id: machine.id) == machine)
            #expect(try store.fetchTemplateAggregate(id: template.template.id) == template)
            #expect(try store.fetchWorkoutAggregate(id: expected.workout.id) == expected)

            let settings = try store.fetchSettings(ownerId: SampleData.ownerId)
            var expectedSettings = SampleData.settings
            if snapshotURL.lastPathComponent == "v9.sqlite" {
                expectedSettings.trackingOverrides = ["custom:hold": .time]
                let timed = try #require(try store.fetchWorkoutAggregate(id: "timed"))
                #expect(timed.exercises.first?.exercise.mode == .time)
                #expect(timed.exercises.first?.sets.first?.durationSeconds == 90)
                #expect(timed.exercises.first?.sets.first?.reps == nil)
                let plan = try #require(try store.fetchTemplateAggregate(id: "holds"))
                #expect(plan.exercises.first?.mode == .time)
                #expect(plan.exercises.first?.resolvedTargets.first?.durationSeconds == 30)
            }
            #expect(settings == expectedSettings)

            let outbox = try store.fetchPendingOutbox(accountId: SampleData.ownerId)
            #expect(outbox.count == (hasTargets ? 9 : 6) + (hasMachines ? 1 : 0))
            // Pre-upgrade outbox bytes must remain decodable without the new keys.
            let oldTemplate = try #require(outbox.first { $0.opId == "op-tpl-1" })
            let oldMachine = try #require(outbox.first { $0.opId == "op-machine-1" })
            #expect(try JSONDecoder().decode(TemplateAggregate.self, from: Data(oldTemplate.payload.utf8)) == SampleData.pushTemplate)
            #expect(try JSONDecoder().decode(Machine.self, from: Data(oldMachine.payload.utf8)) == SampleData.cornerRack)

            let syncState = try store.fetchSyncState(accountId: SampleData.ownerId)
            #expect(syncState.pullCursor == 42)
            #expect(syncState.lastPullAt == 1_700_005_000_000)
        }
    }
}
