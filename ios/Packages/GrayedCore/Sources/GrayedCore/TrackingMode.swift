public enum TrackingMode: String, Codable, Sendable, CaseIterable {
    case reps, time

    public static func defaultMode(for id: String) -> Self {
        ["builtin:plank", "builtin:wall-sit"].contains(id) ? .time : .reps
    }

    public var label: String { self == .time ? "Time (sec)" : "Reps" }
    public var range: ClosedRange<Int> { self == .time ? 1...86400 : 1...999 }
    public var requirement: String { self == .time ? "1–86400 seconds" : "1–999 reps" }

    public func format(_ value: Int) -> String {
        guard self == .time else { return String(value) }
        if value < 60 { return "\(value)s" }
        return "\(value / 60)m" + (value % 60 == 0 ? "" : " \(value % 60)s")
    }
}

extension UserSettings {
    public func mode(for id: String) -> TrackingMode {
        trackingOverrides?[id] ?? .defaultMode(for: id)
    }
}

// Missing snapshots always mean reps, even for holds added by older clients.
extension WorkoutExercise {
    public var mode: TrackingMode { trackingMode ?? .reps }
}

extension TemplateExercise {
    public var mode: TrackingMode { trackingMode ?? .reps }
}

extension WorkoutSet {
    public var measurement: Int { durationSeconds ?? reps ?? 0 }
    public var measurementText: String {
        durationSeconds.map(TrackingMode.time.format) ?? String(reps ?? 0)
    }
    public func matches(_ mode: TrackingMode) -> Bool {
        (mode == .time ? reps == nil : durationSeconds == nil)
            && (!isCompleted || mode.range.contains(measurement))
    }
    public var target: SetTarget { SetTarget(reps: reps, durationSeconds: durationSeconds, weight: weight) }
}
