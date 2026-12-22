extension Machine {
    /// Generic "Machine" covers unrelated stations. Only share equipment
    /// families that identify a reusable station across multiple lifts.
    public static func matches(_ source: String, exerciseId: String) -> Bool {
        if source == exerciseId { return true }
        func family(_ id: String) -> String? {
            switch BuiltInExerciseCatalog.shared.exercise(id: id)?.equipment {
            case "Cable": "cable"
            case "Smith", "Smith Machine": "smith"
            default: nil
            }
        }
        guard let equipment = family(source) else { return false }
        return equipment == family(exerciseId)
    }

    public func isAvailable(for exerciseId: String, in workout: Workout, previousLifts: Set<String>) -> Bool {
        isAvailable(for: exerciseId, owner: workout.ownerId, gym: workout.placeId, previousLifts: previousLifts)
    }

    public func isAvailable(for exerciseId: String, owner: String, gym: String?, previousLifts: Set<String>) -> Bool {
        guard ownerId == owner, placeId == gym,
              deletedAt == nil, archivedAt == nil else { return false }
        if let source = self.exerciseId { return Self.matches(source, exerciseId: exerciseId) }
        return previousLifts.contains { Self.matches($0, exerciseId: exerciseId) }
    }
}
