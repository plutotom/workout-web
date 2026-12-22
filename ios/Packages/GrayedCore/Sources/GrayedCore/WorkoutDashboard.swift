import Foundation

public struct WorkoutDashboard: Sendable {
    public let recent: [TemplateAggregate]
    public struct Day: Sendable {
        public let date: Date
        public let count: Int
    }

    public let weeklySets: Int
    public let weeklyDuration: TimeInterval
    public let days: [Day]
    public var weeklyCount: Int { days.reduce(0) { $0 + $1.count } }

    public init(ownerId: String, templates: [TemplateAggregate], workouts: [WorkoutAggregate],
                now: Date = Date(), calendar: Calendar = .current) {
        let week = calendar.dateInterval(of: .weekOfYear, for: now)
        var sets = 0
        var duration: TimeInterval = 0
        var counts: [Date: Int] = [:]
        var lastUse: [String: Int64] = [:]
        for entry in workouts {
            let workout = entry.workout
            guard workout.ownerId == ownerId, workout.deletedAt == nil else { continue }
            if let id = workout.templateId {
                lastUse[id] = max(lastUse[id] ?? .min, workout.startedAt)
            }
            if workout.status == .completed, workout.details?.countsTowardGoals != false, let week {
                let date = Date(timeIntervalSince1970: Double(workout.endedAt ?? workout.startedAt) / 1000)
                if date >= week.start && date < week.end {
                    counts[calendar.startOfDay(for: date), default: 0] += 1
                    for exercise in entry.exercises where exercise.exercise.deletedAt == nil {
                        sets += exercise.sets.filter { $0.isCompleted && $0.deletedAt == nil }.count
                    }
                    let started = Date(timeIntervalSince1970: Double(workout.startedAt) / 1000)
                    duration += max(0, date.timeIntervalSince(started))
                }
            }
        }
        weeklySets = sets
        weeklyDuration = duration
        days = (0..<7).compactMap { offset in
            guard let week, let date = calendar.date(byAdding: .day, value: offset, to: week.start) else { return nil }
            let start = calendar.startOfDay(for: date)
            return Day(date: start, count: counts[start, default: 0])
        }
        recent = Array(templates.filter {
            $0.template.ownerId == ownerId && $0.template.deletedAt == nil && lastUse[$0.template.id] != nil
        }.sorted {
            let lhs = lastUse[$0.template.id] ?? .min
            let rhs = lastUse[$1.template.id] ?? .min
            return lhs == rhs ? $0.template.id < $1.template.id : lhs > rhs
        }.prefix(3))
    }
}
