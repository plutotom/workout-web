import Foundation
import GRDB
import GrayedCore

/// A point-in-time proposal, never an ongoing link between the two libraries.
/// Only the listed types cross the boundary. In particular we never read the Health ledger,
/// settings, credentials, or device outbox.
public struct DeviceMerge: Equatable, Sendable {
    public struct Match: Equatable, Sendable, Identifiable {
        public var id: String { device.workout.id }
        public let device: WorkoutAggregate
        public let account: WorkoutAggregate
    }

    public enum MergeError: LocalizedError {
        case stale
        public var errorDescription: String? { "Your library changed. Review the updated counts before merging." }
    }

    public let accountId: String
    public let accountWorkoutCount: Int
    public let matches: [Match]
    public let skippedWorkouts: Int
    public var workoutCount: Int { workouts.count }
    public var templateCount: Int { templates.count }
    public var templateNames: [String] { templates.map(\.template.name).sorted() }
    public var exerciseCount: Int { exercises.count }
    public var placeCount: Int { places.count }
    public var machineCount: Int { machines.count }
    public var hasAdditions: Bool { workoutCount + templateCount + exerciseCount + placeCount + machineCount > 0 }
    public var isEmpty: Bool { !hasAdditions && matches.isEmpty }

    private let workouts: [WorkoutAggregate]
    private let templates: [TemplateAggregate]
    private let exercises: [Exercise]
    private let places: [Place]
    private let machines: [Machine]

    public static func preview(device: GrayedStore, account: GrayedStore, accountId: String) throws -> Self {
        let source = try Source(device)
        return try account.database.reader.read { db in
            try Self(source, accountId: accountId, in: db)
        }
    }

    /// Repeat the comparison under the account write lock. A stale sheet cannot
    /// overwrite a concurrent edit or silently admit a new possible duplicate.
    public func apply(device: GrayedStore, account: GrayedStore, accountId: String,
                      includeMatches: Set<String> = []) throws {
        guard accountId == self.accountId else { throw WorkoutCommandError.wrongOwner }
        let source = try Source(device)
        try account.database.writer.write { db in
            guard try Self(source, accountId: accountId, in: db) == self,
                  includeMatches.isSubset(of: Set(matches.map(\.id))) else { throw MergeError.stale }
            let now = GrayedStore.nowMilliseconds()
            func enqueue(_ value: some Encodable, _ type: SyncAggregateType, _ id: String) throws {
                try OutboxEntry(opId: Self.newOp(), accountId: accountId, aggregateType: type, aggregateId: id,
                                payload: GrayedStore.encodeJSON(value), baseVersion: 0, createdAt: now).insert(db)
            }
            for row in exercises {
                try ExerciseRecord(from: row).insert(db)
                try enqueue(row, .exercise, row.id)
            }
            for row in places {
                try PlaceRecord(from: row).insert(db)
                try enqueue(row, .place, row.id)
            }
            for row in machines {
                try MachineRecord(from: row).insert(db)
                try enqueue(row, .machine, row.id)
            }
            for row in templates {
                _ = try GrayedStore.commitTemplate(row, accountId: accountId, opId: Self.newOp(), createdAt: now, in: db)
            }
            for row in workouts + matches.filter({ includeMatches.contains($0.id) }).map(\.device) {
                _ = try GrayedStore.commitWorkoutAggregate(row, accountId: accountId, opId: Self.newOp(),
                    baseVersion: 0, createdAt: now, beforeOutboxCommit: nil, in: db)
            }
        }
    }

    static let opPrefix = "device-copy:"
    private static func newOp() -> String { opPrefix + UUID().uuidString }

    private struct Source: Sendable {
        let exercises: [Exercise]
        let places: [Place]
        let machines: [Machine]
        let templates: [TemplateAggregate]
        let workouts: [WorkoutAggregate]

        init(_ device: GrayedStore) throws {
            (exercises, places, machines, templates, workouts) = try device.database.reader.read { db in
                let local = Column("ownerId") == "local" && Column("deletedAt") == nil
                let byId = Column("id").asc
                return try (
                    ExerciseRecord.filter(local && Column("source") == "custom").order(byId).fetchAll(db).map { try $0.toModel() },
                    PlaceRecord.filter(local).order(byId).fetchAll(db).map { $0.toModel() },
                    MachineRecord.filter(local).order(byId).fetchAll(db).map { $0.toModel() },
                    TemplateRecord.filter(local).order(byId).fetchAll(db).map { try GrayedStore.hydrateTemplateAggregate($0, in: db) },
                    WorkoutRecord.filter(local).order(byId).fetchAll(db).map { try GrayedStore.hydrateWorkoutAggregate($0, in: db) }
                )
            }
        }
    }

