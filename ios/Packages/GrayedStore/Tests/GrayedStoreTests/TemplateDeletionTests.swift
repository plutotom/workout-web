import Foundation
import GrayedCore
import Testing
@testable import GrayedStore

@Test func templateDeletionSurvivesRestartAndSync() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let owner = SampleData.ownerId
    let plan = SampleData.pushTemplate
    let id = plan.template.id
    let active: WorkoutAggregate
    do {
        let store = GrayedStore(database: try DatabaseManager.openQueue(atPath: url.path))
        try store.saveTemplateAggregate(plan, accountId: owner)
        active = try store.activeOrNewWorkout(ownerId: owner, accountId: owner, templateId: id)
        #expect(throws: WorkoutCommandError.wrongOwner) {
            try store.deleteTemplate(id: id, ownerId: "other")
        }
        #expect(try store.fetchTemplates(ownerId: owner) == [plan])
        let count = try store.fetchAllOutbox().count
        try store.deleteTemplate(id: id, ownerId: owner)
        try store.deleteTemplate(id: id, ownerId: owner)
        #expect(throws: WorkoutCommandError.templateDeleted) {
            try store.saveTemplateAggregate(plan, accountId: owner)
        }
        #expect(try store.fetchAllOutbox().count == count + 1)
    }
    let reopened = GrayedStore(database: try DatabaseManager.openQueue(atPath: url.path))
    #expect(try reopened.fetchTemplates(ownerId: owner).isEmpty)
    #expect(try reopened.fetchActiveWorkout(ownerId: owner) == active)
    let server = InMemorySyncServer()
    let engine = SyncEngine(store: reopened, transport: server)
    _ = try await engine.flushOutbox(accountId: owner)
    _ = try await engine.flushOutbox(accountId: owner)
    let fresh = GrayedStore(database: try DatabaseManager.inMemory())
    _ = try await SyncEngine(store: fresh, transport: server).pull(accountId: owner)
    #expect(try fresh.fetchTemplates(ownerId: owner).isEmpty)
    let deleted = try #require(try fresh.fetchTemplateAggregate(id: id))
    #expect(deleted.template.deletedAt != nil)
    #expect(deleted.template.name == plan.template.name)
    #expect(try fresh.fetchActiveWorkout(ownerId: owner) == active)
}
