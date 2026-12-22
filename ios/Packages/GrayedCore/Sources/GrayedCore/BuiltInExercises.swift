import Foundation

public struct CatalogExercise: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var shortName: String
    public var muscleGroup: String
    public var equipment: String?
    public var usesBar: Bool
    public var loadType: LoadType

    public init(
        id: String,
        name: String,
        shortName: String,
        muscleGroup: String,
        equipment: String? = nil,
        usesBar: Bool,
        loadType: LoadType
    ) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.muscleGroup = muscleGroup
        self.equipment = equipment
        self.usesBar = usesBar
        self.loadType = loadType
    }
}

/// Built-in lifts ship in the app. Workouts store their ids and never copy the catalog into SQLite.
public struct BuiltInExerciseCatalog: Sendable {
    public static let muscleGroupOrder = ["chest", "back", "legs", "shoulders", "arms", "core"]

    public static let shared: BuiltInExerciseCatalog = {
        (try? load(from: .module)) ?? BuiltInExerciseCatalog(exercises: [])
    }()

    public let exercises: [CatalogExercise]
    private let byID: [String: CatalogExercise]

    public init(exercises: [CatalogExercise]) {
        self.exercises = exercises
        self.byID = Dictionary(exercises.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public static func load(from bundle: Bundle) throws -> BuiltInExerciseCatalog {
        guard let url = bundle.url(forResource: "BuiltInExercises", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let data = try Data(contentsOf: url)
        let rows = try JSONDecoder().decode([CatalogExercise].self, from: data)
        return BuiltInExerciseCatalog(exercises: rows)
    }

    public func exercise(id: String) -> CatalogExercise? {
        byID[id]
    }

    public func displayName(for exerciseId: String) -> String {
        if let name = byID[exerciseId]?.name { return name }
        let slug = exerciseId.hasPrefix("builtin:")
            ? String(exerciseId.dropFirst("builtin:".count))
            : exerciseId
        let words = slug.split(separator: "-").map { $0.capitalized }
        return words.isEmpty ? exerciseId : words.joined(separator: " ")
    }

    public func search(query: String, muscleGroup: String? = nil) -> [CatalogExercise] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return exercises.filter { exercise in
            if let muscleGroup, exercise.muscleGroup != muscleGroup { return false }
            if needle.isEmpty { return true }
            return exercise.name.lowercased().contains(needle)
                || exercise.shortName.lowercased().contains(needle)
        }
    }

    public func grouped(query: String) -> [(muscleGroup: String, exercises: [CatalogExercise])] {
        let matches = search(query: query)
        return Self.muscleGroupOrder.compactMap { group in
            let rows = matches.filter { $0.muscleGroup == group }
            return rows.isEmpty ? nil : (group, rows)
        }
    }
}

/// Presentation only. A variation always resolves to the original catalog row.
public extension CatalogExercise {
    var movement: String {
        var base = name.components(separatedBy: " (")[0]
        for prefix in ["Band ", "Dumbbell ", "Cable ", "Kettlebell ", "Barbell "] where base.hasPrefix(prefix) {
            base.removeFirst(prefix.count)
        }
        if base.hasSuffix("Pulldown") || base.hasPrefix("Lat Pulldown -") { return "Pulldown" }
        if (base.hasSuffix(" Row") || base.hasPrefix("Seated Cable Row -"))
            && base != "Upright Row" && base != "Squat Row" { return "Row" }
        if base == "Fly" { return "Chest Fly" }
        return base.isEmpty ? name : base
    }
}

public extension BuiltInExerciseCatalog {
    struct Movement: Identifiable {
        public let id: String
        public let variations: [CatalogExercise]
    }

    func movements(query: String) -> [Movement] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Dictionary(grouping: exercises, by: \.movement).compactMap { name, rows in
            guard needle.isEmpty || name.lowercased().contains(needle) || rows.contains(where: {
                [$0.name, $0.shortName, $0.equipment ?? ""].contains { $0.lowercased().contains(needle) }
            }) else { return nil }
            return Movement(id: name, variations: rows.sorted { $0.name.count < $1.name.count })
        }.sorted {
            let first = $0.id.lowercased() == needle
            let second = $1.id.lowercased() == needle
            return first != second ? first : $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending
        }
    }
}
