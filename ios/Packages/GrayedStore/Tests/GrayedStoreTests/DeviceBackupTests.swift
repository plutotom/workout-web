import Foundation
import GrayedCore
import Testing
@testable import GrayedStore

@Suite("Private device backup")
struct DeviceBackupTests {
    private func fixture(_ name: String) -> URL {
        let root = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        return root.appendingPathComponent("src/lib/fixtures/import-compat/\(name).json")
    }

    @Test("Existing web and phone backups restore privately without touching a workout in progress",
          arguments: ["web-backup-v1-pre-places", "ios-backup-v1-original", "ios-backup-v1-notes"])
    func restore(_ name: String) throws {
        let store = GrayedStore(database: try .inMemory())
        let active = try store.activeOrNewWorkout(ownerId: "local", accountId: "local", now: 1)
        let before = try store.fetchAllOutbox()
        let backup = try DeviceBackup.read(fixture(name))
        let result = try backup.restore(to: store)
        #expect(result.templates == 1)
        #expect(result.workouts == 1)
        let imported = try #require(store.completedWorkouts(ownerId: "local").first)
        let plan = try #require(store.fetchTemplates(ownerId: "local").first)
        #expect(plan.exercises.first?.exerciseId == "builtin:bench")
        #expect(plan.exercises.first?.resolvedTargets.first?.weight?.hundredths == 18500)
        #expect(try store.customExercises(ownerId: "local").count == 1)
        if name == "ios-backup-v1-notes" {
            #expect(imported.workout.details?.notes?.contains("Bench") == true)
            #expect(plan.exercises.first?.stickyNote == "Pause on the chest")
        } else {
            #expect(imported.exercises.first?.sets.first?.isCompleted == true)
        }
        #expect(try store.fetchActiveWorkout(ownerId: "local") == active)
        #expect(try store.fetchAllOutbox() == before)
        var changed = plan
        changed.template.name = "Edited locally"
        try store.saveTemplateAggregate(changed, accountId: "local")
        let repeated = try backup.restore(to: store)
        #expect(repeated.workouts == 0 && repeated.templates == 0)
        #expect(try store.fetchTemplates(ownerId: "local").first?.template.name == "Edited locally")
    }

    @Test("A template share cannot be mistaken for a full account backup")
    func wrongFormat() {
        #expect(throws: DeviceBackup.ImportError.invalid) {
            _ = try DeviceBackup.read(fixture("portable-export-v1"))
        }
    }

    @Test("A malformed late row rolls back templates and settings too")
    func rollback() throws {
        let store = GrayedStore(database: try .inMemory())
        let data = try Data(contentsOf: fixture("ios-backup-v1-original"))
        var source = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var sessions = try #require(source["sessions"] as? [[String: Any]])
        sessions[0]["completedAt"] = NSNull()
        sessions[0]["durationSeconds"] = 1e28
        source["sessions"] = sessions
        let invalid = try JSONSerialization.data(withJSONObject: source)
        let backup = try JSONDecoder().decode(DeviceBackup.self, from: invalid)
        #expect(throws: DeviceBackup.ImportError.invalid) { _ = try backup.restore(to: store) }
        #expect(try store.fetchTemplates(ownerId: "local").isEmpty)
        #expect(try store.fetchSettings(ownerId: "local") == nil)
        #expect(try store.fetchAllOutbox().isEmpty)
    }
}

extension DeviceBackupTests {
    @Test func nativeLibraryRoundTrip() throws {
        let source = GrayedStore(database: try .inMemory())
        try SampleData.populateRepresentativeV1Data(in: source)
        let owner = SampleData.ownerId
        let active = try source.activeOrNewWorkout(ownerId: owner, accountId: owner,
                                                  templateId: SampleData.pushTemplate.template.id)
        let other = try source.activeOrNewWorkout(ownerId: "other", accountId: "other")
        let queued = try source.fetchAllOutbox()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let data = try DeviceBackup.export(from: source, ownerId: owner)
        try data.write(to: file)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains(other.workout.id))
        #expect(!text.contains("op-wk-1"))
        #expect(try source.fetchAllOutbox() == queued)
        let backup = try DeviceBackup.read(file)
        #expect(backup.hasActiveWorkout && backup.workoutCount == 1 && backup.templateCount == 1)
        let restored = GrayedStore(database: try .inMemory())
        let result = try backup.restore(to: restored)
        #expect(result.workouts == 2 && result.templates == 1)
        let workout = try #require(try restored.completedWorkouts(ownerId: "local").first)
        let original = SampleData.completedWorkout
        #expect(workout.workout.id == original.workout.id)
        #expect(workout.exercises[0].sets.map(\.weight) == original.exercises[0].sets.map(\.weight))
        #expect(workout.exercises[0].sets.allSatisfy { $0.ownerId == "local" })
        #expect(try restored.fetchActiveWorkout(ownerId: "local")?.workout.id == active.workout.id)
        #expect(try restored.fetchSettings(ownerId: "local")?.barWeight == SampleData.settings.barWeight)
        #expect(try restored.fetchMachines(ownerId: "local").first?.id == SampleData.cornerRack.id)
        #expect(try restored.fetchPlaces(ownerId: "local").first?.id == SampleData.homeGym.id)
        #expect(try restored.customExercises(ownerId: "local").first?.id == SampleData.customBeltSquat.id)
        #expect(try backup.restore(to: restored).workouts == 0)
        #expect(try restored.fetchAllOutbox().isEmpty)
        let busy = GrayedStore(database: try .inMemory())
        let current = try busy.activeOrNewWorkout(ownerId: "local", accountId: "local")
        #expect(try backup.restore(to: busy).skippedActive)
        #expect(try busy.fetchActiveWorkout(ownerId: "local") == current)
    }
}
