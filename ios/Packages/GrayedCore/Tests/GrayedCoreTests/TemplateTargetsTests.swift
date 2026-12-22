import Testing
@testable import GrayedCore

@Suite("Template slots and machine choices")
struct TemplateTargetsTests {
    @Test func uniformFallbackDoesNotFillExplicitBlanks() {
        let original = SetTarget(reps: 10, weight: Weight(hundredths: 6000, unit: .lb))
        var row = TemplateExercise(id: "row", ownerId: "a", templateId: "t", position: 0,
                                   exerciseId: "curl", setCount: 3, targetReps: original.reps,
                                   presetWeight: original.weight, createdAt: 1, updatedAt: 1)
        #expect(row.resolvedTargets == [original, original, original])
        row.setTargets = [SetTarget(), SetTarget(reps: 8)]
        #expect(row.resolvedTargets == [SetTarget(), SetTarget(reps: 8), original])
        row.replaceTargets([original, original])
        #expect(row.setCount == 2 && row.presetWeight == original.weight && row.targetReps == 10)
        row.replaceTargets([original, SetTarget(reps: 10)])
        #expect(row.presetWeight == nil && row.targetReps == 10)
    }

    @Test func prefillDistinguishesZeroFromMissingAndNeverUsesCompletedSets() {
        var pending = WorkoutSet(id: "s", ownerId: "a", workoutExerciseId: "e", position: 0,
                                 weight: .zero(.kg), reps: 8, createdAt: 1, updatedAt: 1)
        #expect(SetDraft(pending: pending) == SetDraft(SetTarget(reps: 8)))
        pending.templateSlot = TemplateSlot(position: 0, target: SetTarget(reps: 8, weight: .zero(.kg)))
        let editor = SetDraft(pending: pending)
        #expect(editor.unit == .kg && editor.reps == "8" && editor.weight == "0")
        pending.completedAt = 2
        #expect(SetDraft(pending: pending).isEmpty)
    }

    @Test func stationScopeAndLegacyHistory() {
        var station = Machine(id: "m", ownerId: "a", placeId: "elgin", exerciseId: "builtin:face-pull",
                              name: "East cable", createdAt: 1, updatedAt: 1)
        var workout = Workout(id: "w", ownerId: "a", status: .active, startedAt: 1,
                              placeId: "elgin", createdAt: 1, updatedAt: 1)
        func accepts(_ lift: String, history: Set<String> = []) -> Bool {
            station.isAvailable(for: lift, in: workout, previousLifts: history)
        }
        #expect(accepts("builtin:lat-pulldown"))
        #expect(!accepts("builtin:bench"))
        station.exerciseId = nil
        #expect(!accepts("builtin:face-pull"))
        #expect(accepts("builtin:face-pull", history: ["builtin:lat-pulldown"]))
        station.exerciseId = "builtin:face-pull"
        workout.placeId = "wheaton"
        #expect(!accepts("builtin:face-pull"))
        workout.placeId = "elgin"
        workout.ownerId = "b"
        #expect(!accepts("builtin:face-pull"))
        workout.ownerId = "a"
        station.archivedAt = 2
        #expect(!accepts("builtin:face-pull"))
    }
}
