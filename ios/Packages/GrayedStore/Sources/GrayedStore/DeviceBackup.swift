import Foundation
import GRDB
import GrayedCore

/// The old app's full account backup. Never accept a portable template share as a backup.
public struct DeviceBackup: Decodable, Sendable {
    private struct Preferences: Decodable, Sendable {
        let unit: WeightUnit
        let barWeightLb, barWeightKg: Double
        let activeWorkoutMode: PreferredView?
    }

    private struct Lift: Decodable, Sendable {
        let slug, name, category: String
        let archived, usesBar: Bool
    }

    private struct Note: Decodable, Sendable { let slug, notes: String }
    private struct Target: Decodable, Sendable { let weight: Double; let reps: Int }
    private struct Row: Decodable, Sendable {
        let id, slug: String
        let orderIndex: Int
        let sets: [Target]
    }
    private struct Plan: Decodable, Sendable {
        let id, name: String
        let updatedAt: Int64
        let exercises: [Row]
    }
    private struct LoggedSet: Decodable, Sendable {
        let id: String
        let weight: Double
        let reps, orderIndex: Int
        let completed: Bool
        let completedAt: Int64?
    }
    private struct Section: Decodable, Sendable {
        let id, slug: String
        let orderIndex: Int
        let sets: [LoggedSet]
        let machineId: String?
    }
    private struct Session: Decodable, Sendable {
        enum Status: String, Decodable { case completed, abandoned, inProgress = "in_progress" }
        let id, templateName: String
        let status: Status
        let templateId, placeId, activityType, noteBody: String?
        let noteUnit: WeightUnit?
        let startedAt, updatedAt: Int64
        let completedAt: Int64?
        let durationSeconds, distanceMeters, energyKcal: Double?
        let countsTowardGoals: Bool?
        let exercises: [Section]
    }
    private struct Gym: Decodable, Sendable {
        let id, name: String
        let starred, archived: Bool
    }
    private struct Station: Decodable, Sendable {
        let id, name, placeId, exerciseSlug: String
        let archived: Bool
    }

    private let format: String
    private let version: Int
    private let createdAt: Int64
    private let preferences: Preferences
    private let customExercises: [Lift]
    private let templates: [Plan]
    private let exerciseNotes: [Note]
    private let sessions: [Session]
    private let places: [Gym]?
    private let machines: [Station]?

    public var workoutCount: Int { sessions.filter { $0.status == .completed }.count }
    public var templateCount: Int { templates.count }
    public var skippedCount: Int { sessions.count - workoutCount }

    public enum ImportError: LocalizedError {
        case invalid, tooLarge
        public var errorDescription: String? {
            switch self {
            case .invalid: "Choose a valid Grayed Lift account backup (.json) from the old app."
            case .tooLarge: "This backup exceeds the 64 MB import limit."
            }
        }
    }

