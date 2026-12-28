import Foundation

/// Device preferences keyed by workout exercise row, independent of order and catalog lift.
public struct WorkoutFolds {
    private let defaults: UserDefaults
    private let key: String
    public private(set) var folded: Set<String>

    public init(ownerId: String, workoutId: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Length-prefix the owner so separators in imported IDs cannot alias another scope.
        key = "workoutFolds.\(ownerId.utf8.count).\(ownerId).\(workoutId)"
        folded = Set(defaults.stringArray(forKey: key) ?? [])
    }

    public mutating func toggle(_ workoutExerciseId: String) {
        if !folded.insert(workoutExerciseId).inserted {
            folded.remove(workoutExerciseId)
        }
        if folded.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(Array(folded), forKey: key)
        }
    }
}