    private init(_ source: Source, accountId: String, in db: Database) throws {
        guard !accountId.isEmpty, accountId != "local" else { throw WorkoutCommandError.wrongOwner }
        self.accountId = accountId
        // Include tombstones in the identity sets so a retry never revives deleted records.
        let lifts = try ExerciseRecord.filter(Column("source") == "custom").fetchAll(db)
        let gyms = try PlaceRecord.fetchAll(db)
        let equipment = try MachineRecord.fetchAll(db)
        let plans = try TemplateRecord.fetchAll(db)
        let history = try WorkoutRecord.order(Column("id")).fetchAll(db)
        guard lifts.allSatisfy({ $0.ownerId == accountId }), gyms.allSatisfy({ $0.ownerId == accountId }),
              equipment.allSatisfy({ $0.ownerId == accountId }), plans.allSatisfy({ $0.ownerId == accountId }),
              history.allSatisfy({ $0.ownerId == accountId }) else { throw WorkoutCommandError.wrongOwner }
        let liftIds = Set(lifts.map(\.id))
        let gymIds = Set(gyms.map(\.id))
        let machineIds = Set(equipment.map(\.id))
        let planIds = Set(plans.map(\.id))
        let workoutIds = Set(history.map(\.id))

        exercises = source.exercises.filter { !$0.isBuiltIn && !liftIds.contains($0.id) }.map {
            var row = $0
            row.ownerId = accountId
            return row
        }
        var hasDefault = gyms.contains { $0.isDefault && $0.deletedAt == nil }
        places = source.places.filter { !gymIds.contains($0.id) }.map {
            var row = $0
            row.ownerId = accountId
            row.isDefault = row.isDefault && !hasDefault
            hasDefault = hasDefault || row.isDefault
            return row
        }
        let availableGyms = Set(gyms.filter { $0.deletedAt == nil }.map(\.id)).union(places.map(\.id))
        machines = source.machines.filter { !machineIds.contains($0.id) && availableGyms.contains($0.placeId) }.map {
            var row = $0
            row.ownerId = accountId
            return row
        }
        var names = Set(plans.map { $0.name.lowercased() })
        templates = try source.templates.filter { !planIds.contains($0.template.id) }.map {
            var row = $0
            row.template.ownerId = accountId
            var suffix = 2
            while !names.insert(row.template.name.lowercased()).inserted {
                row.template.name = "\($0.template.name) (\(suffix))"
                suffix += 1
            }
            for i in row.exercises.indices {
                guard row.exercises[i].ownerId == "local" else { throw WorkoutCommandError.wrongOwner }
                row.exercises[i].ownerId = accountId
            }
            return row
        }

        let completed = history.filter { $0.deletedAt == nil && $0.status == "completed" }
        accountWorkoutCount = completed.count
        var new: [WorkoutAggregate] = []
        var review: [Match] = []
        for var row in source.workouts {
            let w = row.workout
            guard w.status == .completed, !workoutIds.contains(w.id),
                  w.details?.sessionKind != "health_summary", w.details?.externalProvider == nil,
                  w.details?.externalId == nil, w.details?.sourceBundleId == nil,
                  w.details?.sourceName == nil, w.details?.activityType == nil,
                  w.details?.distanceMeters == nil, w.details?.energyKcal == nil else { continue }
            row.workout.ownerId = accountId
            for i in row.exercises.indices {
                guard row.exercises[i].exercise.ownerId == "local",
                      row.exercises[i].sets.allSatisfy({ $0.ownerId == "local" })
                else { throw WorkoutCommandError.wrongOwner }
                row.exercises[i].exercise.ownerId = accountId
                for j in row.exercises[i].sets.indices { row.exercises[i].sets[j].ownerId = accountId }
            }
            // A restored export may have different IDs. Near starts and overlapping
            // sessions are opt-in, even if one copy has been edited.
            let close = completed.filter {
                abs(Double($0.startedAt) - Double(w.startedAt)) <= 300_000 ||
                ($0.startedAt < (w.endedAt ?? w.startedAt) && w.startedAt < ($0.endedAt ?? $0.startedAt))
            }
            if let other = close.min(by: {
                abs(Double($0.startedAt) - Double(w.startedAt)) < abs(Double($1.startedAt) - Double(w.startedAt))
            }) {
                review.append(Match(device: row, account: try GrayedStore.hydrateWorkoutAggregate(other, in: db)))
            } else {
                new.append(row)
            }
        }
        workouts = new
        matches = review.sorted { $0.device.workout.startedAt > $1.device.workout.startedAt }
        skippedWorkouts = source.workouts.count - new.count - review.count
    }
}