    public static func read(_ url: URL) throws -> Self {
        let limit = 64 * 1024 * 1024
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: limit + 1) else { throw ImportError.invalid }
        guard data.count <= limit else { throw ImportError.tooLarge }
        guard let backup = try? JSONDecoder().decode(Self.self, from: data),
              backup.format == "workout.backup", backup.version == 1 else { throw ImportError.invalid }
        return backup
    }

    public struct Result: Sendable {
        public fileprivate(set) var workouts = 0
        public fileprivate(set) var templates = 0
    }

    private func lift(_ slug: String) -> String {
        slug.hasPrefix("custom:") ? slug : "builtin:" + slug
    }

    private func weight(_ value: Double, unit: WeightUnit? = nil) throws -> Weight {
        guard value.isFinite, abs(value) <= 1_000_000 else { throw ImportError.invalid }
        return Weight(value: value, unit: unit ?? preferences.unit)
    }

    /// Restore snapshots into the device-only database. No remote cursor or upload is created.
    /// An existing ID, including a tombstone, always wins over the file.
    public func restore(to store: GrayedStore) throws -> Result {
        guard format == "workout.backup", version == 1 else { throw ImportError.invalid }
        let owner = "local"
        let notes = Dictionary(exerciseNotes.map { ($0.slug, $0.notes) }, uniquingKeysWith: { _, newer in newer })
        return try store.database.writer.write { db in
            var result = Result()
            if try SettingsRecord.fetchOne(db, key: owner) == nil {
                let bar = preferences.unit == .kg ? preferences.barWeightKg : preferences.barWeightLb
                let settings = UserSettings(ownerId: owner, defaultUnit: preferences.unit, barWeight: try weight(bar),
                    preferredView: preferences.activeWorkoutMode ?? .list, createdAt: createdAt, updatedAt: createdAt)
                try SettingsRecord(from: settings).insert(db)
            }
            for item in customExercises {
                guard item.slug.hasPrefix("custom:") else { throw ImportError.invalid }
                if try ExerciseRecord.fetchOne(db, key: item.slug) != nil { continue }
                let exercise = Exercise(id: item.slug, ownerId: owner, source: .custom, name: item.name,
                    muscleGroups: [item.category], usesBar: item.usesBar, archivedAt: item.archived ? createdAt : nil,
                    createdAt: createdAt, updatedAt: createdAt)
                try ExerciseRecord(from: exercise).insert(db)
            }
            var hasDefault = try PlaceRecord.filter(Column("isDefault") == true).fetchCount(db) > 0
            for gym in places ?? [] {
                if try PlaceRecord.fetchOne(db, key: gym.id) != nil { continue }
                let place = Place(id: gym.id, ownerId: owner, name: gym.name, isDefault: gym.starred && !hasDefault,
                    archivedAt: gym.archived ? createdAt : nil, createdAt: createdAt, updatedAt: createdAt)
                try PlaceRecord(from: place).insert(db)
                hasDefault = hasDefault || place.isDefault
            }
            for station in machines ?? [] {
                if try MachineRecord.fetchOne(db, key: station.id) != nil { continue }
                let machine = Machine(id: station.id, ownerId: owner, placeId: station.placeId,
                    exerciseId: lift(station.exerciseSlug), name: station.name, archivedAt: station.archived ? createdAt : nil,
                    createdAt: createdAt, updatedAt: createdAt)
                try MachineRecord(from: machine).insert(db)
            }
            for plan in templates {
                if try TemplateRecord.fetchOne(db, key: plan.id) != nil { continue }
                let template = Template(id: plan.id, ownerId: owner, name: plan.name,
                                        createdAt: plan.updatedAt, updatedAt: plan.updatedAt)
                let exercises = try plan.exercises.sorted { $0.orderIndex < $1.orderIndex }.enumerated().map { index, row in
                    guard row.sets.count <= 100 else { throw ImportError.invalid }
                    var exercise = TemplateExercise(id: row.id, ownerId: owner, templateId: plan.id, position: index,
                        exerciseId: lift(row.slug), setCount: 1, stickyNote: notes[row.slug],
                        createdAt: plan.updatedAt, updatedAt: plan.updatedAt)
                    let targets = try row.sets.map { target in
                        SetTarget(reps: target.reps > 0 ? target.reps : nil,
                                  weight: target.weight == 0 ? nil : try weight(target.weight))
                    }
                    exercise.replaceTargets(targets.isEmpty ? [SetTarget()] : targets)
                    return exercise
                }
                try GrayedStore.upsertTemplateAggregate(.init(template: template, exercises: exercises), serverVersion: 0, in: db)
                result.templates += 1
            }
            for session in sessions where session.status == .completed {
                if try WorkoutRecord.fetchOne(db, key: session.id) != nil { continue }
                let aggregate = try workout(session, owner: owner)
                try GrayedStore.upsertWorkoutAggregate(aggregate, serverVersion: 0, in: db)
                result.workouts += 1
            }
            return result
        }
    }

    private func workout(_ session: Session, owner: String) throws -> WorkoutAggregate {
        let start = session.startedAt
        let updated = session.updatedAt
        var end = session.completedAt
        if end == nil, let seconds = session.durationSeconds {
            guard let duration = Int64(exactly: (seconds * 1000).rounded()), duration >= 0,
                  start <= Int64.max - duration else { throw ImportError.invalid }
            end = start + duration
        }
        let details = WorkoutDetails(title: session.activityType ?? session.templateName, notes: session.noteBody,
            countsTowardGoals: session.countsTowardGoals, distanceMeters: session.distanceMeters, energyKcal: session.energyKcal)
        let workout = Workout(id: session.id, ownerId: owner, status: .completed, details: details, startedAt: start,
            endedAt: end ?? updated, placeId: session.placeId, templateId: session.templateId, createdAt: start, updatedAt: updated)
        let rows = session.exercises.sorted { $0.orderIndex < $1.orderIndex }
        let exercises = try rows.enumerated().map { index, row in
            let exercise = WorkoutExercise(id: row.id, ownerId: owner, workoutId: session.id, position: index,
                exerciseId: lift(row.slug), machineId: row.machineId, createdAt: start, updatedAt: updated)
            let sets = try row.sets.sorted { $0.orderIndex < $1.orderIndex }.enumerated().map { position, set in
                WorkoutSet(id: set.id, ownerId: owner, workoutExerciseId: row.id, position: position,
                    weight: try weight(set.weight, unit: session.noteUnit), reps: set.reps,
                    completedAt: set.completed ? (set.completedAt ?? end ?? updated) : nil, createdAt: start, updatedAt: updated)
            }
            return WorkoutExerciseAggregate(exercise: exercise, sets: sets)
        }
        return WorkoutAggregate(workout: workout, exercises: exercises)
    }
}
