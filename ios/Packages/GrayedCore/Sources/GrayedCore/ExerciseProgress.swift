import Foundation

/// Presentation groups can change. History always follows the stored exercise ID.
public struct ExerciseLibrary: Sendable {
    public let catalog: BuiltInExerciseCatalog
    public let archivedIDs: Set<String>
    public let sessions: [String: [Session]]

    public struct Session: Sendable, Identifiable {
        public let id: String
        public let date: Date
        public let sets: [WorkoutSet]
    }

    public init(ownerId: String, custom: [Exercise], workouts: [WorkoutAggregate],
                builtIns: BuiltInExerciseCatalog = .shared) {
        var history: [String: [Session]] = [:]
        for entry in workouts {
            let workout = entry.workout
            guard workout.ownerId == ownerId, workout.deletedAt == nil, workout.status == .completed,
                  workout.details?.sessionKind != "health_summary" else { continue }
            var logged: [String: [WorkoutSet]] = [:]
            for row in entry.exercises {
                let lift = row.exercise
                guard lift.ownerId == ownerId, lift.workoutId == workout.id, lift.deletedAt == nil else { continue }
                for set in row.sets where set.ownerId == ownerId && set.workoutExerciseId == lift.id
                    && set.deletedAt == nil && set.isCompleted && set.matches(lift.mode)
                    && (0...WeightInput.maximumHundredths).contains(set.weight.hundredths) {
                    logged[lift.exerciseId, default: []].append(set)
                }
            }
            let date = Date(timeIntervalSince1970: Double(workout.endedAt ?? workout.startedAt) / 1000)
            for (id, sets) in logged {
                history[id, default: []].append(Session(id: workout.id, date: date, sets: sets))
            }
        }
        sessions = history.mapValues { $0.sorted { ($0.date, $0.id) < ($1.date, $1.id) } }
        let owned = custom.filter {
            $0.ownerId == ownerId && $0.source == .custom && $0.deletedAt == nil
                && ($0.archivedAt == nil || history[$0.id] != nil)
        }
        archivedIDs = Set(owned.filter { $0.archivedAt != nil }.map(\.id))
        catalog = BuiltInExerciseCatalog(exercises: builtIns.exercises + owned.map {
            CatalogExercise(id: $0.id, name: $0.name, shortName: $0.name,
                            muscleGroup: $0.muscleGroups.first ?? "other", equipment: $0.equipment,
                            usesBar: $0.usesBar, loadType: $0.loadType)
        })
    }

    public func movements(query: String, loggedOnly: Bool) -> [BuiltInExerciseCatalog.Movement] {
        if !loggedOnly { return catalog.movements(query: query) }
        return BuiltInExerciseCatalog(exercises: catalog.exercises.filter { sessions[$0.id] != nil })
            .movements(query: query)
    }
}

public enum ProgressMetric: CaseIterable, Sendable {
    case heaviest, estimatedMax, volume, mostReps, leastAssistance, addedWeight

    public static func available(for load: LoadType) -> [Self] {
        switch load {
        case .weighted: [.heaviest, .estimatedMax, .volume, .mostReps]
        case .bodyweight: [.mostReps, .addedWeight]
        case .assisted: [.leastAssistance, .mostReps]
        }
    }

    public struct Point: Identifiable, Sendable {
        public let id: String
        public let date: Date
        public let value: Double
    }

    public func series(_ sessions: [ExerciseLibrary.Session], unit: WeightUnit) -> [Point] {
        sessions.compactMap { session in
            let weights = session.sets.map { $0.weight.converted(to: unit).value }
            let value: Double?
            switch self {
            case .heaviest, .addedWeight:
                value = weights.max()
            case .leastAssistance:
                value = weights.min()
            case .mostReps:
                value = session.sets.compactMap(\.reps).map(Double.init).max()
            case .estimatedMax:
                value = session.sets.compactMap {
                    OneRepMax.estimate(weight: $0.weight.converted(to: unit), reps: $0.reps ?? 0)?.value
                }.max()
            case .volume:
                value = zip(weights, session.sets).reduce(0.0) { $0 + $1.0 * Double($1.1.reps ?? 0) }
            }
            guard let value, value > 0 || self == .leastAssistance else { return nil }
            return Point(id: session.id, date: session.date, value: value)
        }
    }

    public func record(in points: [Point]) -> Point? {
        points.max { self == .leastAssistance ? $0.value > $1.value : $0.value < $1.value }
    }
}
